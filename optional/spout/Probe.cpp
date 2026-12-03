// SPDX-License-Identifier: GPL-3.0-or-later
#include <d3d11.h>
#include <wrl/client.h>
#include <SpoutDX.h>

#include <array>
#include <chrono>
#include <cstdint>
#include <iostream>
#include <string_view>
#include <thread>

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using Microsoft::WRL::ComPtr;

constexpr unsigned int width = 16, height = 8;
using Pixels = std::array<unsigned char, width * height * 4>;

Pixels pattern() {
    Pixels result{};
    for (unsigned int y = 0; y < height; ++y) {
        for (unsigned int x = 0; x < width; ++x) {
            const auto offset = 4 * (y * width + x);
            const auto level = static_cast<unsigned char>(16 + y * 24 + x * 2);
            result[offset] = result[offset + 1] = result[offset + 2] = level;
            result[offset + 3] = 255;
        }
    }
    return result;
}

bool send(spoutDX& spout, const char* name) {
    spout.SetSenderName(name);
    spout.SetSenderFormat(DXGI_FORMAT_R8G8B8A8_UNORM);
    const auto pixels = pattern();
    const auto deadline = Clock::now() + 16s;
    unsigned int sent = 0;
    while (Clock::now() < deadline) {
        if (spout.SendImage(pixels.data(), width, height)) ++sent;
        std::this_thread::sleep_for(30ms);
    }
    spout.ReleaseSender();
    std::cout << "Spout sent " << sent << " original textures\n";
    return sent > 0;
}

bool receive(spoutDX& spout, const char* name) {
    spout.SetReceiverName(name);
    const auto expected = pattern();
    Pixels received{};
    const auto deadline = Clock::now() + 13s;
    while (Clock::now() < deadline) {
        if (spout.ReceiveImage(received.data(), width, height) && !spout.IsUpdated() &&
            spout.GetSenderWidth() == width && spout.GetSenderHeight() == height && received == expected) {
            std::cout << "PASS Spout: separate process supplied all " << width * height << " expected pixels\n";
            spout.ReleaseReceiver();
            return true;
        }
        std::this_thread::sleep_for(20ms);
    }
    spout.ReleaseReceiver();
    std::cerr << "Spout timed out while waiting for the named texture and expected pixels\n";
    return false;
}
}

int main(int argc, char** argv) {
    if (argc != 4 || (std::string_view(argv[1]) != "send" && std::string_view(argv[1]) != "receive") ||
        (std::string_view(argv[3]) != "warp" && std::string_view(argv[3]) != "hardware") ||
        std::string_view(argv[2]).empty() || std::string_view(argv[2]).size() > 64) {
        std::cerr << "Usage: aperturecue-spout-probe send|receive NAME warp|hardware\n";
        return 2;
    }
    const auto driver = std::string_view(argv[3]) == "warp" ? D3D_DRIVER_TYPE_WARP : D3D_DRIVER_TYPE_HARDWARE;
    ComPtr<ID3D11Device> device;
    const auto result = D3D11CreateDevice(nullptr, driver, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
        D3D11_SDK_VERSION, device.GetAddressOf(), nullptr, nullptr);
    if (FAILED(result)) {
        std::cerr << "D3D11CreateDevice failed with HRESULT 0x" << std::hex << static_cast<std::uint32_t>(result) << '\n';
        return 3;
    }
    spoutDX spout;
    if (!spout.OpenDirectX11(device.Get())) {
        std::cerr << "Spout could not use the selected D3D11 device\n";
        return 3;
    }
    const bool ok = std::string_view(argv[1]) == "send" ? send(spout, argv[2]) : receive(spout, argv[2]);
    spout.CloseDirectX11();
    return ok ? 0 : 1;
}
