# NDI® input

The optional ApertureCue helper receives one explicitly selected NDI source and publishes its video to the existing private external-video inbox. The project stores the feed name using schema 17. The base application and its archive contain ApertureCue code and require only Apple system libraries.

NDI® is a registered trademark of Vizrt NDI AB. Obtain the official Standard SDK under its terms and keep the headers and library in a separate local location. The documented dynamic loading path supports a separately built helper. [NDI](https://ndi.video/) · [SDK download](https://ndi.video/for-developers/ndi-sdk/download/) · [Licensing](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing) · [Software distribution](https://docs.ndi.video/all/developing-with-ndi/sdk/software-distribution)

## Build and receive

```sh
optional/ndi/build.sh '/path/to/NDI SDK/include' '/tmp/aperturecue-ndi-build'
/tmp/aperturecue-ndi-build/aperturecue-ndi '/absolute/path/to/libndi.dylib' list
```

In ApertureCue, open **Devices → External video…**, start the local inbox and copy its path. Run the helper with the exact full name reported by `list`.

```sh
/tmp/aperturecue-ndi-build/aperturecue-ndi '/absolute/path/to/libndi.dylib' receive '/path/from/ApertureCue' ndi-feed 'Host (Source)'
```

In the External Video panel, select `ndi-feed` and add it to Media. Assign the feed to the target surface. The inbox uses a bounded 1280×720 SDR BGRA8 frame path. BGRX input uses opaque alpha. Start and stop are explicit. The named source can resume after signal loss, and the editor renders black after the last valid frame expires. Audio, HDR and larger frames are outside this input profile. [ApertureCue frame format](external-video-spec.md)

## Verification with an independent sender

Build the current checkout with `./scripts/build.sh` and run the native test on a licensed SDK setup with a designated test network. Use `--loopback` on a host restricted to loopback interfaces. Use `--test-network` for a designated network where the SDK can perform ordinary source discovery. The NDI configuration applies per process. The SDK may still use mDNS for discovery. [NDI configuration](https://docs.ndi.video/all/developing-with-ndi/sdk/configuration-files)

```sh
dist/ApertureCue.app/Contents/MacOS/ApertureCue --ndi-loopback-test \
  /tmp/aperturecue-ndi-build/aperturecue-ndi '/absolute/path/to/libndi.dylib' --test-network
```

The test starts a separate sender process with an original 96×64 image, waits for its exact SDK source identity, then starts the receiver. It compares both halves at the production Metal output, measures a timed color change during playback, checks black on loss, checks recovery when the sender restarts and checks that reopening the project starts disarmed. The steady-state result measures the whole path from the test trigger through a sender tick, the receiver, the inbox and rendered pixels. Separate acquisition and recovery measurements include startup and discovery. The report path is `artifacts/local/ndi-loopback/report.json`.

`--external-video-layout-test` uses the same image layout through an original local frame writer. Its report covers the inbox, channel order, vertical orientation, Metal output and loss recovery. SDK interoperability requires the separate sender test above.

The signed native build passed the local layout test, including the in-stream color change. The optional helper compiled against separately published MIT headers and passed its frame-contract checks. [Native layout](verification/stage-7/ndi/layout.json) · [Helper build](verification/stage-7/ndi/helper-build.json) · [Open SDK test](verification/stage-7/ndi/runtime-gate.json)
