# Ableton Link scenes and transport

**Show → Ableton Link…** can recall a selected scene on the next four-beat boundary. The panel shows the helper name, peer count, tempo, beat, and phase in the four-beat quantum. An optional transport mode follows a peer’s Play and Pause actions.

## Build and connect

Use a clean checkout of Ableton Link 4.1.1 at `5ba907ae027a8c2ec8824463e37296dcefc5e9be`, with its Asio submodule at `8806a6803cde7054c3049d3666d3ec36786568c5`. From the ApertureCue checkout, run `optional/link/build.sh /path/to/Link-4.1.1 /path/to/helper-output` with the macOS developer tools installed. The build writes `aperturecue-link` in the chosen directory and does not fetch dependencies. Use **Choose helper…** in the panel to select that executable. [Ableton Link 4.1.1 source](https://github.com/Ableton/link/tree/5ba907ae027a8c2ec8824463e37296dcefc5e9be)

Click **Connect to Link on LAN** to join the Link session on your local network. ApertureCue starts with Link off and stores the connection only for the current panel session. An existing Link participant must be present to queue a scene. [Ableton Link concepts](https://ableton.github.io/link/)

Select a scene, then click **Queue cue on next bar**. The scene recalls once after the next confirmed four-beat boundary. A new choice replaces the pending recall. Click **Cancel queued cue** to clear it. The panel also cancels a pending cue on a timeline edit, local seek or discontinuity, scene edit, peer loss reported by Link, bridge loss, or project replacement. Abrupt peer loss is detected on Link's discovery expiry. Closing the panel disconnects Link and clears the pending cue.

## Follow remote Play and Pause

Enable **Follow Link Start/Stop** before connecting. Rebuild the optional helper for this mode. After joining, the first fresh peer state establishes a baseline. A subsequent Play resumes the paused show on the next four-beat boundary from its current position. A Pause holds the current playhead and cancels any pending start. At the timeline or loop end, move the playhead before sending a new Play. A local transport action, changed peer count or stale stream clears any pending start. Armed OSC and MIDI Time Code clocks have priority. Local transport changes stay in ApertureCue, and the helper observes session tempo and transport. The show clock advances at its normal rate after Play. Arrangement position, variable-rate media playback and cross-device launch timing need separate tests.

## Test and distribution scope

Pass `--fixtures` as a third build argument to get the separately compiled bridge and controllable peer under `fixtures/`. They use a temporary upstream header overlay to bind IPv4 multicast to macOS loopback and a private group. Run `ApertureCue --ableton-link-test /path/to/fixtures/aperturecue-link /path/to/fixtures/aperturecue-link-peer` against the application's executable. The native test measures phase at common monotonic timestamps and checks cue recall, cancellation, peer recovery, opt-in Play and Pause, clock priority and local transport isolation. It writes `artifacts/local/ableton-link/report.json`. The test scope is two same-host processes and a hidden native editor.

The standard app builds without the helper, SDK, or test overlay. The optional helper compiles the public Link source under GPL-2.0-or-later with standalone Asio under the Boost Software License 1.0. Distribution of a prebuilt helper would require publishing its corresponding source and license notices. [Link license](https://github.com/Ableton/link/blob/5ba907ae027a8c2ec8824463e37296dcefc5e9be/LICENSE.md) · [Asio license](https://github.com/chriskohlhoff/asio/blob/8806a6803cde7054c3049d3666d3ec36786568c5/LICENSE_1_0.txt)
