# Stage 7 · External media and hardware

The current work adds a same-user external frame inbox, a separately built
Syphon receiver, projector control, Arduino input/output, MIDI Time Code,
macOS gamepad controls and optional Ableton Link scene launches. Devices
and clocks are session-based.
Only the external feed reference is added to project schema 17.

| Matrix | Working or pending path |
|---|---|
| V13 Syphon | Explicit-source optional macOS helper built against the public BSD upstream framework. It copies the latest frame to the app's bounded local inbox. The independent-process interoperability test uses the upstream OpenGL fixture source and Metal receiver. Alpha 21 adds output for one logical route and verifies a 120-second independent-client run at 640×360. Third-party profiles, zero-copy and larger workload measurements remain open. |
| V14 Spout | A separate probe built against Spout 2.007.018 and transferred a named Direct3D 11 texture between two WARP processes on Windows. The desktop adapter assigns a sender through an optional receiver. Windows CI verified editor pixels, stale blackout, recovery after restarting the sender and persistence of the surface binding. Physical adapter and third-party sender checks remain open. [Official BSD SDK](https://github.com/leadedge/Spout2/releases/tag/2.007.018) · [Windows editor CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/47129610582) |
| V15 NDI | ApertureCue provides an independent optional receiver and original test sender. The helper compiles against separately supplied public headers and loads an explicitly selected NDI 6 runtime. Real discovery, frame transfer, latency and recovery acceptance require the licensed runtime. [Setup and test](ndi-input.md) · [NDI distribution terms](https://docs.ndi.video/all/developing-with-ndi/sdk/software-distribution) |
| V16 Blackmagic/Canon | Existing macOS AVCapture input can list devices exposed by the OS. No DeckLink or Canon SDK/device combination was available for native integration. Camera models and driver versions require device-specific checks. [Desktop Video SDK](https://sdk-doc.blackmagicdesign.com/decklink-sdk/) · [DeckLink SDK terms](https://downloads.blackmagicdesign.com/EULA/DeckLink/DeckLink-End-User-License-Agreement.pdf) · [Canon compatibility list](https://developercommunity.usa.canon.com/resource/1727731595000/CDC_EDSDKRAW_Compat_List) |
| V17 Depth/legacy | Alpha 21 imports embedded HEIF/JPEG depth or disparity to a PNG through AVDepthData and ImageIO. Live depth and legacy device backends remain open. The upstream RealSense documentation advertises partial macOS capabilities. Platform and device subsets remain open. [RealSense macOS scope](https://github.com/realsenseai/librealsense/blob/master/doc/installation_osx.md) |
| H04 PJLink | Class 1 status, power and AV mute against a single explicit IPv4 endpoint. Verified against an original simulator. [Protocol and security scope](pjlink-spec.md) |
| H05 Firmata | Explicit buffered serial connection, handshake/capabilities, selected input and a mapped show control, explicit digital write and readback. [Firmata scope](firmata.md) |
| H06 Control surfaces | Existing MIDI mapping and feedback plus explicit GameController extended-profile face-button mappings in the active macOS app. Alpha 21 adds a separate Stream Deck OSC key plugin. Its simulated host and local route pass. Elgato host, vendor profiles and physical controllers remain open. |
| N06 Synchronization | Existing localhost OSC clock and selected CoreMIDI Time Code support explicit clock ownership, loss and recovery. An opt-in Ableton Link helper supplies tempo and phase for the next four-beat scene launch. Alpha 21 follows remote Play and Pause when explicitly enabled. Variable-rate media and free-running timeline alignment remain open. [Link timing and test plan](https://ableton.github.io/link/) |

The base application uses the Apple SDK, independently of the optional
helpers. Its archive contains the ad hoc signed app, original demo assets
and notices. Tests use original frame patterns, virtual endpoints, serial
PTYs and loopback responders. Physical model compatibility requires testing
the concrete device, firmware and macOS driver with its production path.

[External video inbox](external-video-spec.md)

## Alpha 20 verification

[Alpha 20](https://github.com/aborokhvostov/ApertureCue/releases/tag/v0.1.0-alpha.20) publishes the tested macOS work in schema 17. Windows and vendor media, depth input, Ableton Link media/timeline rate and Start/Stop Sync, sustained Syphon throughput and physical device profiles keep the full stage open.

| Gate | Result |
|---|---|
| Portable core | 215 methods ran locally in the standalone assertion harness with zero failed assertions. [Local report](verification/stage-7/core-summary.json) |
| GitHub Actions | 215 XCTest each on macOS and Linux, zero failures. The macOS job built SwiftPM release, signed the native app ad hoc and archived it with the original examples. [Run](https://github.com/aborokhvostov/ApertureCue/actions/runs/45968409998) |
| Original media | The 96×64 BGRA8 input restored one Metal surface and logical output across producer loss. The independent Syphon helper at upstream `f4761677a45b8034a3c2069ec0f3d2553da81fba` produced exact RGBA `[221, 92, 23, 255]`, black, then the source color again. [Inbox checks](verification/stage-7/external-video.json) · [Syphon checks](verification/stage-7/syphon-loopback.json) |
| Devices | The PJLink TCP simulator verified auth, status, writes and cancellation. The Firmata PTY verified exact serial input and individual pin output, reboot and remapping. Virtual gamepads verified focus and action routing. [PJLink](verification/stage-7/pjlink.json) · [Firmata](verification/stage-7/firmata.json) · [Gamepad](verification/stage-7/gamepad.json) |
| Time code | A separate virtual CoreMIDI source verified locate, play, dropout, arbitration and reacquisition. Maximum phase error across 74 samples was 0.449 ms. [MIDI Time Code](verification/stage-7/midi-time-code.json) |
| Native regression | 29 modes passed on the macOS 26.6.2 MacBook Air M2, Apple M2 GPU, 8 GiB. The 120.015-second managed media workload used four H.264/MOV 160×96 sources at 30 fps without outputs. 112 out of 13,952 pulls had no eligible frame. Maximum legacy drift was 124.464 ms and maximum managed PTS age was 198.516 ms. An initial CoreMIDI fixture client creation failed before the adapter was exercised. Two exact-binary repeats passed. [Mode results](verification/stage-7/production-modes.json) · [Media soak](verification/stage-7/media-soak.json) · [CoreMIDI retries](verification/stage-7/midi-control-startup.json) |
| Visible operator workflow | An isolated diagnostic app discovered and assigned an original CLI source, showed `Receiving`, and disabled assignment when the inbox stopped. The MIDI Time Code panel opened disarmed. The extracted app opened the packaged demo and showed both the inbox and Link initially disarmed. [Diagnostic workflow](verification/stage-7/manual-diagnostic.json) · [Extracted app](verification/stage-7/manual-release.json) |
| Fresh archive | Ten modes passed again after extracting the identical signed app and original demo bytes. The public tag and both asset digests match the verified local files. [Distribution record](verification/stage-7/distribution.json) · [Release record](verification/stage-7/release.json) |
| Hardware | Device-specific reports remain open for projectors, Arduino boards, MIDI timecode, gamepads, camera and specialty captures. Throughput across third-party Syphon sources and live-rig CPU/GPU use remain unmeasured. |
| Ableton Link | Independent test peers supplied real tempo and phase in an isolated software network. The app dispatched one queued scene on the next four-beat boundary and cleared pending launches after loss. The maximum phase difference across 24 common-time readings was 0.000003 beats. [Link verification](verification/stage-7/ableton-link.json) |

The offscreen Metal check rendered 300 frames at 640×360 with two procedural surfaces and one output. It measured 432.9 readbacks per second and 0.201 ms mean GPU execution per command. The short Syphon and Link tests also recorded process CPU time and peak memory. [Offscreen workload](verification/stage-7/self.json) · [Helper resource measurements](verification/stage-7/helper-resources.json) · [Visible synthetic composition](verification/stage-7/live-composition.json) · [Test regressions](verification/stage-7/test-harness-regressions.json)


## Alpha 21

The optimized macOS app passed 34 native modes. Eight modes also passed from a fresh extraction. The Art-Net probe and one extracted MIDI Time Code run passed their isolated retries. The initial longer Syphon run missed discovery, and an isolated repeat passed at 640×360. [Native modes](verification/stage-7/alpha-21/native-modes.json) · [Archive checks](verification/stage-7/alpha-21/distribution.json) · [CI](verification/stage-7/alpha-21/ci.json)

- The official independent Syphon receiver verified the selected route, pixel orientation, blackout, route removal and document replacement. It observed 2,124 frames from 2,555 writes in 120.001 seconds. App RSS ranged from 14,417,920 to 70,500,352 bytes. [Syphon output](verification/stage-7/alpha-21/syphon-output.json)
- Native ImageIO and AVDepthData decoded HEIF Float32 depth and JPEG Float16 disparity fixtures, preserving orientation. The app imported the derived PNG and read four exact grayscale Metal samples. [Depth image](verification/stage-7/alpha-21/depth-image.json)
- Two separate Link processes verified opt-in Play and Pause, position preservation, local overrides and OSC clock priority. The recorded native transport phase was 0.036138 beats. [Link transport](verification/stage-7/alpha-21/ableton-link.json)
- Elgato CLI validated and packed the optional plugin. A test host supplied a key event over WebSocket and verified playback through the native OSC mapping. [Stream Deck](verification/stage-7/alpha-21/stream-deck.json) · [Tooling](verification/stage-7/alpha-21/stream-deck-tooling.json)
- The extracted app opened normally. Devices listed both additions, and the Syphon panel waited for the helper to be selected. [Manual check](verification/stage-7/alpha-21/manual.json)

The Spout probe uses separate processes, a generated 16×8 pixel pattern and the official SDK obtained at build time. No SDK binaries or third-party media are included in the base package. NDI needs its runtime and a sender for interoperability. Specialized capture and live depth need the respective runtimes and devices. Link arrangement sync, cross-device timing and hardware profiles have separate acceptance gates. [Probe source](../optional/spout/) · [NDI SDK licensing](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing) · [Local capability inventory](verification/stage-7/alpha-21/availability.json)
