# Syphon output

**Devices → Syphon output…** publishes one logical ApertureCue output to other
Syphon applications on the same Mac. Select an output and enter a server name.
Choose the separately built `aperturecue-syphon` executable, then click
**Start Syphon output**. In the receiving application, select that server name.
Use a distinct name when multiple Syphon servers are active. The selected
output's dimensions, assignments, masks, compositing and blackout determine the
published picture. Editor input inspection leaves the published route intact.

Click **Stop output** or close the panel to stop publishing. Replacing the
project, removing the selected logical output or quitting also stops that
session. The helper unregisters the server after three seconds without new
valid frames. Start a new session to resume it. Publication starts only on
explicit request and the project file carries no helper path or session state.

## Build and run

Build against a macOS arm64 Syphon framework as described in the video input
guide. The same helper supports both receiving and sending. The base macOS
application uses the installed Apple SDK. [Helper build instructions](external-video-spec.md)

```sh
optional/syphon/build.sh '/path/to/Syphon.framework' /tmp/aperturecue-helpers
dist/ApertureCue.app/Contents/MacOS/ApertureCue --syphon-output-test /tmp/aperturecue-helpers/aperturecue-syphon 120
```

The test runs a receiver in a second process using the official Syphon Metal
client. It checks asymmetric colors, channel order, dimensions and output
routing. It also exercises blackout, application-side disarm, reacquisition and
document replacement. Omit the final duration to run the functional checks
alone. An explicit duration from 10 to 300 seconds records the receiver's
fresh frames, the number of completed compositor writes and the app's resident
memory at one-second intervals. Results are written to
`artifacts/local/syphon-output/report.json`.

## Scope

The sender uses a separate instance of the production Metal compositor and one
asynchronous readback/write at a time. Frames travel through a private mode
`0700` temporary directory using the same BGRA8 record as the external video
inbox. The session atomically replaces one file and the separate helper uploads
it to OpenGL for publication through the upstream Syphon server. The picture
uses SDR BGRA8 and is scaled to fit within 1280×720 with its aspect ratio
preserved. The host limits requests to at most 24 per second. Effective cadence
depends on successful render, write, helper scheduling and the editor tick.
This pipeline uses host-memory copies. HDR, zero-copy rendering, physical video
output and compatibility across third-party applications have separate checks.

The official Syphon framework is provided by the operator and the BSD-licensed
framework and optional helper are outside the base application archive.
[Upstream sources and notices](https://github.com/Syphon/Syphon-Framework)
