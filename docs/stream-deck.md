# Stream Deck OSC keys

The optional ApertureCue OSC plugin adds a keypad action to Elgato Stream Deck 7.1 or newer on macOS 13+. The action sends one OSC message to `127.0.0.1` when pressed. Each key stores its own address, UDP port and optional signed 32-bit integer. [Elgato plugin manifest](https://docs.elgato.com/streamdeck/sdk/references/manifest/) · [Plugin event protocol](https://docs.elgato.com/streamdeck/sdk/references/websocket/plugin/)

## Build and configure

Run these commands from the ApertureCue source checkout. Use a new output folder and the official Elgato CLI.

```sh
python3 optional/stream-deck/build.py build/stream-deck
streamdeck pack build/stream-deck/org.aperturecue.osc.sdPlugin --output build/stream-deck
```

Open the resulting `org.aperturecue.osc.streamDeckPlugin` in Stream Deck. Add **Send OSC to ApertureCue** from **ApertureCue OSC** and save the key settings. In ApertureCue open **Show → Control mappings…** and start OSC on `127.0.0.1` with the same port. The default port is 9000.

- For Play or Pause, enter `/aperturecue/play` or `/aperturecue/pause` and leave the integer blank.
- For Blackout, use `/aperturecue/blackout` with integer `1` or `0`.
- For a project scene, add a dedicated OSC mapping such as `/deck/scene-a` in ApertureCue, choose the scene by name, and use the same address on the key with a blank argument. The project stores the target scene UUID.

The Stream Deck plugin has a separate package. A key's display labels its configured action. Confirmation of the resulting scene or transport state comes from ApertureCue.

## Verification

The Node tests use a separate plugin process, an original loopback WebSocket host and a local UDP receiver. The macOS test uses that host to trigger the production editor's OSC mapping and verify its playback state. A physical Stream Deck and Elgato's desktop host have separate acceptance checks.

```sh
node --test optional/stream-deck/test.mjs
dist/ApertureCue.app/Contents/MacOS/ApertureCue --stream-deck-test "$(command -v node)" "$PWD/optional/stream-deck/fixture.mjs"
```
