# ApertureCue

Independent, open source projection mapping for macOS, with a portable Swift core. ApertureCue is an early desktop application developed from its own code and assets. MadMapper 6 is a functional reference; feature equivalence has **not** been reached.

The current application contains a Metal compositor, editable perspective quad, triangle and ellipse cages, textured polyline/cubic Bezier paths with separate input and output geometry, image/video import through macOS media frameworks, transport controls, separate display outputs, project saving and undo/redo. Assignable image/video montage sources support trim, positive rate, loop and Black/Skip gaps, alongside armed inspector recording, selective surface cues with 15 atomic field masks, native Scenes/Montage editors and an independent show runtime. Montage clips are silent; overlap/crossfade and reverse remain open. Earlier stages remain available in release history. Older project versions migrate on load, and older binaries reject newer schemas. Further implemented layers include regular and bounded Bézier input/output warps with explicit source linking, freehand strokes and numeric transforms, multiple polygon/cubic masks at layer/group/global scope, chroma/luma key and color FX, an expression material editor with a declared ISF subset, SVG raster import, video-wall tiling, edge ramps and previous-generation output feedback. Hierarchical projective groups support isolation, whole-group blend/FX and masks, alongside full/selective surface snapshots, graphical Hold/Linear/Bezier parameter automation, a live camera adapter, local OSC/MIDI controls and basic LED strip mapping with a simulator and opt-in UDP output. OBJ import bakes a static pinhole projection into editable quad patches; it is not a depth-buffered 3D scene. Exact verification and remaining limitations are recorded in [status](docs/status.md), with an [84-function research matrix](docs/feature-matrix.md).

The schema 13 application adds independent per-source Play/Pause/Seek/Follow,
saved trim and signed-speed playback modes, frozen folder image sequences,
PCM channel routing and revision-bound recovery. The original Media demo and
new source controls are documented in the [user guide](docs/user-guide.md);
[Stage 3 evidence](docs/stage-3-completion.md) separates automatic, visible and
hardware verification.

Show control in schema 14 adds Conductor banks and parallel automation cells,
a signal graph, scene easing, bounded Jump markers, key-range retiming, local
schedule/ICS, OSC and virtual MIDI tracks, external clock recovery, and
signed-rate video/PCM montage with adjacent crossfades. The original
`Demo/ShowControl.aperturecue.json` shows standalone automation cells and master
markers. [Stage 4 behavior and verification](docs/stage-4-completion.md)

Stage 5 adds saved OSC and MIDI mappings tied to persistent surface and scene
IDs, input Learn, selected-device feedback and reconnect, and a local OSCQuery
service. Lighting adds targeted Art-Net discovery and IPv4 sACN multicast with
optional synchronization. Open `Demo/ControlMapping.aperturecue.json` and
choose **Show → Control mappings…**. [Stage 5 scope](docs/stage-5-completion.md)

Stage 6 adds structured fixture patches, 8/16-bit channel definitions,
route-specific video sampling, CSV/JSON/SVG layouts, a universe monitor, DMX
recording, scan capture imports and optional lighting adapters. Open
`Demo/LightEngine.aperturecue.json` and choose **Light → DMX monitor…** to preview
the procedural RGBW matrix and animated position channels. [Stage 6 scope](docs/stage-6-completion.md)

Stage 7 adds a local external video inbox, a separately built Syphon helper,
and explicitly armed PJLink, Firmata, MIDI Time Code and gamepad sessions. A separately built Ableton Link helper also supports scene launch at the next four-beat boundary.
Open `Demo/ExternalVideo.aperturecue.json` and use **Devices → External video…**.
[Video producer and Syphon helper](docs/external-video-spec.md) · [Ableton Link scene recall](docs/ableton-link.md) · [Stage 7 scope](docs/stage-7-completion.md)

Alpha 21 adds [Syphon output](docs/syphon-output.md), embedded HEIF/JPEG depth
image import, [Ableton Link transport following](docs/ableton-link.md) and a
[separate Stream Deck plugin](docs/stream-deck.md) for local OSC.

The source tree also provides an optional [NDI input helper and test sender](docs/ndi-input.md).
The helper is built separately against locally supplied NDI 6 headers and uses
the operator's runtime library. [NDI SDK terms](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing)

The Stage 8 camera fit uses paired 3D landmarks and image pixels to import a
calibrated OBJ projection as editable surfaces. [Workflow and example](docs/camera-calibration.md)

**File → Import live OBJ…** embeds a mesh in the project and renders it through a Metal depth buffer. Set its camera, media texture and output in **Live OBJ settings…**. [Live OBJ workflow](docs/live-obj.md)

**File → Live OBJ lighting…** applies ambient and directional light using authored OBJ normals and geometric fallbacks. **File → Structured light scanner → Automatic capture…** presents Gray-code patterns on a selected display, captures settled camera frames, and saves a camera-to-projector map. [OBJ lighting](docs/live-obj.md#освещение-модели) · [Scanner workflow](docs/structured-light.md)

**File → Export Video…** renders one output and timeline range to H.264 MP4 with montages, scheduled scene recalls and optional stereo AAC. [Offline video workflow and limits](docs/offline-video.md)

**File → Export Portable Show…** can add stereo WAVE, sampled fixture levels and ILDA stroke centerlines to a relocatable `.acshow` folder. **File → Play Portable Show…** plays the movie and synchronizes the light and vector simulators to its clock. [Portable show workflow and format](docs/portable-show.md)

**File → Generate Material…** can use an optional local provider. The base app works independently of the provider. [Provider contract](docs/material-provider.md)

The Windows/Linux port shares the project engine with macOS. Its Electron/WebGL 2 desktop supports projection editing, scheduled scenes, MP4 export through external FFmpeg and `.acshow` playback. [Windows and Linux installation and feature scope](docs/desktop-port.md)

[Download the Apple Silicon development build (alpha 25)](https://github.com/aborokhvostov/ApertureCue/releases/tag/v0.1.0-alpha.25). The archive includes the live OBJ exercise, calibration files and original demos. The app uses ad hoc signing without notarization. [Archive verification and checksum](docs/verification/distribution.md#alpha-25)

Alpha 20 passed 215 XCTest each on macOS and Linux. The optimized app passed 29 modes, with 10 repeated from the ZIP and a separate Syphon interoperability test. [GitHub Actions](https://github.com/aborokhvostov/ApertureCue/actions/runs/45968409998) · [Stage 7 evidence](docs/stage-7-completion.md)

Alpha 19 completes the declared Stage 6 software checks. [Exact-source CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/45958866571) passed 199 XCTest on each macOS and Linux. The optimized app passed 24 modes, with eight tested again after ZIP extraction. Physical fixture, camera, USB and SPI checks have separate gates.

[Alpha 18](https://github.com/aborokhvostov/ApertureCue/releases/tag/v0.1.0-alpha.18) completes the declared Stage 5 software checks. [Exact-source CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/45952678380) passed 183 XCTest on each macOS and Linux. The optimized app passed 20 modes, with seven focused modes repeated from the ZIP.

[Alpha 17](https://github.com/aborokhvostov/ApertureCue/releases/tag/v0.1.0-alpha.17) completes the declared Stage 4 software checks. [Exact-source CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/45946371538) passed 171 XCTest on each macOS and Linux. The scoped visible workflow and seven extracted-app modes also passed.

Alpha 16 completes the declared Stage 3 software criteria. [Exact-source CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/45895275823) passed 154 actual XCTest on each macOS/Linux, alongside production media/editor/audio/recovery, scoped visible workflow and fresh-archive checks. Physical camera/audio wiring, audible AV synchronization and show-length stability remain open. Open Media/Media.aperturecue.json and use Sources to try the new controls.

Alpha 15 completes the declared Stage 2 software criteria: independent input/output warps, projective/isolated groups, scoped masks, FX/materials, SVG/wall/edge ramps and delayed feedback. It includes a procedural Composition demo and uses schema 12. [Acceptance and limitations](docs/stage-2-completion.md); [exact-source CI](https://github.com/aborokhvostov/ApertureCue/actions/runs/45881995353) passed 133 XCTest per platform on macOS and Linux. Physical projection and long-show gates remain open.

Alpha 14 adds exact polygon mask vertex coordinates, closed-edge insertion and removal within 3…128 points. It retains schema 11 and the existing lock/history/scene behavior.

Alpha 13 adds source UV / output canvas polygon masks, inversion and independent mask feather. Schema 11 preserves earlier projects’ source masks.

Alpha 12 remembers fullscreen display assignments by UUID. The same output can keep a preview open alongside fullscreen. Schema 10 preserves earlier project routes and asks for a display when opening a legacy output fullscreen.

Alpha 11 lets you move each of the three triangle vertices inside the perspective cage. Schema 9 saves the vertices with the surface and Shape cue field. Earlier projects open with their original triangle shape.

Alpha 10 adds per-surface geometry locks for canvas and inspector editing. Schema 8 stores the lock independently of scenes. Projects from versions 0–7 open with unlocked geometry.

## Build and launch

Requirements: macOS 13 or later, a Metal-capable Mac, and Xcode Command Line Tools or Xcode with Swift 5.9 or later. The native build uses only the installed Apple SDK and Swift toolchain; it downloads no application dependencies.

```sh
./scripts/build.sh
open dist/ApertureCue.app
```

The script creates an app for the current CPU architecture and applies a local ad hoc signature. It does not produce a notarized universal release.

Generate the original demonstration project, then open it:

```sh
dist/ApertureCue.app/Contents/MacOS/ApertureCue --generate-demo examples/Demo
dist/ApertureCue.app/Contents/MacOS/ApertureCue examples/Demo/Demo.aperturecue.json
```

`Demo/Composition.aperturecue.json` is an additional original procedural demo of warped materials, isolated groups, cubic masks and two logical routes. Generate it alone with `--generate-composition-demo examples/Demo`; it requires no external media or displays.

The media demo contains a generated calibration PNG, a generated H.264 MOV and two surfaces with snapshot transitions. Use **Import…** for your own image or video, **Output geometry** to move corners, **Input region** to select the source area, then **Outputs…** to choose a display. The [user guide](docs/user-guide.md) describes the controls and file format.

Use File → **Collect portable project…** to write a new folder containing `project.aperturecue.json` and copied media under UUID-based filenames. Collection runs in the background and publishes the folder only after copying and validation succeed. The open project stays in place; camera entries retain device identities rather than becoming recorded media.

On a healthy Swift Package Manager installation, the normal developer workflow is also available:

```sh
swift build -c release
swift test
.build/release/ApertureCue
```

The native build script is a fallback for the local toolchain where SwiftPM manifest linking is broken. The same core test bodies can be run through `./scripts/test-core.sh` when local XCTest is unavailable. It substitutes a small assertion runner and does not replace a genuine SwiftPM/XCTest CI run.

## Verification

```sh
./scripts/test-core.sh
dist/ApertureCue.app/Contents/MacOS/ApertureCue --media-playback-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --media-soak-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --audio-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --durability-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --self-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --composition-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --camera-calibration-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --live-obj-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --structured-light-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --structured-light-live-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --offline-video-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --portable-show-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --live-composition-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --live-editor-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --protocol-loopback
dist/ApertureCue.app/Contents/MacOS/ApertureCue --control-mapping-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --midi-control-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --osc-query-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --lighting-transport-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --light-engine-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --dmx-sequence-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --led-scan-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --lighting-adapter-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --external-video-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --pjlink-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --firmata-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --midi-time-code-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --gamepad-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --lighting-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --editor-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --conductor-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --show-schedule-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --show-control-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --montage-test
dist/ApertureCue.app/Contents/MacOS/ApertureCue --benchmark
```

`--offline-video-test` encodes and decodes original audiovisual fixtures. Pass a new `.mp4` path after the flag to retain the verified montage and scenes with stereo AAC.
`--portable-show-test` checks export, relocation, WAV/DMX/ILDA round-trip and AVPlayer timing. Pass a new `.acshow` path to retain its generated fixture. The separate localhost provider test runs with `python3 scripts/test-material-provider.py dist/ApertureCue.app/Contents/MacOS/ApertureCue`.

The scanner's visible, camera-free display test opens an AppKit test window and presents two grayscale patterns. Bring the test window forward if macOS leaves it in the background.

```sh
open -n -W -a "$PWD/dist/ApertureCue.app" --args --structured-light-presenter-test "$PWD"
```

On a prepared optical rig, the following runs the production scanner with a 32-pixel cell and 250 ms settling time. Pass the display's name, the 1-based camera number shown in **Automatic capture…**, and an existing local folder. The test starts camera capture and shows fullscreen patterns on that display.

```bash
open -n -W -a "$PWD/dist/ApertureCue.app" --args --structured-light-hardware-test "Projector display name" 2 32 250 /tmp
```

The GPU tests require a logged-in macOS graphics session. `--media-playback-test` checks per-source transports/modes, exact seek generations/PTS/colors, frozen image frames/cache bounds and camera simulator loss/replacement. `--media-soak-test` adds a 120-second four-source H.264 interval, separately reporting missing pulls, PTS age and clock drift; it is not show-length or physical AV synchronization evidence. `--audio-test` uses the actual PCM reader/engine in silent offline mode, without starting hardware audio. `--durability-test` uses an original isolated temporary project and SIGKILL of its own guarded writer, verifying recovery and stale/corrupt preservation. Reports are under `artifacts/local/media-playback/`, `audio-test/` and `durability/`. `--live-editor-test` exercises the visible editor with its production timer, material clock, static overlay retention, native Input/Output actions and auto-resize; its report is `artifacts/local/live-editor/report.json`. `--live-composition-test` shows an original 1920×1080 composition and records a bounded main-queue probe plus drawable-wait/cancellation/recovery fixtures in `artifacts/local/live-composition/report.json`; it does not measure optical refresh or certify throughput. `--composition-test` writes `artifacts/local/composition-test.json` with production material/FX, isolated groups, scoped masks, warped source coordinates, edge ramps and delayed feedback checks; CPU cache accounting and GPU lifetime bounds are tested separately from physical hardware. `--editor-test` checks production document methods/native hidden controls and writes `artifacts/local/editor-test/report.json`. `--montage-test` checks generated H.264 temporal/rotation/low-FPS/variable-frame fixtures through production readers, true PTS coverage, gap composition, bounded decoder concurrency and ordinary-source isolation, writing `artifacts/local/montage-test.json`. `--self-test` exercises the production Metal shader and AVFoundation path and writes `artifacts/local/self-test.json`, original test media and image results. `--protocol-loopback` checks real localhost OSC delivery and MIDI parsing. `--lighting-test` exercises production GPU composition → fixture sampling → UDP ports 6454/5568 → packet decode and writes `artifacts/local/lighting-test.json`; it does not certify physical nodes. `--benchmark` presents real visible drawables and writes `artifacts/local/live-benchmark.json`. The self-test's separate offscreen readback benchmark is not live presentation FPS.

Local core, production-render/media, OSC/MIDI and lighting loopback checks have passed during development; native bundle launch and an initial visible GUI rendering inspection have also been performed. The short benchmark uses procedural sources and does not establish video throughput or show-length stability. See the dated [status report](docs/status.md) and [stored verification reports](docs/verification) for exact revision, counts, environment, scope and outstanding manual workflow checks.

The four Stage 5 modes cover persistent mappings, actual CoreMIDI virtual
endpoints, a separate OSCQuery HTTP/WebSocket and local DNS-SD client, and
controlled Art-Net and sACN UDP receivers. They write reports under
`artifacts/local/`. The sACN multicast check receives on the Mac's loopback
interface and checks the destination group from the received packet metadata.

Stage 7 has independent Syphon and Ableton Link tests with separately built
helpers. The [Syphon format](docs/external-video-spec.md) and [Link setup](docs/ableton-link.md)
describe the helpers and the test scope.

GitHub Actions runs a macOS build and package job, a Linux Swift 6 core job, and a separate Windows and Ubuntu desktop matrix. The desktop matrix builds installers, runs the installed application on virtual displays, exports and decodes H.264/AAC, and checks five minutes of repeated `.acshow` playback. Each preview cites its exact verified revision. Physical projectors, external displays and lighting devices have separate verification requirements.

To assemble the current Apple Silicon development distribution after building and generating the demo:

```sh
./scripts/package.sh
```

It verifies the app signature and writes `dist/ApertureCue-macOS-arm64.zip` with the app, Demo, license/notices and `START-HERE.txt`, then prints its SHA-256. This packaging path is for the current arm64 build; it does not create an Intel/universal or notarized binary. See [packaging notes](docs/packaging.md).

## Scope and next stages

The larger goal remains a complete projection/video/light/show tool. [Roadmap](docs/roadmap.md) retains broader media timing/durability, a full timeline editor, fixture definitions and advanced network lighting, external video SDKs, audio routing, 3D/calibration, standalone playback and platform ports as explicit stages. Basic automation and LED output do not complete those larger subsystems; simulated devices remain distinct from hardware compatibility.

Useful documents: [architecture](docs/architecture.md), [behavior specification](docs/behavior-spec.md), [research and sources](docs/research.md), [contributing](CONTRIBUTING.md), [change log](CHANGELOG.md).

## License and provenance

Copyright (C) 2026 ApertureCue contributors. Unless a file states otherwise, the original source code, documentation and generated demonstration assets in this repository are licensed under the GNU General Public License, **version 3 or (at your option) any later version**, SPDX `GPL-3.0-or-later`. The complete canonical GPLv3 text is in [LICENSE](LICENSE). The program is provided without warranty, as described there.

[Third-party notices](THIRD_PARTY_NOTICES.md) distinguish the Swift toolchain license from macOS system frameworks. No MadMapper code, shaders, graphics, binaries or user projects are included. ApertureCue is independent and is not endorsed by MadMapper's authors.

The required Art-Net protocol credit appears in the [user guide](docs/user-guide.md#protocol-credits). OEM registration is pending; this development subset does not claim complete Art-Net 4 conformance.
