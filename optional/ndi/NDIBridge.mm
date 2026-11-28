// ApertureCue original implementation. GPL-3.0-or-later.
#import <Foundation/Foundation.h>

#include <Processing.NDI.Lib.h>

#include "FrameRecord.hpp"

#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <dlfcn.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <limits>
#include <memory>
#include <net/if.h>
#include <optional>
#include <stdexcept>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <thread>
#include <type_traits>
#include <unistd.h>
#include <uuid/uuid.h>

namespace {
using namespace aperturecue::ndi;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
constexpr char fixtureGroup[] = "ApertureCue-Testing";
constexpr char marker[] = "ApertureCue video inbox v1\n";
volatile std::sig_atomic_t stopped = 0;
void stop(int) { stopped = 1; }

enum class Scope { normal, loopback, testNetwork };

bool textName(std::string_view value) {
    return !value.empty() && value.size() <= 255 && std::none_of(value.begin(), value.end(), [](unsigned char c) {
        return c < 32 || c == 127;
    });
}

std::optional<std::string> sdkString(const char* value, std::size_t maxBytes) {
    if (!value) return std::nullopt;
    auto length = strnlen(value, maxBytes + 1);
    if (length > maxBytes) return std::nullopt;
    return std::string(value, length);
}

void requireLoopbackOnly() {
    ifaddrs* interfaces = nullptr;
    if (getifaddrs(&interfaces) != 0) throw std::runtime_error("Could not verify active network interfaces.");
    std::unique_ptr<ifaddrs, decltype(&freeifaddrs)> owner(interfaces, freeifaddrs);
    for (auto entry = interfaces; entry; entry = entry->ifa_next) {
        if (!entry->ifa_addr || !(entry->ifa_flags & IFF_UP) || entry->ifa_flags & IFF_LOOPBACK) continue;
        const auto family = entry->ifa_addr->sa_family;
        if (family == AF_INET || family == AF_INET6) {
            throw std::runtime_error("Loopback mode needs an isolated Mac or VM without active non-loopback IP interfaces.");
        }
    }
}

class TestConfiguration {
public:
    explicit TestConfiguration(Scope scope) {
        if (scope == Scope::normal) return;
        if (scope == Scope::loopback) requireLoopbackOnly();
        std::string path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ApertureCue-ndi-config.XXXXXX"].fileSystemRepresentation;
        if (!mkdtemp(path.data())) throw std::runtime_error("Could not create a temporary NDI configuration.");
        directory = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:path.c_str() length:path.size()];
        NSString* file = [directory stringByAppendingPathComponent:@"ndi-config.v1.json"];
        NSString* config = scope == Scope::loopback
            ? @"{\"ndi\":{\"machinename\":\"ApertureCue Fixture\",\"networks\":{\"ips\":\"127.0.0.1\"},"
              "\"adapters\":{\"allowed\":[\"127.0.0.1\"]},\"groups\":{\"send\":\"ApertureCue-Testing\",\"recv\":\"ApertureCue-Testing\"},"
              "\"multicast\":{\"send\":{\"enable\":false},\"recv\":{\"enable\":false}}}}"
            : @"{\"ndi\":{\"groups\":{\"send\":\"ApertureCue-Testing\",\"recv\":\"ApertureCue-Testing\"},"
              "\"multicast\":{\"send\":{\"enable\":false},\"recv\":{\"enable\":false}}}}";
        if (![config writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nullptr] ||
            setenv("NDI_CONFIG_DIR", path.c_str(), 1) != 0) {
            cleanup();
            throw std::runtime_error("Could not activate the private NDI test configuration.");
        }
    }
    ~TestConfiguration() { cleanup(); }
    TestConfiguration(const TestConfiguration&) = delete;
    TestConfiguration& operator=(const TestConfiguration&) = delete;
private:
    __strong NSString* directory = nil;
    void cleanup() {
        if (directory) [[NSFileManager defaultManager] removeItemAtPath:directory error:nullptr];
    }
};

class Runtime {
public:
    explicit Runtime(const char* path) {
        struct stat identity{};
        if (!path || path[0] != '/' || stat(path, &identity) != 0 || !S_ISREG(identity.st_mode)) {
            throw std::runtime_error("Provide the absolute path to the installed NDI 6 runtime dylib.");
        }
        library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (!library) throw std::runtime_error("Could not open the selected NDI runtime for this Mac architecture.");
        const auto load = reinterpret_cast<decltype(&NDIlib_v6_load)>(dlsym(library, "NDIlib_v6_load"));
        api = load ? load() : nullptr;
        if (!api || !api->initialize || !api->destroy || !api->initialize()) {
            dlclose(library);
            throw std::runtime_error("The selected dylib could not initialize as an NDI 6 runtime.");
        }
    }
    ~Runtime() { api->destroy(); dlclose(library); }
    Runtime(const Runtime&) = delete;
    Runtime& operator=(const Runtime&) = delete;
    const NDIlib_v6& functions() const { return *api; }
private:
    void* library = nullptr;
    const NDIlib_v6* api = nullptr;
};

class Inbox {
public:
    explicit Inbox(NSString* path) {
        NSString* root = [[path stringByStandardizingPath] stringByResolvingSymlinksInPath];
        NSString* temporary = [[NSTemporaryDirectory() stringByStandardizingPath] stringByResolvingSymlinksInPath];
        if (![root.stringByDeletingLastPathComponent isEqualToString:temporary] ||
            ![root.lastPathComponent hasPrefix:@"ApertureCue-video-"]) fail();
        folder = root.fileSystemRepresentation;
        descriptor = open(folder.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (descriptor < 0) fail();
        if (fstat(descriptor, &identity) != 0 || !S_ISDIR(identity.st_mode) ||
            identity.st_uid != getuid() || (identity.st_mode & 0777) != 0700 || !validMarker()) {
            close(descriptor);
            fail();
        }
    }
    ~Inbox() { close(descriptor); }
    Inbox(const Inbox&) = delete;
    Inbox& operator=(const Inbox&) = delete;

    bool active() const {
        struct stat current{};
        return lstat(folder.c_str(), &current) == 0 && S_ISDIR(current.st_mode) &&
               current.st_dev == identity.st_dev && current.st_ino == identity.st_ino &&
               current.st_uid == getuid() && (current.st_mode & 0777) == 0700 && validMarker();
    }

    bool trigger(const std::string& name) const {
        const int fd = openat(descriptor, name.c_str(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) return false;
        struct stat file{};
        char value = 0;
        const bool matches = fstat(fd, &file) == 0 && S_ISREG(file.st_mode) && file.st_uid == getuid() &&
            file.st_size == 1 && read(fd, &value, 1) == 1 && value == '1';
        close(fd);
        return matches;
    }

    bool publish(const std::string& name, const std::uint8_t* bytes, std::size_t count) const {
        if (!active()) return false;
        uuid_t uuid;
        char suffix[37];
        uuid_generate_random(uuid);
        uuid_unparse_lower(uuid, suffix);
        const auto temporary = std::string(".ndi-") + suffix;
        int fd = openat(descriptor, temporary.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return false;
        std::size_t offset = 0;
        while (offset < count) {
            auto written = write(fd, bytes + offset, count - offset);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) break;
            offset += static_cast<std::size_t>(written);
        }
        const bool closed = close(fd) == 0;
        if (offset == count && closed && renameat(descriptor, temporary.c_str(), descriptor, name.c_str()) == 0) return true;
        unlinkat(descriptor, temporary.c_str(), 0);
        return false;
    }
private:
    std::string folder;
    struct stat identity{};
    int descriptor = -1;
    [[noreturn]] static void fail() { throw std::runtime_error("Choose an active private ApertureCue video inbox."); }
    bool validMarker() const {
        int markerFD = openat(descriptor, ".aperturecue-video-v1", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (markerFD < 0) return false;
        struct stat check{};
        char contents[sizeof(marker)];
        constexpr std::ptrdiff_t markerLength = sizeof(marker) - 1;
        const bool valid = fstat(markerFD, &check) == 0 && S_ISREG(check.st_mode) && check.st_uid == getuid() &&
            check.st_size == markerLength && read(markerFD, contents, sizeof(contents)) == markerLength &&
            std::memcmp(contents, marker, markerLength) == 0;
        close(markerFD);
        return valid;
    }
};

struct Source {
    std::string name;
    std::string address;
    bool operator==(const Source& other) const { return name == other.name && address == other.address; }
};

std::vector<Source> discovered(const NDIlib_v6& api, NDIlib_find_instance_t finder) {
    std::uint32_t count = 0;
    auto sources = api.find_get_current_sources(finder, &count);
    if (count > 4096 || (!sources && count)) throw std::runtime_error("Unexpected NDI discovery snapshot.");
    std::vector<Source> result;
    for (std::uint32_t i = 0; i < count; ++i) {
        auto name = sdkString(sources[i].p_ndi_name, 255);
        auto address = sdkString(sources[i].p_url_address, 2048);
        if (name && textName(*name)) result.push_back({std::move(*name), address.value_or("")});
    }
    return result;
}

template<class Handle, class Cleanup>
auto scoped(Handle handle, Cleanup cleanup) {
    return std::unique_ptr<std::remove_pointer_t<Handle>, Cleanup>(handle, cleanup);
}

auto makeFinder(const NDIlib_v6& api, Scope scope) {
    if (!api.find_create_v2 || !api.find_destroy || !api.find_wait_for_sources || !api.find_get_current_sources) {
        throw std::runtime_error("The NDI runtime is missing required discovery functions.");
    }
    NDIlib_find_create_t settings{};
    settings.show_local_sources = true;
    settings.p_groups = scope == Scope::normal ? nullptr : fixtureGroup;
    settings.p_extra_ips = scope == Scope::loopback ? "127.0.0.1" : nullptr;
    auto finder = scoped(api.find_create_v2(&settings), api.find_destroy);
    if (!finder) throw std::runtime_error("Could not create the NDI finder.");
    return finder;
}

void listSources(const NDIlib_v6& api, Scope scope) {
    auto finder = makeFinder(api, scope);
    auto deadline = Clock::now() + 3s;
    while (!stopped && Clock::now() < deadline) api.find_wait_for_sources(finder.get(), 150);
    if (scope == Scope::loopback) requireLoopbackOnly();
    auto sources = discovered(api, finder.get());
    std::vector<std::string> names;
    for (const auto& source : sources) names.push_back(source.name);
    std::sort(names.begin(), names.end());
    for (const auto& name : names) std::puts(name.c_str());
}

FrameView frameView(const NDIlib_video_frame_v2_t& frame) {
    PixelFormat format = PixelFormat::unsupported;
    if (frame.frame_format_type == NDIlib_frame_format_type_progressive) {
        if (frame.FourCC == NDIlib_FourCC_video_type_BGRA) format = PixelFormat::bgra;
        if (frame.FourCC == NDIlib_FourCC_video_type_BGRX) format = PixelFormat::bgrx;
    }
    return {frame.xres, frame.yres, frame.line_stride_in_bytes, format, frame.p_data};
}

void receive(const NDIlib_v6& api, Scope scope, const Inbox& inbox, const std::string& file, const std::string& name) {
    if (!api.recv_create_v3 || !api.recv_destroy || !api.recv_capture_v3 || !api.recv_free_video_v2) {
        throw std::runtime_error("The NDI runtime is missing required receiver functions.");
    }
    auto finder = makeFinder(api, scope);
    auto receiver = scoped(NDIlib_recv_instance_t{}, api.recv_destroy);
    std::optional<Source> connected;
    std::array<std::uint8_t, 16> producer;
    uuid_generate_random(producer.data());
    std::vector<std::uint8_t> bytes;
    bytes.reserve(headerSize + static_cast<std::size_t>(maximumWidth) * maximumHeight * 4);
    std::uint64_t sequence = 0;
    Clock::time_point nextScan{}, nextWrite{};
    bool hasPublished = false;
    bool warnedFormat = false;
    bool warnedAmbiguity = false;
    while (!stopped && inbox.active()) {
        const auto now = Clock::now();
        if (now >= nextScan) {
            if (scope == Scope::loopback) requireLoopbackOnly();
            std::optional<Source> candidate;
            bool ambiguous = false;
            for (const auto& source : discovered(api, finder.get())) {
                if (source.name != name) continue;
                if (candidate && !(*candidate == source)) { ambiguous = true; break; }
                candidate = source;
            }
            if (ambiguous) {
                if (!warnedAmbiguity) std::fputs("Exact NDI name matches more than one source. Waiting.\n", stderr);
                candidate.reset();
            }
            warnedAmbiguity = ambiguous;
            if (!candidate || !connected || !(*candidate == *connected) || !receiver) {
                receiver.reset();
                connected = std::move(candidate);
                hasPublished = false;
                if (connected) {
                    NDIlib_recv_create_v3_t settings{};
                    settings.source_to_connect_to.p_ndi_name = connected->name.c_str();
                    settings.source_to_connect_to.p_url_address = connected->address.empty() ? nullptr : connected->address.c_str();
                    settings.color_format = NDIlib_recv_color_format_BGRX_BGRA;
                    settings.bandwidth = NDIlib_recv_bandwidth_highest;
                    settings.allow_video_fields = false;
                    receiver.reset(api.recv_create_v3(&settings));
                }
            }
            nextScan = now + 500ms;
        }
        if (!receiver) {
            api.find_wait_for_sources(finder.get(), 100);
            continue;
        }
        NDIlib_video_frame_v2_t frame{};
        auto kind = api.recv_capture_v3(receiver.get(), &frame, nullptr, nullptr, 50);
        if (kind == NDIlib_frame_type_error) { receiver.reset(); continue; }
        if (kind != NDIlib_frame_type_video) continue;
        const auto arrival = Clock::now();
        const bool due = arrival >= nextWrite;
        const bool valid = due && encode(frameView(frame), producer, sequence + 1, bytes);
        api.recv_free_video_v2(receiver.get(), &frame);
        if (!due) continue;
        nextWrite = arrival + 33334us;
        if (!valid) {
            if (!warnedFormat) std::fputs("Waiting for progressive SDR BGRA/BGRX within 1280x720.\n", stderr);
            warnedFormat = true;
            continue;
        }
        warnedFormat = false;
        if (!inbox.publish(file, bytes.data(), bytes.size())) {
            if (!inbox.active()) break;
            throw std::runtime_error("Could not replace the NDI frame record in the inbox.");
        }
        ++sequence;
        if (!hasPublished) {
            std::puts("Receiving selected NDI source.");
            std::fflush(stdout);
            hasPublished = true;
        }
    }
}

void testSend(const NDIlib_v6& api, Scope scope, const char* label, const Inbox& inbox,
              const std::string& readyFile, int seconds) {
    if (!api.send_create || !api.send_destroy || !api.send_get_source_name || !api.send_send_video_v2) {
        throw std::runtime_error("The NDI runtime is missing required sender functions.");
    }
    NDIlib_send_create_t settings{};
    settings.p_ndi_name = label;
    settings.p_groups = fixtureGroup;
    settings.clock_video = false;
    settings.clock_audio = false;
    auto sender = scoped(api.send_create(&settings), api.send_destroy);
    if (!sender) throw std::runtime_error("Could not create the original NDI test sender.");
    const auto source = api.send_get_source_name(sender.get());
    const auto name = source ? sdkString(source->p_ndi_name, 255) : std::nullopt;
    if (!name || !textName(*name)) throw std::runtime_error("The NDI sender did not report its exact source name.");
    const auto ready = *name + "\n";
    if (!inbox.publish(readyFile, reinterpret_cast<const std::uint8_t*>(ready.data()), ready.size())) {
        throw std::runtime_error("Could not write the sender readiness file.");
    }

    constexpr int width = 96, height = 64;
    constexpr std::array<std::uint8_t, 4> top{24, 92, 222, 255}, bottom{212, 42, 24, 255};
    std::vector<std::uint8_t> pixels(width * height * 4);
    for (int y = 0; y < height; ++y) {
        const auto& color = y < height / 2 ? top : bottom;
        for (int x = 0; x < width; ++x) std::copy(color.begin(), color.end(), pixels.begin() + (y * width + x) * 4);
    }
    NDIlib_video_frame_v2_t frame{};
    frame.xres = width;
    frame.yres = height;
    frame.FourCC = NDIlib_FourCC_video_type_BGRA;
    frame.frame_rate_N = 20;
    frame.frame_rate_D = 1;
    frame.picture_aspect_ratio = static_cast<float>(width) / height;
    frame.frame_format_type = NDIlib_frame_format_type_progressive;
    frame.timecode = NDIlib_send_timecode_synthesize;
    frame.p_data = pixels.data();
    frame.line_stride_in_bytes = width * 4;
    const auto deadline = Clock::now() + std::chrono::seconds(seconds);
    const auto triggerFile = readyFile + ".next";
    bool swapped = false;
    Clock::time_point nextCheck{};
    while (!stopped && Clock::now() < deadline && inbox.active()) {
        const auto now = Clock::now();
        if (scope == Scope::loopback && now >= nextCheck) {
            requireLoopbackOnly();
            nextCheck = now + 500ms;
        }
        if (!swapped && inbox.trigger(triggerFile)) {
            const auto middle = pixels.begin() + pixels.size() / 2;
            std::swap_ranges(pixels.begin(), middle, middle);
            swapped = true;
        }
        api.send_send_video_v2(sender.get(), &frame);
        std::this_thread::sleep_until(now + 50ms);
    }
}

int usage() {
    std::fputs("Usage:\n"
               "  aperturecue-ndi /path/to/libndi.dylib [--loopback|--test-network] list\n"
               "  aperturecue-ndi /path/to/libndi.dylib [--loopback|--test-network] receive INBOX FEED EXACT_SOURCE\n"
               "  aperturecue-ndi /path/to/libndi.dylib (--loopback|--test-network) test-send LABEL INBOX/NAME.ready [SECONDS]\n"
               "Obtain and review the NDI 6 SDK terms at https://ndi.video/for-developers/ndi-sdk/.\n", stderr);
    return 2;
}
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc < 3) return usage();
        int first = 2;
        Scope scope = Scope::normal;
        const auto mode = std::string_view(argv[first]);
        if (mode == "--loopback" || mode == "--test-network") {
            scope = mode == "--loopback" ? Scope::loopback : Scope::testNetwork;
            ++first;
        }
        if (first >= argc) return usage();
        const auto operation = std::string_view(argv[first++]);
        const auto remaining = argc - first;
        std::signal(SIGINT, stop);
        std::signal(SIGTERM, stop);
        try {
            if (operation == "list" && remaining == 0) {
                const TestConfiguration config(scope);
                const Runtime runtime(argv[1]);
                listSources(runtime.functions(), scope);
            } else if (operation == "receive" && remaining == 3 && isFeedName(argv[first + 1]) && textName(argv[first + 2])) {
                const Inbox inbox(@(argv[first]));
                const TestConfiguration config(scope);
                const Runtime runtime(argv[1]);
                receive(runtime.functions(), scope, inbox, std::string(argv[first + 1]) + ".acframe", argv[first + 2]);
            } else if (operation == "test-send" && scope != Scope::normal && (remaining == 2 || remaining == 3) && isFeedName(argv[first])) {
                NSString* path = @(argv[first + 1]);
                if (![path isAbsolutePath]) return usage();
                const std::string filename = path.lastPathComponent.UTF8String;
                constexpr std::string_view suffix = ".ready";
                auto stem = std::string_view(filename);
                if (stem.size() <= suffix.size() || stem.substr(stem.size() - suffix.size()) != suffix) return usage();
                stem.remove_suffix(suffix.size());
                if (!stem.empty() && stem.front() == '.') stem.remove_prefix(1);
                if (!isFeedName(stem)) return usage();
                int duration = 30;
                if (remaining == 3) {
                    char* end = nullptr;
                    const auto parsed = std::strtol(argv[first + 2], &end, 10);
                    if (*end || parsed < 1 || parsed > 300) return usage();
                    duration = static_cast<int>(parsed);
                }
                const Inbox inbox(path.stringByDeletingLastPathComponent);
                const TestConfiguration config(scope);
                const Runtime runtime(argv[1]);
                testSend(runtime.functions(), scope, argv[first], inbox, filename, duration);
            } else return usage();
            return 0;
        } catch (const std::exception& error) {
            std::fprintf(stderr, "NDI bridge: %s\n", error.what());
            return 1;
        }
    }
}
