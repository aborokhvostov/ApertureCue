#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import MappingCore
import Metal
import QuartzCore

/// A dedicated, pixel-addressed window. It never routes a pattern through the
/// show compositor or advances on command-buffer completion alone.
@MainActor
final class StructuredLightPresenter {
    private struct PendingFrame {
        let token: UUID
        let result: CheckedContinuation<Double, Error>
        let timeout: Task<Void, Never>
        var droppedDrawables = 0
    }

    /// The worker can acquire a drawable; layer configuration is main-actor only.
    private struct DrawableSource: @unchecked Sendable {
        let layer: CAMetalLayer
        func next() -> CAMetalDrawable? { autoreleasepool { layer.nextDrawable() } }
    }

    private let displayID: UUID
    private let width: Int
    private let height: Int
    private let plan: StructuredLightPlan
    private let cellPixels: Int
    private let window: ProjectionWindow
    private let layer: CAMetalLayer
    private let device: MTLDevice
    private let commands: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let cancel: () -> Void
    private let acquisition = DispatchQueue(label: "org.aperturecue.scanner.drawable", qos: .userInitiated)
    private var applicationObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pending: PendingFrame?
    private var lastPresentation = 0.0
    private var stopped = false

    static func raster(for display: ProjectionDisplay) throws -> (width: Int, height: Int) {
        guard display.allowsFullscreen,
              let number = display.screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let mode = CGDisplayCopyDisplayMode(number.uint32Value) else {
            throw SystemFailure(message: "Select an active, non-mirrored scanner display.")
        }
        let backing = display.screen.convertRectToBacking(NSRect(origin: .zero, size: display.screen.frame.size)).size
        let raster = CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        guard raster == backing else {
            throw SystemFailure(message: "The display mode and window backing size differ. Select an unscaled projector mode.")
        }
        _ = try StructuredLightPlan(width: mode.pixelWidth, height: mode.pixelHeight)
        return (mode.pixelWidth, mode.pixelHeight)
    }

    init(display: ProjectionDisplay, grid: StructuredLightGrid, cancel: @escaping () -> Void) throws {
        guard let display = ProjectionDisplay.target(display.id, in: ProjectionDisplay.connected) else {
            throw SystemFailure(message: "The selected scanner display is no longer available.")
        }
        let (rasterWidth, rasterHeight) = try Self.raster(for: display)
        guard rasterWidth == grid.raster.width, rasterHeight == grid.raster.height else {
            throw SystemFailure(message: "The selected display resolution changed. Reopen the scanner setup.")
        }
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else {
            throw SystemFailure(message: "Metal could not initialize the scanner display.")
        }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Structured-light pattern"
        descriptor.vertexFunction = library.makeFunction(name: "scanVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "scanFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        self.device = device
        self.commands = commands
        self.width = rasterWidth
        self.height = rasterHeight
        self.plan = try grid.makePlan()
        self.cellPixels = grid.cellPixels
        self.displayID = display.id
        self.cancel = cancel

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = true
        layer.presentsWithTransaction = false
        layer.contentsScale = display.screen.backingScaleFactor
        layer.drawableSize = CGSize(width: rasterWidth, height: rasterHeight)
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.isOpaque = true
        self.layer = layer

        let window = ProjectionWindow(contentRect: display.screen.frame, styleMask: .borderless,
                                      backing: .buffered, defer: false, screen: display.screen)
        window.title = "ApertureCue · Structured light"
        window.backgroundColor = .black
        window.hasShadow = false
        window.isOpaque = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = true
        window.animationBehavior = .none
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: display.screen.frame.size))
        layer.frame = view.bounds
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(display.screen.frame, display: true)
        self.window = window

        window.onClose = { [weak self] in self?.interrupted(closeWindow: false) }
        window.makeKeyAndOrderFront(nil)
        observeInterruptions()
    }

    func present(_ gray: Data, timeout: Double) async throws -> Double {
        guard !stopped else { throw CancellationError() }
        guard pending == nil else { throw SystemFailure(message: "A scanner pattern is already pending.") }
        guard gray.count == plan.width * plan.height, timeout.isFinite, timeout > 0, timeout <= 60 else {
            throw SystemFailure(message: "Invalid pattern byte count or presentation deadline.")
        }
        try validateWindow()
        let token = UUID()
        let delay = UInt64(timeout * 1_000_000_000)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (result: CheckedContinuation<Double, Error>) in
                guard !Task.isCancelled else {
                    result.resume(throwing: CancellationError())
                    stop()
                    return
                }
                let timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: delay) }
                    catch { return }
                    self?.fail(token, SystemFailure(message: "Timed out waiting for the scanner display to present."))
                }
                pending = PendingFrame(token: token, result: result, timeout: timer)
                requestDrawable(gray: gray, token: token)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                if self?.pending?.token == token { self?.stop() }
            }
        }
    }

    func stop() {
        shutDown(CancellationError(), closeWindow: true)
    }

    private func validateWindow() throws {
        guard window.isVisible, window.isKeyWindow, NSApp.isActive else {
            throw SystemFailure(message: "The scanner window must be visible and have focus.")
        }
        guard let display = ProjectionDisplay.target(displayID, in: ProjectionDisplay.connected) else {
            throw SystemFailure(message: "The selected scanner display is no longer available.")
        }
        guard
              let screen = window.screen,
              screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber ==
                display.screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            throw SystemFailure(message: "The scanner window moved to another display.")
        }
        guard window.frame == display.screen.frame, let view = window.contentView, view.layer === layer else {
            throw SystemFailure(message: "The scanner window no longer covers the selected display.")
        }
        let raster = try Self.raster(for: display)
        let backing = view.convertToBacking(view.bounds).size
        let size = CGSize(width: width, height: height)
        guard raster.width == width, raster.height == height, backing == size,
              layer.frame == view.bounds, layer.drawableSize == size else {
            throw SystemFailure(message: "The scanner display or Metal drawable size changed.")
        }
    }

    private func requestDrawable(gray: Data, token: UUID) {
        let drawables = DrawableSource(layer: layer)
        // nextDrawable can wait for the layer pool. View state stays on the main actor.
        acquisition.async { [weak self] in
            let drawable = drawables.next()
            DispatchQueue.main.async { [weak self] in self?.submit(drawable, gray: gray, token: token) }
        }
    }

    private func submit(_ drawable: CAMetalDrawable?, gray: Data, token: UUID) {
        guard pending?.token == token else { return }
        do {
            try validateWindow()
            guard let drawable,
                  drawable.texture.width == width, drawable.texture.height == height,
                  drawable.texture.pixelFormat == .bgra8Unorm else {
                throw SystemFailure(message: "Metal did not provide a drawable matching the scanner raster.")
            }
            let pixels = gray.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> MTLBuffer? in
                guard let address = bytes.baseAddress else { return nil }
                return device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
            }
            guard let pixels, let command = commands.makeCommandBuffer() else {
                throw SystemFailure(message: "Metal could not allocate a scanner pattern command.")
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                throw SystemFailure(message: "Metal could not encode the scanner pattern.")
            }
            var shaderGrid = SIMD2(UInt32(plan.width), UInt32(cellPixels))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBuffer(pixels, offset: 0, index: 0)
            encoder.setFragmentBytes(&shaderGrid, length: MemoryLayout<SIMD2<UInt32>>.size, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            drawable.addPresentedHandler { [weak self] presented in
                let time = presented.presentedTime
                DispatchQueue.main.async { [weak self] in self?.didPresent(time, gray: gray, token: token) }
            }
            command.addCompletedHandler { [weak self] completed in
                guard completed.status == .error else { return }
                let message = completed.error?.localizedDescription ?? "Metal scanner command failed."
                DispatchQueue.main.async { [weak self] in self?.fail(token, SystemFailure(message: message)) }
            }
            command.present(drawable)
            command.commit()
        } catch { fail(token, error) }
    }

    private func didPresent(_ time: Double, gray: Data, token: UUID) {
        guard var frame = pending, frame.token == token else { return }
        do { try validateWindow() }
        catch { fail(token, error); return }
        if time == 0, frame.droppedDrawables < 7 {
            frame.droppedDrawables += 1
            pending = frame
            requestDrawable(gray: gray, token: token)
            return
        }
        guard time.isFinite, time > lastPresentation else {
            fail(token, SystemFailure(message: "The scanner drawable was dropped or returned no valid presentation time."))
            return
        }
        lastPresentation = time
        pending = nil
        frame.timeout.cancel()
        frame.result.resume(returning: time)
    }

    private func fail(_ token: UUID, _ error: Error) {
        guard pending?.token == token else { return }
        shutDown(error, closeWindow: true)
    }

    private func observeInterruptions() {
        let notifications: [(Notification.Name, AnyObject?)] = [
            (NSApplication.didChangeScreenParametersNotification, nil),
            (NSApplication.didResignActiveNotification, nil),
            (NSWindow.didResignKeyNotification, window),
            (NSWindow.didChangeScreenNotification, window),
            (NSWindow.didChangeBackingPropertiesNotification, window)
        ]
        let center = NotificationCenter.default
        for (name, object) in notifications {
            applicationObservers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupted() }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupted() }
            })
        }
    }

    private func interrupted(closeWindow: Bool = true) {
        guard !stopped else { return }
        shutDown(CancellationError(), closeWindow: closeWindow)
        cancel()
    }

    private func shutDown(_ error: Error, closeWindow: Bool) {
        guard !stopped else { return }
        stopped = true
        if let frame = pending {
            pending = nil
            frame.timeout.cancel()
            frame.result.resume(throwing: error)
        }
        applicationObservers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        applicationObservers.removeAll()
        workspaceObservers.removeAll()
        window.onClose = nil
        if closeWindow {
            window.orderOut(nil)
            window.close()
        }
    }

    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Raster { float4 position [[position]]; };
        vertex Raster scanVertex(uint index [[vertex_id]]) {
            const float2 corners[] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
            return { float4(corners[index], 0, 1) };
        }
        fragment float4 scanFragment(Raster in [[stage_in]], const device uchar *pixels [[buffer(0)]],
                                     constant uint2 &grid [[buffer(1)]]) {
            const uint2 cell = uint2(in.position.xy) / grid.y;
            const float gray = float(pixels[cell.y * grid.x + cell.x]) / 255.0;
            return float4(gray, gray, gray, 1);
        }
        """
}
#endif
