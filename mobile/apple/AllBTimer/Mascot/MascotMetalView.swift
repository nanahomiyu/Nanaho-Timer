import MetalKit
import os
import QuartzCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/**
 * One posed skeleton on screen through Metal (iOS and macOS): an MTKView that
 * draws only when asked. `isPaused` with `enableSetNeedsDisplay`, so there is no
 * frame loop of its own: `show` poses the mesh and asks for one display pass,
 * and a pass the system starts (a resize, a new drawable) redraws the last
 * picture, never a blank one. The target is transparent (no opaque layer, a
 * clear of 0 alpha) and the world rectangle fills the view, y up.
 *
 * Release and rebuild: `release` drops every device object (the renderer's
 * pipeline, sampler, texture and buffers, the drawables) and the device itself;
 * `restore` builds them again on a device. Setting `device` by any path
 * rebuilds the renderer for it, which is how a new device is picked up.
 *
 * Device loss, what is and is not handled:
 * - macOS: the view watches device removal (`MTLCopyAllDevicesWithObserver`).
 *   When its device is removed or asked to be (an eGPU unplugged), it moves to
 *   another device and rebuilds there.
 * - iOS: there is one GPU and no removal notification; the renderer is rebuilt
 *   whenever the view is given a new device.
 * - Not handled: a GPU reset or a failed command buffer is not detected; that
 *   picture is lost and the next `show` draws again.
 * - iOS background: iOS refuses GPU work there, and a PiP card keeps the process
 *   alive while a rotation or a snapshot still lays the view out. A pass then
 *   commits nothing; the return to the foreground redraws.
 *
 * Never blocks the main thread: a pass takes a ring slot first, without waiting,
 * and only then the drawable (three drawables, three slots). With three pictures
 * still on the GPU the pass draws nothing and the renderer asks again once one
 * completes, instead of the main thread waiting for the GPU mid-scroll.
 */
final class MascotMetalView: MTKView, MTKViewDelegate {
    private static let log = Logger(subsystem: "NanahoMascot", category: "render")

    /// The world rectangle the view shows (skeleton units, y up).
    var world: MascotWorldRect {
        didSet { if world != oldValue { requestDraw() } }
    }

    private let mesh: MascotMesh
    private let image: CGImage
    /// Her shared device objects, made before the view (nil: made here, for a new device).
    private var gpu: MascotGPU?
    private(set) var renderer: MascotRenderer?
    /// Whether `show` has posed a picture since the last `clear`.
    private(set) var hasPicture = false
    /// Pictures committed to a drawable since the view was made (for the stats).
    private(set) var presented = 0
    #if DEBUG
    private(set) var requestedPictures = 0
    #endif
    /// Called once, when the first picture of a pose is committed (her arrival fade, the first-draw measure).
    var onFirstPicture: (() -> Void)?
    #if os(macOS)
    private var deviceObserver: NSObject?
    #else
    /// The app is in the background, where iOS refuses GPU work (a PiP card keeps the
    /// process alive there and a rotation or snapshot still lays the view out).
    static var inBackground: () -> Bool = { UIApplication.shared.applicationState == .background }
    /// A pass was skipped in the background: the return redraws.
    private var skipped = false
    private var foreground: NSObjectProtocol?
    #endif

    /// `image`: her decoded figure texture; `data`: the figure the posed skeletons come from (it sizes the mesh).
    convenience init(data: SpineSkeletonData, image: CGImage, world: MascotWorldRect, gpu: MascotGPU?) {
        self.init(data: data, image: image, world: world, device: gpu?.device ?? MTLCreateSystemDefaultDevice(), gpu: gpu)
    }

    init(data: SpineSkeletonData, image: CGImage, world: MascotWorldRect,
         device: MTLDevice? = MTLCreateSystemDefaultDevice(), gpu: MascotGPU? = nil) {
        self.gpu = gpu
        mesh = MascotMesh(data)
        self.image = image
        self.world = world
        super.init(frame: .zero, device: nil)
        delegate = self
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = MascotRenderer.pixelFormat
        depthStencilPixelFormat = .invalid
        sampleCount = 1
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        (layer as? CAMetalLayer)?.maximumDrawableCount = MascotRenderer.ringSize
        #if canImport(UIKit)
        isOpaque = false
        layer.isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        #else
        layer?.isOpaque = false
        // Her texture is sRGB: tag the layer, or a wide-gamut display shows it oversaturated.
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        #endif
        restore(device: device)
        #if canImport(UIKit)
        foreground = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.skipped else { return }
                self.skipped = false
                self.requestDraw()
            }
        }
        #endif
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        #if os(macOS)
        if let o = deviceObserver { MTLRemoveDeviceObserver(o) }
        #else
        if let o = foreground { NotificationCenter.default.removeObserver(o) }
        #endif
    }

    override var device: MTLDevice? {
        didSet {
            if device !== oldValue { rebuild() }
        }
    }

    /// Draws this pose (the skeleton's world transforms as they are now).
    func show(_ sk: SpineSkeleton) {
        #if DEBUG
        requestedPictures += 1
        #endif
        mesh.build(sk)
        hasPicture = true
        requestDraw()
    }

    /// Drops the picture: the next pass draws nothing (transparent).
    func clear() {
        hasPicture = false
        requestDraw()
    }

    /// Tests whether `point` in canvas points (top-left origin, y down) lands on
    /// an opaque pixel of the currently posed figure, including canvas overhang.
    func hitTestPose(pointInCanvas point: CGPoint, canvasSize: CGSize) -> Bool {
        guard hasPicture, canvasSize.width > 0, canvasSize.height > 0, world.w > 0, world.h > 0 else { return false }
        let fx = Double(point.x / canvasSize.width)
        let fy = Double(point.y / canvasSize.height)
        guard fx >= 0, fx <= 1, fy >= 0, fy <= 1 else { return false }
        let wx = Float(world.x + fx * world.w)
        let wy = Float(world.y + (1 - fy) * world.h)
        return mesh.hitTest(worldX: wx, worldY: wy, alphaMap: gpu?.alphaMap)
    }

    /// Releases every device object and the device; nothing draws until `restore`.
    func release() {
        #if os(macOS)
        if let o = deviceObserver { MTLRemoveDeviceObserver(o) }
        deviceObserver = nil
        #endif
        device = nil
        renderer = nil
        gpu = nil
        releaseDrawables()
    }

    /// Builds the device objects again on `device` (by default the system's), and redraws the last picture.
    func restore(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        #if os(macOS)
        watchDevices()
        #endif
        if let device, device === self.device, renderer == nil {
            rebuild()
        } else {
            self.device = device
        }
    }

    private func rebuild() {
        renderer = nil
        guard let device else { return }
        do {
            let own = try gpu.flatMap { $0.device === device ? $0 : nil } ?? MascotGPU(device: device, image: image)
            gpu = own
            let r = try MascotRenderer(gpu: own, vertexCapacity: mesh.vertexCapacity, indexCapacity: mesh.indexCapacity)
            // A pass dropped for want of a slot draws again once one frees.
            r.onSlotFreed = { [weak self] in self?.requestDraw() }
            renderer = r
        } catch {
            Self.log.error("renderer setup failed: \(String(describing: error), privacy: .public)")
        }
        requestDraw()
    }

    #if os(macOS)
    /// Clicks pass through to whatever is below her (taps are the stage's to route).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    private func requestDraw() {
        #if canImport(UIKit)
        setNeedsDisplay()
        #else
        needsDisplay = true
        #endif
    }

    #if os(macOS)
    private func watchDevices() {
        guard deviceObserver == nil else { return }
        let (_, observer) = MTLCopyAllDevicesWithObserver { [weak self] removed, name in
            guard name == .wasRemoved || name == .removalRequested else { return }
            DispatchQueue.main.async {
                guard let self, let current = self.device, current === removed else { return }
                MascotShared.current.drop()
                let others = MTLCopyAllDevices().filter { $0 !== removed }
                self.device = others.first { !$0.isRemovable } ?? others.first
            }
        }
        deviceObserver = observer
    }
    #endif

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestDraw()
    }

    func draw(in view: MTKView) {
        #if canImport(UIKit)
        if Self.inBackground() {
            skipped = true
            return
        }
        #endif
        guard let renderer, let slot = renderer.reserveSlot() else { return }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else {
            renderer.releaseSlot(slot)
            return
        }
        guard let cb = renderer.encode(hasPicture ? mesh : nil, world: world, pass: pass, slot: slot) else { return }
        cb.present(drawable)
        cb.commit()
        presented += 1
        if hasPicture, let first = onFirstPicture {
            onFirstPicture = nil
            first()
        }
    }
}
