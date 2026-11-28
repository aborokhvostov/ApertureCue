// ApertureCue original implementation. GPL-3.0-or-later.
#include "../FrameRecord.hpp"

#include <cassert>
#include <cstdio>
#include <limits>

using namespace aperturecue::ndi;

int main() {
    const std::array<std::uint8_t, 16> producer{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16};
    const std::array<std::uint8_t, 24> pixels{
        24, 92, 222, 1, 24, 92, 222, 2, 222, 222, 222, 222,
        212, 42, 24, 3, 212, 42, 24, 4, 222, 222, 222, 222
    };
    std::vector<std::uint8_t> record;
    FrameView image{2, 2, 12, PixelFormat::bgrx, pixels.data()};
    assert(encode(image, producer, 0x0102030405060708ULL, record));
    const std::vector<std::uint8_t> expected{
        'A','C','F','R','A','M','E','1', 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,
        1,2,3,4,5,6,7,8, 0,0,0,2, 0,0,0,2,
        24,92,222,255,24,92,222,255,212,42,24,255,212,42,24,255
    };
    assert(record == expected);
    image.format = PixelFormat::bgra;
    assert(encode(image, producer, 1, record));
    assert(record[43] == 1 && record[47] == 2 && record[51] == 3 && record[55] == 4);
    std::puts("PASS ACFRAME1 golden BGRA and BGRX records, row padding and alpha handling");

    for (auto invalid : std::array<FrameView, 8>{
             FrameView{0, 2, 12, PixelFormat::bgra, pixels.data()},
             FrameView{2, -2, 12, PixelFormat::bgra, pixels.data()},
             FrameView{maximumWidth + 1, 2, 12, PixelFormat::bgra, pixels.data()},
             FrameView{2, maximumHeight + 1, 12, PixelFormat::bgra, pixels.data()},
             FrameView{2, 2, -12, PixelFormat::bgra, pixels.data()},
             FrameView{2, 2, std::numeric_limits<int>::max(), PixelFormat::bgra, pixels.data()},
             FrameView{2, 2, 12, PixelFormat::unsupported, pixels.data()},
             FrameView{2, 2, 12, PixelFormat::bgra, nullptr}}) {
        const auto previous = record;
        assert(!encode(invalid, producer, 2, record));
        assert(record == previous);
    }
    assert(!encode(image, producer, 0, record));
    assert(isFeedName("ndi-A_0") && !isFeedName("../ndi") && !isFeedName("x/y") && !isFeedName(""));
    std::puts("PASS dimensions, pixel format, pointer, stride, sequence and path-component validation");
}
