// ApertureCue original implementation. GPL-3.0-or-later.
#pragma once

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string_view>
#include <vector>

namespace aperturecue::ndi {
inline constexpr int maximumWidth = 1280;
inline constexpr int maximumHeight = 720;
inline constexpr int maximumStride = maximumWidth * 4 + 4096;
inline constexpr std::size_t headerSize = 40;

enum class PixelFormat { bgra, bgrx, unsupported };

struct FrameView {
    int width;
    int height;
    int stride;
    PixelFormat format;
    const std::uint8_t* pixels;
};

inline bool isFeedName(std::string_view name) {
    return !name.empty() && name.size() <= 48 && std::all_of(name.begin(), name.end(), [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
               (c >= '0' && c <= '9') || c == '-' || c == '_';
    });
}

inline void putBigEndian(std::uint8_t* output, std::uint64_t value, std::size_t byteCount) {
    for (auto index = byteCount; index > 0; --index) {
        output[index - 1] = static_cast<std::uint8_t>(value);
        value >>= 8;
    }
}

inline bool encode(FrameView frame, const std::array<std::uint8_t, 16>& producer,
                   std::uint64_t sequence, std::vector<std::uint8_t>& output) {
    if (frame.width <= 0 || frame.width > maximumWidth || frame.height <= 0 || frame.height > maximumHeight ||
        !frame.pixels || frame.format == PixelFormat::unsupported || sequence == 0) return false;
    const int tight = frame.width * 4;
    if (frame.stride < tight || frame.stride > maximumStride) return false;

    output.resize(headerSize + static_cast<std::size_t>(tight) * frame.height);
    std::memcpy(output.data(), "ACFRAME1", 8);
    std::copy(producer.begin(), producer.end(), output.begin() + 8);
    putBigEndian(output.data() + 24, sequence, 8);
    putBigEndian(output.data() + 32, frame.width, 4);
    putBigEndian(output.data() + 36, frame.height, 4);
    for (int y = 0; y < frame.height; ++y) {
        auto* row = output.data() + headerSize + static_cast<std::size_t>(y) * tight;
        std::memcpy(row, frame.pixels + static_cast<std::size_t>(y) * frame.stride, tight);
        if (frame.format == PixelFormat::bgrx) {
            for (int alpha = 3; alpha < tight; alpha += 4) row[alpha] = 255;
        }
    }
    return true;
}
}
