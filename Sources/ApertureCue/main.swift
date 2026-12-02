import Foundation
#if os(macOS)
import AppKit
import MappingCore

MainActor.assumeIsolated {
if CommandLine.arguments.dropFirst().first == "--play-show" {
    guard CommandLine.arguments.count == 3 else { fputs("Usage: --play-show FOLDER.acshow\n", stderr); exit(2) }
    let application = NSApplication.shared
    let app = PortableShowApp(url: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
    application.setActivationPolicy(.regular)
    application.delegate = app
    withExtendedLifetime(app) { application.run() }
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--publish-demo-feed" {
    exit(ExternalVideoSelfTest.publishDemo(arguments: CommandLine.arguments))
}
if CommandLine.arguments.dropFirst().first == "--syphon-loopback-test" {
    guard CommandLine.arguments.count == 3 else { fputs("Provide a built optional Syphon helper path\n", stderr); exit(2) }
    exit(ExternalVideoSelfTest.run(syphonHelper: URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL))
}
if CommandLine.arguments.dropFirst().first == "--syphon-output-test" { exit(SyphonOutputSelfTest.run(arguments: CommandLine.arguments)) }
if CommandLine.arguments.contains("--depth-image-test") { exit(DepthImageSelfTest.run()) }
if CommandLine.arguments.dropFirst().first == "--camera-calibration-test" { exit(CameraCalibrationSelfTest.run()) }
if CommandLine.arguments.dropFirst().first == "--live-obj-test" { exit(LiveOBJSelfTest.run()) }
if CommandLine.arguments.dropFirst().first == "--offline-video-test" {
    let sample = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) }
    Task { @MainActor in exit(await OfflineVideoSelfTest.run(sampleURL: sample)) }
    RunLoop.main.run()
    exit(1)
}
if CommandLine.arguments.dropFirst().first == "--portable-show-test" {
    let sample = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0, isDirectory: true) }
    Task { @MainActor in exit(await PortableShowSelfTest.run(sample: sample)) }
    RunLoop.main.run()
    exit(1)
}
if CommandLine.arguments.dropFirst().first == "--material-provider-test" {
    guard CommandLine.arguments.count == 3 else { fputs("Usage: --material-provider-test URL\n", stderr); exit(2) }
    let endpoint = CommandLine.arguments[2]
    Task { @MainActor in exit(await PortableShowSelfTest.provider(endpoint: endpoint)) }
    RunLoop.main.run()
    exit(1)
}
if CommandLine.arguments.dropFirst().first == "--structured-light-test" { exit(StructuredLightSelfTest.run()) }
if CommandLine.arguments.dropFirst().first == "--structured-light-live-test" {
    Task { @MainActor in exit(await StructuredLightLiveTest.run()) }
    RunLoop.main.run()
    exit(1)
}
if let mode = CommandLine.arguments.dropFirst().first,
   ["--structured-light-presenter-test", "--structured-light-hardware-test"].contains(mode) {
    let host: StructuredLightPresentationTestHost
    if mode == "--structured-light-hardware-test" {
        let args = CommandLine.arguments
        guard args.count == 7, let camera = Int(args[3]), let cell = Int(args[4]), let settling = Int(args[5]) else {
            fputs("Usage: --structured-light-hardware-test DISPLAY CAMERA_NUMBER CELL_PIXELS SETTLING_MS OUTPUT_FOLDER\n", stderr)
            exit(2)
        }
        host = StructuredLightPresentationTestHost(title: "ApertureCue · Optical scanner test") {
            await StructuredLightLiveTest.runHardware(displayName: args[2], cameraNumber: camera, cellPixels: cell,
                settlingMilliseconds: settling, parent: URL(fileURLWithPath: args[6], isDirectory: true))
        }
    } else {
        let reportRoot = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        host = StructuredLightPresentationTestHost(title: "ApertureCue · Scanner display test") {
            await StructuredLightLiveTest.runPresenter(reportRoot: reportRoot)
        }
    }
    let application = NSApplication.shared
    application.setActivationPolicy(.regular)
    application.delegate = host
    withExtendedLifetime(host) { application.run() }
    exit(1)
}
if CommandLine.arguments.dropFirst().first == "--generate-structured-light-captures" {
    guard CommandLine.arguments.count == 3 else { fputs("Provide an existing destination folder.\n", stderr); exit(2) }
    do {
        let parent = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        print(try StructuredLightSelfTest.generateFixture(in: parent).path)
        exit(0)
    } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
}
if CommandLine.arguments.contains("--external-video-test") { exit(ExternalVideoSelfTest.run()) }
if CommandLine.arguments.dropFirst().first == "--external-video-layout-test" { exit(ExternalVideoSelfTest.runLayout()) }
if CommandLine.arguments.dropFirst().first == "--ndi-loopback-test" { exit(ExternalVideoSelfTest.runNDI(arguments: CommandLine.arguments)) }
if CommandLine.arguments.contains("--pjlink-test") { exit(PJLinkSelfTest.run()) }
if CommandLine.arguments.contains("--firmata-test") { exit(FirmataSelfTest.run()) }
if CommandLine.arguments.contains("--midi-time-code-fixture") { exit(MIDITimeCodeSelfTest.runFixture(arguments: CommandLine.arguments)) }
if CommandLine.arguments.contains("--midi-time-code-test") { exit(MIDITimeCodeSelfTest.run()) }
if CommandLine.arguments.contains("--gamepad-test") { exit(GamepadSelfTest.run()) }
if CommandLine.arguments.contains("--ableton-link-test") { exit(AbletonLinkSelfTest.run(arguments: CommandLine.arguments)) }
if CommandLine.arguments.dropFirst().first == "--stream-deck-test" {
    guard CommandLine.arguments.count == 4 else { fputs("Usage: --stream-deck-test NODE FIXTURE\n", stderr); exit(2) }
    exit(ControlMappingSelfTest.run(streamDeck: (
        URL(fileURLWithPath: CommandLine.arguments[2]), URL(fileURLWithPath: CommandLine.arguments[3]))))
}
if CommandLine.arguments.contains("--control-mapping-test") {exit(ControlMappingSelfTest.run())}
if CommandLine.arguments.contains("--midi-control-test") {exit(MIDIControlAdapterSelfTest.run())}
if CommandLine.arguments.contains("--osc-query-client-test") {exit(OSCQuerySelfTest.runClient(arguments:CommandLine.arguments))}
if CommandLine.arguments.contains("--osc-query-test") {exit(OSCQuerySelfTest.run())}
if CommandLine.arguments.contains("--lighting-transport-test") {exit(LightingTransportSelfTest.run())}
if CommandLine.arguments.contains("--light-engine-test") {exit(LightEngineSelfTest.run())}
if CommandLine.arguments.contains("--dmx-sequence-test") {exit(DMXSequenceSelfTest.run())}
if CommandLine.arguments.contains("--led-scan-test") {exit(LEDScanSelfTest.run())}
if CommandLine.arguments.contains("--lighting-adapter-test") {exit(LightingAdapterSelfTest.run())}
if CommandLine.arguments.contains("--conductor-test") {exit(ConductorSelfTest.run())}
if CommandLine.arguments.contains("--show-schedule-test") {exit(ShowScheduleEditorSelfTest.run())}
if CommandLine.arguments.contains("--show-clock-fixture") {exit(ShowControlSelfTest.clockFixture(arguments:CommandLine.arguments))}
if CommandLine.arguments.contains("--show-control-test") {exit(ShowControlSelfTest.run())}
if CommandLine.arguments.contains("--source-editor-test") {exit(MediaSourceEditorSelfTest.runStandalone())}
if CommandLine.arguments.contains("--durability-writer") {exit(MediaDurabilitySelfTest.writer(arguments:CommandLine.arguments))}
if CommandLine.arguments.contains("--durability-test") {exit(MediaDurabilitySelfTest.run())}
if CommandLine.arguments.contains("--media-playback-test") {exit(MediaPlaybackSelfTest.run())}
if CommandLine.arguments.contains("--media-soak-test") {exit(MediaPlaybackSelfTest.run(soakSeconds:120))}
if CommandLine.arguments.contains("--audio-test") {exit(MediaAudioSelfTest.run())}
if CommandLine.arguments.contains("--live-editor-test") {exit(LiveEditorSelfTest.run())}
if CommandLine.arguments.contains("--live-composition-test") {exit(LiveCompositionSelfTest.run())}
if CommandLine.arguments.contains("--composition-test") {exit(CompositionSelfTest.run())}
if CommandLine.arguments.contains("--self-test") {
    exit(SelfTest.run())
}
if CommandLine.arguments.contains("--protocol-loopback") {
    exit(ProtocolLoopback.run())
}
if CommandLine.arguments.contains("--benchmark") {
    exit(SelfTest.runLiveBenchmark())
}
if CommandLine.arguments.contains("--lighting-test") {
    exit(LightingSelfTest.run())
}
if CommandLine.arguments.contains("--montage-test") {
    exit(MontageSelfTest.run())
}
if CommandLine.arguments.contains("--editor-test") {
    exit(EditorSelfTest.run())
}
if let command = CommandLine.arguments.dropFirst().first,
   ["--generate-show-demo", "--generate-control-demo", "--generate-light-demo", "--generate-external-demo"].contains(command) {
    guard CommandLine.arguments.count == 3 else { fputs("Provide a new project path\n", stderr); exit(1) }
    let destination = URL(fileURLWithPath: CommandLine.arguments[2])
    let model: Project
    switch command {
    case "--generate-show-demo": model = ConductorSelfTest.fixture()
    case "--generate-control-demo": model = ControlMappingSelfTest.fixture()
    case "--generate-light-demo": model = LightEngineSelfTest.fixture()
    default: model = ExternalVideoSelfTest.fixture()
    }
    do {
        try ProjectStore.validate(model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(model).write(to: destination, options: [.withoutOverwriting])
        print("Created original " + model.name + " demo")
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--generate-media-demo") {
    do {
        let path=CommandLine.arguments.dropFirst(2).first ?? "examples/Media"
        try MediaDemo.generate(at:URL(fileURLWithPath:path,isDirectory:true));print("Created original media demo in \(path)")
    } catch {fputs("\(error)\n",stderr);exit(1)}
} else if CommandLine.arguments.contains("--generate-composition-demo") {
    do {
        let path=CommandLine.arguments.dropFirst(2).first ?? "examples/Demo"
        try DemoGenerator.generateComposition(at:URL(fileURLWithPath:path,isDirectory:true))
        print("Created original composition demo in \(path)")
    } catch {fputs("\(error)\n",stderr);exit(1)}
} else if CommandLine.arguments.contains("--generate-demo") {
    do {
        let target = CommandLine.arguments.dropFirst(2).first ?? "examples/Demo"
        try DemoGenerator.generate(at: URL(fileURLWithPath: target, isDirectory: true))
        print("Created demo in \(target)")
    } catch { fputs("\(error)\n", stderr); exit(1) }
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
}
#else
print("ApertureCue's desktop renderer requires macOS 13+. MappingCore is portable.")
#endif
