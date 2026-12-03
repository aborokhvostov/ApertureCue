// SPDX-License-Identifier: GPL-3.0-or-later
#include <d3d11.h>
#include <objbase.h>
#include <wrl/client.h>
#include <SpoutDX.h>

#include <array>
#include <chrono>
#include <cstdint>
#include <fstream>
#include <filesystem>
#include <iostream>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;
using namespace std::chrono_literals;
namespace fs = std::filesystem;

bool supported(DXGI_FORMAT format) {
    return format == DXGI_FORMAT_B8G8R8A8_UNORM || format == DXGI_FORMAT_B8G8R8A8_UNORM_SRGB ||
           format == DXGI_FORMAT_R8G8B8A8_UNORM || format == DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
}

void writeBigEndian(std::ofstream& stream, std::uint64_t value, unsigned bytes) {
    for (unsigned index = bytes; index > 0; --index) stream.put(static_cast<char>(value >> (8 * (index - 1))));
}

bool publish(const fs::path& folder, const GUID& producer, std::uint64_t sequence,
             const D3D11_TEXTURE2D_DESC& desc, const std::vector<char>& bgra) {
    const auto pending = folder / L"pending.tmp", frame = folder / L"current.acframe";
    std::ofstream stream(pending, std::ios::binary | std::ios::trunc);
    stream.write("ACFRAME1", 8);
    writeBigEndian(stream, producer.Data1, 4);
    writeBigEndian(stream, producer.Data2, 2);
    writeBigEndian(stream, producer.Data3, 2);
    stream.write(reinterpret_cast<const char*>(producer.Data4), 8);
    writeBigEndian(stream, sequence, 8);
    writeBigEndian(stream, desc.Width, 4);
    writeBigEndian(stream, desc.Height, 4);
    stream.write(bgra.data(), static_cast<std::streamsize>(bgra.size()));
    stream.close();
    return stream.good() && MoveFileExW(pending.c_str(), frame.c_str(), MOVEFILE_REPLACE_EXISTING);
}

class FrameReader {
public:
    FrameReader(ID3D11Device* device, ID3D11DeviceContext* context) : device(device), context(context) {}

    bool read(ID3D11Texture2D* texture, D3D11_TEXTURE2D_DESC& desc, std::vector<char>& pixels) {
        if (!texture) return false;
        texture->GetDesc(&desc);
        if (!supported(desc.Format) || !desc.Width || !desc.Height || desc.Width > 1280 || desc.Height > 720 ||
            desc.ArraySize != 1 || desc.MipLevels != 1 || desc.SampleDesc.Count != 1) return false;
        if (!staging || width != desc.Width || height != desc.Height || format != desc.Format) {
            auto target = desc;
            target.Usage = D3D11_USAGE_STAGING;
            target.BindFlags = 0;
            target.MiscFlags = 0;
            target.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            staging.Reset();
            if (FAILED(device->CreateTexture2D(&target, nullptr, staging.GetAddressOf()))) return false;
            width = desc.Width;
            height = desc.Height;
            format = desc.Format;
        }
        pixels.resize(static_cast<std::size_t>(width) * height * 4);
        context->CopyResource(staging.Get(), texture);
        D3D11_MAPPED_SUBRESOURCE source{};
        if (FAILED(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &source))) return false;
        const bool redFirst = format == DXGI_FORMAT_R8G8B8A8_UNORM || format == DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
        for (unsigned int y = 0; y < height; ++y) {
            const auto* row = static_cast<const char*>(source.pData) + y * source.RowPitch;
            auto* output = pixels.data() + static_cast<std::size_t>(y) * width * 4;
            for (unsigned int x = 0; x < width * 4; x += 4) {
                output[x] = row[x + (redFirst ? 2 : 0)];
                output[x + 1] = row[x + 1];
                output[x + 2] = row[x + (redFirst ? 0 : 2)];
                output[x + 3] = row[x + 3];
            }
        }
        context->Unmap(staging.Get(), 0);
        return true;
    }

private:
    ID3D11Device* device;
    ID3D11DeviceContext* context;
    ComPtr<ID3D11Texture2D> staging;
    UINT width = 0, height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
};
}

int wmain(int argc, wchar_t** argv) {
    const bool warp = argc == 5 && std::wstring_view(argv[4]) == L"--warp";
    if ((argc != 4 && !warp) || std::wstring_view(argv[1]) != L"receive") {
        std::cerr << "Usage: aperturecue-spout receive NAME INBOX [--warp]\n";
        return 2;
    }
    std::string name;
    for (wchar_t letter : std::wstring_view(argv[2])) {
        if (!((letter >= L'A' && letter <= L'Z') || (letter >= L'a' && letter <= L'z') ||
              (letter >= L'0' && letter <= L'9') || letter == L'-' || letter == L'_')) return 2;
        name.push_back(static_cast<char>(letter));
    }
    const fs::path folder(argv[3]);
    std::error_code error;
    if (name.empty() || name.size() > 48 || !fs::is_directory(folder, error)) return 2;

    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    const auto driver = warp ? D3D_DRIVER_TYPE_WARP : D3D_DRIVER_TYPE_HARDWARE;
    const HRESULT result = D3D11CreateDevice(nullptr, driver, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        nullptr, 0, D3D11_SDK_VERSION, device.GetAddressOf(), nullptr, context.GetAddressOf());
    GUID producer{};
    if (FAILED(result) || FAILED(CoCreateGuid(&producer))) {
        std::cerr << "Could not initialize the Direct3D 11 receiver\n";
        return 3;
    }
    spoutDX spout;
    if (!spout.OpenDirectX11(device.Get())) {
        std::cerr << "The Spout receiver could not open Direct3D 11\n";
        return 3;
    }
    spout.SetReceiverName(name.c_str());
    FrameReader reader(device.Get(), context.Get());
    std::uint64_t sequence = 0;
    HANDLE activeHandle = nullptr;
    std::vector<char> pixels;
    while (true) {
        unsigned width = 0, height = 0;
        HANDLE handle = nullptr;
        DWORD format = 0;
        const bool available = spout.GetSenderInfo(name.c_str(), width, height, handle, format) && handle &&
            width && height && width <= 1280 && height <= 720 && supported(static_cast<DXGI_FORMAT>(format));
        if (activeHandle && (!available || activeHandle != handle)) {
            spout.ReleaseReceiver();
            activeHandle = nullptr;
        }
        if (!available) { std::this_thread::sleep_for(33ms); continue; }
        activeHandle = handle;
        const bool received = spout.ReceiveTexture();
        const bool updated = spout.IsUpdated();
        if (received && !updated && spout.IsFrameNew()) {
            D3D11_TEXTURE2D_DESC desc{};
            if (reader.read(spout.GetSenderTexture(), desc, pixels) && !publish(folder, producer, ++sequence, desc, pixels)) {
                std::cerr << "Could not publish a frame to the selected inbox\n";
                return 4;
            }
        }
        std::this_thread::sleep_for(33ms);
    }
}
