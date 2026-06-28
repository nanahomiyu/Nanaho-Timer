import AVFoundation
import AVKit
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import SwiftUI
import UIKit

/// Renders the live timer into a `CVPixelBuffer`-backed sample buffer so
/// iOS's AVPictureInPictureController can display it as a floating card
/// outside the app.
///
/// Simplified: the controller no longer owns a
/// `SessionManifest`. The caller provides a closure that returns the
/// current timer text (from the single-source-of-truth
/// `SharedRemoteClock`), and the controller re-renders on every tick.
///
/// Picture-in-Picture requires:
///   - `UIBackgroundModes` including `audio` in the target's Info.plist.
///   - `AVAudioSession.sharedInstance().setCategory(.playback)` before
///     `startPictureInPicture()`. We do that here.
///   - A real device. The simulator does not run PiP reliably.
@MainActor
final class PiPTimerController: NSObject, ObservableObject {
    @Published private(set) var isActive: Bool = false
    /// Whether the device supports PiP at all (false on some older
    /// iPads / the simulator). The hosting sheet branches its hint text
    /// and disables the start button off this — exposed as a stored
    /// constant so SwiftUI bodies don't have to import AVKit.
    let isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()

    /// Exposed so a SwiftUI `UIViewRepresentable` can host the layer in
    /// the live view hierarchy. PiP cannot start until its backing layer
    /// is attached to a visible window — storing the layer as an orphan
    /// property made
    /// `startPictureInPicture()` a silent no-op.
    let sampleBufferDisplayLayer = AVSampleBufferDisplayLayer()
    private var pictureInPictureController: AVPictureInPictureController?
    private var textProvider: () -> String = { "15:00:00" }
    /// Returns at most 2 entries (matching ``SessionTimeline.maxOffsets``):
    /// index 0 → bottom-leading "SS" readout, index 1 → bottom-trailing.
    /// Empty array means advanced mode is off.
    private var offsetTextProvider: () -> [String] = { [] }
    /// User-set offset-readout size, as a fraction driving the reserved band
    /// thickness (bottom row height / side column width). Set by ``configure``;
    /// see ``drawCard`` for how the band is sized and filled.
    private var offsetScale: CGFloat = PiPTimerController.defaultOffsetScale
    /// Where the advanced-mode offset readouts sit (auto / bottom / sides).
    private var offsetLayout: PiPOffsetLayout = .defaultValue
    private var frameRate: PiPFrameRate = .defaultValue
    // The PiP floating-window size is derived by the system from the render
    // buffer's ASPECT RATIO, with a device-dependent minimum on the SHORT
    // edge and a scale that keeps the rasterised card crisp - so both the
    // ratio (window shape) and the absolute buffer size (text crispness)
    // matter, and the minimum is per-device, NOT per-show-ms. The buffer
    // size is therefore a single
    // user-configurable value, defaulting per device idiom and overridable
    // via the sheet's size control; the show-ms toggle only changes whether
    // ``drawCard`` draws ``:CC`` (it recentres the shorter line in the same
    // buffer).
    //
    // Per-idiom defaults are the smallest crisp sizes measured on-device
    // (iPad Air 11" and iPhone 14 Pro). Other devices fall back to the
    // idiom preset and can be dialled in via the manual override.
    static let defaultPhonePipSize = CGSize(width: 260, height: 135)
    static let defaultPadPipSize = CGSize(width: 235, height: 145)

    // Independent WIDTH + HEIGHT control - the user adjusts both directly via
    // two sliders. The range is intentionally wide so there is lots of room
    // to tune the card's shape; the font auto-fits the width (0.12 floor in
    // ``scaledMonoFontToFit``) so even the narrowest buffer never clips.
    // Note on PiP behaviour: the system fits the buffer's ASPECT RATIO into
    // its own floating-window size, so changing W or H reshapes the card (the
    // absolute pixel size mostly drives crispness + text-fit). Direct W/H is
    // surfaced because it is the most intuitive control.
    static let minPipWidth: CGFloat = 10
    static let maxPipWidth: CGFloat = 1000
    static let minPipHeight: CGFloat = 10
    static let maxPipHeight: CGFloat = 1000
    static let pipSizeStep: CGFloat = 5

    // Advanced-mode offset readouts size as a FRACTION of the empty band the
    // centred timer leaves (see ``drawCard``). The slider lets the user dial
    // the readouts from small up to "fill the band" (``maxOffsetScale``), so
    // on a short wide card they can grow as large as the timer without
    // overlapping it. Bounded by the band, so it is implicitly bounded by the
    // live card size - there is no separate clamp to the pip height.
    static let minOffsetScale: CGFloat = 0.1
    static let maxOffsetScale: CGFloat = 1.0
    // 0.25 reproduces the small bottom-corner readouts of the original build
    // (which sized the offsets at a fixed ~0.32 of the timer); "Reset to
    // recommended" restores this.
    static let defaultOffsetScale: CGFloat = 0.25
    static let offsetScaleStep: CGFloat = 0.05

    /// Clamp + snap the offset-size fraction so a hand-edited UserDefaults
    /// value can never push the readouts past the band or to zero.
    static func sanitizeOffsetScale(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultOffsetScale }
        let clamped = min(max(value, minOffsetScale), maxOffsetScale)
        return (clamped / offsetScaleStep).rounded() * offsetScaleStep
    }

    /// Recommended render-buffer size for the current device idiom. The
    /// hosting sheet seeds its "Reset to recommended" action from this and
    /// the model falls back to it whenever the user has not set an override.
    static func defaultPipSize() -> CGSize {
        UIDevice.current.userInterfaceIdiom == .pad ? defaultPadPipSize : defaultPhonePipSize
    }

    /// Clamp + snap a candidate buffer size to the supported range so a
    /// hand-edited UserDefaults value or an extreme slider drag can never
    /// produce a degenerate (or system-rejected) buffer.
    static func sanitizePipSize(_ size: CGSize) -> CGSize {
        func snap(_ value: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            let clamped = min(max(value, lo), hi)
            return (clamped / pipSizeStep).rounded() * pipSizeStep
        }
        return CGSize(
            width: snap(size.width, minPipWidth, maxPipWidth),
            height: snap(size.height, minPipHeight, maxPipHeight),
        )
    }

    // Placeholder until ``configure`` sets the resolved size; matches the
    // phone preset so a pre-configure ``renderFrame`` builds a sane buffer.
    private var renderSize = PiPTimerController.defaultPhonePipSize
    private var minRenderIntervalNs: UInt64 { frameRate.intervalNs }
    private var renderTimerLeewayNs: UInt64 {
        max(500_000, min(minRenderIntervalNs / 5, 5_000_000))
    }
    /// Self-driven PiP render loop. Required because SwiftUI
    /// `.onChange(of:)` stops firing when the app is backgrounded or the
    /// view hierarchy is not actively rendering (e.g. after PiP floats
    /// the card out of the hosting sheet). Without this, the floating
    /// PiP card freezes the moment the user switches apps.
    private var renderTimer: DispatchSourceTimer?

    /// Rendering pipeline keyed on a ``CVPixelBufferPool`` rather than
    /// a single shared buffer. A single ``CVPixelBuffer`` held locked
    /// for the controller's lifetime would race with the PiP system
    /// process, which samples the IOSurface asynchronously — on the
    /// rebuild path ``drawCard`` runs ``context.fill(bounds)`` *before*
    /// ``CTLineDraw`` writes glyphs, so any sample taken during that
    /// window saw a blank background. The race fires most often at
    /// the 30/60/120 fps presets (more rebuilds per second) and
    /// during PiP startup / app foreground transitions when the
    /// system samples more aggressively. A pool of IOSurface-backed
    /// buffers gives the layer a stable previous buffer to read while
    /// we draw the next one in a fresh allocation.
    ///
    /// Building heap objects per frame is also still avoided: pool
    /// allocation is essentially a free-list pop + IOSurface refcount
    /// bump, and the ``CMVideoFormatDescription`` is built once at
    /// pipeline construction and reused for every sample buffer.
    private struct RenderPipeline {
        let pixelBufferPool: CVPixelBufferPool
        let formatDescription: CMVideoFormatDescription
        let pixelWidth: Int
        let pixelHeight: Int
        // Supersampling factor baked into ``pixelWidth``/``pixelHeight``.
        // ``drawCard`` lays the card out in POINTS (``renderSize``); the
        // context is scaled by this so the same layout rasterises into a
        // higher-resolution buffer. See ``makePipeline``.
        let pixelScale: CGFloat
        let backgroundColor: CGColor
        let textColor: CGColor
        let fontSize: CGFloat
        let colorSpace: CGColorSpace
    }
    private var pipeline: RenderPipeline?
    /// Cache the last text we drew + the pool buffer that holds it.
    /// When the next ``renderFrame`` produces the same text (the PiP
    /// timer can fire faster than ``nowUtcMs`` updates at 60/120 fps
    /// presets) we re-enqueue the cached buffer with a fresh PTS
    /// instead of allocating + redrawing. When text changes we get a
    /// new buffer from the pool, draw into it, and update both
    /// caches; the previously-cached buffer stays alive until the
    /// PiP system releases its in-flight sample, then returns to the
    /// pool's free list. The cache key joins main + offsets together
    /// so a change in either re-renders.
    private var lastDrawnText: String = ""
    private var lastDrawnOffsetsKey: String = ""
    private var lastPixelBuffer: CVPixelBuffer?

    /// Called once when the host view appears. Intentionally lightweight
    /// and defensive — any failure here must not propagate because this
    /// runs on the main thread while a modal is presenting.
    func configure(
        cardTextProvider: @escaping () -> String,
        offsetTextProvider: @escaping () -> [String] = { [] },
        offsetScale: CGFloat = PiPTimerController.defaultOffsetScale,
        offsetLayout: PiPOffsetLayout = .defaultValue,
        frameRate: PiPFrameRate,
        renderSize: CGSize,
    ) {
        textProvider = cardTextProvider
        self.offsetTextProvider = offsetTextProvider
        self.offsetScale = Self.sanitizeOffsetScale(offsetScale)
        self.offsetLayout = offsetLayout
        self.frameRate = frameRate
        // A buffer-size change (the sheet's size control) invalidates the
        // existing pipeline - whose ``CVPixelBufferPool`` + format
        // description are sized to the OLD ``renderSize`` - so tear it down
        // and rebuild at the new size on the next ``renderFrame``. Sanitised
        // here too so the controller never builds a degenerate pool.
        //
        // A buffer-size change rebuilds the pipeline at the new size; the
        // next ``renderFrame`` enqueues a sample buffer with the new aspect
        // ratio, and the system resizes the floating PiP window to match IN
    // REAL TIME, including while the card is
    // already floating. So this
        // applies the change unconditionally; the sheet drives it live as
        // the user drags the size sliders.
        let sanitized = Self.sanitizePipSize(renderSize)
        if sanitized != self.renderSize {
            self.renderSize = sanitized
            pipeline = nil
        }
        // Force a redraw on the first ``renderFrame`` after reconfigure
        // even if the formatted text happens to match the previously-
        // drawn frame. This matters when the caller swaps
        // ``cardTextProvider`` mid-session (timezone or battle-time
        // change in ``PiPTimerSheet``), and after a size change that
        // just invalidated ``pipeline`` above.
        lastDrawnText = ""
        lastDrawnOffsetsKey = ""
        lastPixelBuffer = nil
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            renderFrame(text: textProvider(), offsets: offsetTextProvider())
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true, options: [])
        if sampleBufferDisplayLayer.controlTimebase == nil {
            prepareTimebase()
        }
        sampleBufferDisplayLayer.videoGravity = .resizeAspect
        sampleBufferDisplayLayer.flushAndRemoveImage()

        if pictureInPictureController == nil {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: sampleBufferDisplayLayer,
                playbackDelegate: self,
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.requiresLinearPlayback = true
            controller.canStartPictureInPictureAutomaticallyFromInline = false
            // KVC to hide the system progress bar + play/pause + skip
            // buttons on the floating PiP card. controlsStyle=1 hides
            // progress+playback+skip but keeps the close (X) button
            // reachable so the user can dismiss PiP. controlsStyle=2
            // (iOS 16+) hides ALL controls including the close button —
            // NOT used because tapping the PiP card with no close
            // button brings the user back to the app, which is
            // undesirable during gameplay.
            //
            // This is the same KVC trick shipped by CaiWanFeng/PiP,
            // Agora, and khanhduytran0/FrontBoardAppLauncher. Guarded
            // by responds(to:) to avoid NSUndefinedKeyException on iOS
            // versions where the private setter is absent.
            //
            // No other size lever works on the sample-buffer route.
            if controller.responds(to: NSSelectorFromString("setControlsStyle:")) {
                controller.setValue(1, forKey: "controlsStyle")
            }
            pictureInPictureController = controller
        }

        // Render exactly ONE frame so the ``AVSampleBufferDisplayLayer``
        // has visible content for the PiP system to grab when the user
        // taps Start floating. The render timer no longer auto-starts
        // here — it's gated to
        // ``pictureInPictureControllerDidStartPictureInPicture`` and
        // cancelled in ``pictureInPictureControllerDidStopPictureInPicture``
        // so the main thread is not driving 30/60/120 fps Core Text
        // passes while the user is still on the picker, or after they
        // close PiP. The hosting sheet's opaque preview panel (live
        // SwiftUI timer text over a solid black cover) fully hides the
        // layer while inline, so the user never sees this stale
        // pre-rendered frame — it exists purely for the PiP system to
        // grab on start.
        renderFrame(text: textProvider(), offsets: offsetTextProvider())
    }

    deinit {
        renderTimer?.cancel()
        // Pool buffers are reference-counted and lock per frame via
        // ``defer`` in ``drawNextFrame``, so deinit has no long-held
        // lock to release. Releasing ``pipeline`` (and with it the
        // pool reference) lets ARC tear down the pool and any
        // remaining buffers; ``lastPixelBuffer`` follows.
    }

    /// Independent PiP render loop on the main queue. Keeps the PiP
    /// sample buffer layer updated even when SwiftUI stops re-evaluating
    /// the hosting sheet (backgrounding, Home, or switching apps). The
    /// `picture-in-picture` background mode keeps the main queue alive
    /// while PiP is active, so this timer continues to fire.
    private func startRenderTimer() {
        renderTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .nanoseconds(Int(minRenderIntervalNs)),
                       repeating: .nanoseconds(Int(minRenderIntervalNs)),
                       leeway: .nanoseconds(Int(renderTimerLeewayNs)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderFrame(text: self.textProvider(), offsets: self.offsetTextProvider())
            }
        }
        timer.resume()
        renderTimer = timer
    }

    func startPictureInPicture() {
        pictureInPictureController?.startPictureInPicture()
    }

    func stopPictureInPicture() {
        pictureInPictureController?.stopPictureInPicture()
    }

    // MARK: Rendering pipeline

    private func prepareTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase,
        )
        guard status == noErr, let timebase else { return }
        sampleBufferDisplayLayer.controlTimebase = timebase
        CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
        CMTimebaseSetRate(timebase, rate: 1.0)
    }

    private func renderFrame(text: String, offsets: [String]) {
        if pipeline == nil {
            pipeline = makePipeline()
        }
        guard let pipeline else { return }
        // Pick the buffer we'll wrap in this frame's sample. The PiP
        // timer can tick at 60/120 fps while ``nowUtcMs`` only updates
        // at 100 Hz; two consecutive ticks inside the same centisecond
        // render identical strings, so we re-enqueue the cached buffer
        // (with a fresh PTS in ``makeSampleBuffer``) and skip the
        // pool allocation + Core Text pass entirely. When the text
        // changes we draw into a *fresh* pool buffer — the previously
        // cached buffer stays alive until the PiP system releases its
        // in-flight sample, so the layer always reads from a buffer
        // we are NOT actively writing into. That's the fix for the
        // intermittent blank-card frames seen at high fps presets and
        // during PiP startup / app foreground transitions.
        let offsetsKey = offsets.joined(separator: "|")
        let pixelBuffer: CVPixelBuffer
        if text == lastDrawnText, offsetsKey == lastDrawnOffsetsKey, let cached = lastPixelBuffer {
            pixelBuffer = cached
        } else {
            guard let fresh = drawNextFrame(text: text, offsets: offsets, pipeline: pipeline) else { return }
            pixelBuffer = fresh
            lastDrawnText = text
            lastDrawnOffsetsKey = offsetsKey
            lastPixelBuffer = fresh
        }
        guard let sampleBuffer = makeSampleBuffer(pixelBuffer: pixelBuffer, pipeline: pipeline) else { return }
        if sampleBufferDisplayLayer.status == .failed {
            sampleBufferDisplayLayer.flushAndRemoveImage()
        }
        sampleBufferDisplayLayer.enqueue(sampleBuffer)
    }

    /// Allocate a fresh pool buffer, lock it, build a CGContext over
    /// its base address, draw the card, and return the buffer. The
    /// lock is released via ``defer`` *before* the buffer is handed
    /// off to ``CMSampleBufferCreateReadyWithImageBuffer`` so the PiP
    /// system can lock the IOSurface itself for sampling. Pool buffers
    /// are not zeroed on allocation, but ``drawCard`` paints the full
    /// background before any glyphs land so stale prior contents are
    /// always overwritten.
    private func drawNextFrame(text: String, offsets: [String], pipeline: RenderPipeline) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let allocStatus = CVPixelBufferPoolCreatePixelBuffer(
            kCFAllocatorDefault,
            pipeline.pixelBufferPool,
            &pixelBuffer,
        )
        guard allocStatus == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let context = CGContext(
            data: baseAddress,
            width: pipeline.pixelWidth,
            height: pipeline.pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: pipeline.colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        ) else {
            return nil
        }
        // The buffer is allocated at ``pixelScale``× ``renderSize`` so the
        // PiP system has enough source pixels to present crisp digits on
        // Retina displays (a 1× buffer would be upscaled across a
        // physically larger window → blurry). Scale user space back to
        // POINTS so ``drawCard`` keeps laying out against ``renderSize``.
        // This is a uniform POSITIVE scale, NOT the forbidden
        // ``scaleBy(y: -1)`` flip; the IOSurface y-up alignment is intact.
        context.scaleBy(x: pipeline.pixelScale, y: pipeline.pixelScale)
        drawCard(text: text, offsets: offsets, context: context, pipeline: pipeline)
        return pixelBuffer
    }

    private func makePipeline() -> RenderPipeline? {
        // Supersample the buffer so the PiP system has enough source pixels
        // to present crisp text. The floating window's on-screen size is
        // derived by the system from the buffer's ASPECT RATIO (plus a
        // device-dependent short-edge minimum), NOT its absolute pixel count
        // - so scaling both edges by the same factor keeps the window the
        // same size + aspect ratio while raising crispness. A 1×
        // buffer (point resolution) on a @3x iPhone would be
        // stretched ~135 px across a ~400 px window, blurring the digits (the
        // "smaller pixel buffer → blurrier text" finding).
        //
        // The supersample is keyed on the LONG edge. The system scales the
        // whole buffer to its floating window (preserving aspect), so giving
        // the long edge enough pixels to cover the window's physical long edge
        // keeps BOTH edges crisp. A large PiP window long edge is ~480pt and
        // the densest display @3x → ~1440px, so render the long edge to
        // ``crispLongPixels`` (generous, to kill the recurring soft-text
        // reports on big cards) with a ``maxLongPixels`` cap to bound pool
        // memory. A short-edge floor would leave a tall
        // card under-resolved (small buffer stretched across a big window →
        // soft text). The native display scale is a lower bound so a small card
        // is never rendered below native density. ``UITraitCollection.current``
        // (not the iOS-13-deprecated ``UIScreen.main``) reads it on the main
        // actor; fall back to 2 if the trait reports 0 (it can off-screen).
        let crispLongPixels: CGFloat = 1500
        let maxLongPixels: CGFloat = 1800
        let traitScale = UITraitCollection.current.displayScale
        let nativeScale = max(1, traitScale > 0 ? traitScale : 2)
        let longEdge = max(renderSize.width, renderSize.height)
        var pixelScale = longEdge > 0 ? max(nativeScale, crispLongPixels / longEdge) : nativeScale
        if longEdge > 0 {
            pixelScale = min(pixelScale, maxLongPixels / longEdge)
        }
        let width = Int((renderSize.width * pixelScale).rounded())
        let height = Int((renderSize.height * pixelScale).rounded())
        // ``kCVPixelBufferIOSurfacePropertiesKey`` is REQUIRED for PiP:
        // the system PiP window is rendered by a separate process and
        // can only display IOSurface-backed frames. Without it the
        // in-app ``AVSampleBufferDisplayLayer`` still draws (because it
        // reads memory directly), but the floating PiP card stays empty.
        let bufferAttributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        // Min count of 3 covers: 1 buffer cached as ``lastPixelBuffer``,
        // 1 in flight to the PiP system, and 1 spare for the next
        // ``drawNextFrame`` allocation. The pool grows on demand if
        // all three are still in use; capping the buffer age is
        // unnecessary because the cache + in-flight pair turns over
        // in milliseconds.
        let poolAttributes: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 3,
        ]
        var pool: CVPixelBufferPool?
        let poolStatus = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            bufferAttributes as CFDictionary,
            &pool,
        )
        guard poolStatus == kCVReturnSuccess, let pool else { return nil }

        // Build the format description once from a probe buffer. All
        // pool buffers share the same dimensions + pixel format, so
        // the description is reused for every ``makeSampleBuffer``
        // call. ``probeBuffer`` returns to the pool's available list
        // when this scope releases the strong reference.
        var probeBuffer: CVPixelBuffer?
        let probeStatus = CVPixelBufferPoolCreatePixelBuffer(
            kCFAllocatorDefault,
            pool,
            &probeBuffer,
        )
        guard probeStatus == kCVReturnSuccess, let probeBuffer else { return nil }
        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: probeBuffer,
            formatDescriptionOut: &formatDescription,
        )
        guard formatStatus == noErr, let formatDescription else { return nil }
        // No ``translateBy + scaleBy(y: -1)`` flip in ``drawNextFrame``.
        // ``CGContext`` for a ``CVPixelBuffer`` backed by an IOSurface
        // in ``32BGRA`` already aligns its native y-up Core Graphics
        // coordinate system with the way ``AVSampleBufferDisplayLayer``
        // reads the surface — a manual flip produces an upside-down
        // PiP card. ``CTLineDraw`` writes glyphs upright in CG-space,
        // and the ``drawCard`` y math positions the baseline in the
        // same y-up space.
        return RenderPipeline(
            pixelBufferPool: pool,
            formatDescription: formatDescription,
            pixelWidth: width,
            pixelHeight: height,
            pixelScale: pixelScale,
            // Pure black, not the (0.07, 0.09, 0.13) dark-blue tint
            // the rest of the dark-mode UI uses. iOS appears to apply
            // a subtle luminance floor on the floating PiP card chrome
            // that made the near-black tint read as visibly lighter
            // than expected once the card is detached from the host
            // sheet — pure black bottoms that out and keeps the
            // floating card reading as actually dark.
            backgroundColor: CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0),
            textColor: CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            fontSize: 80,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
        )
    }


    private func drawCard(text: String, offsets: [String], context: CGContext, pipeline: RenderPipeline) {
        let cardH = renderSize.height
        context.setFillColor(pipeline.backgroundColor)
        context.fill(CGRect(x: 0, y: 0, width: renderSize.width, height: cardH))

        // The full geometry (reserved offset band, timer placement + size, each
        // offset's font + centre) is computed by ``PiPCardLayout`` so this
        // renderer and the sheet's SwiftUI preview consume IDENTICAL numbers and
        // can never drift. ``PiPCardLayout`` works in TOP-LEFT points; convert
        // each element's centre to CG y-up here and seat the optical bounds.
        let layout = PiPCardLayout.compute(
            cardSize: renderSize,
            timerText: text,
            offsetTexts: offsets,
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
        )

        func draw(_ element: PiPCardLayout.Element, color: CGColor) {
            let attr = NSAttributedString(string: element.text, attributes: [
                .font: element.font,
                .foregroundColor: UIColor(cgColor: color),
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let cgCenterY = cardH - element.center.y
            let x = element.center.x - b.width / 2 - b.origin.x
            let y = cgCenterY - b.height / 2 - b.origin.y
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }

        draw(layout.timer, color: pipeline.textColor)
        for offset in layout.offsets {
            draw(offset, color: PiPCardLayout.offsetReadoutCGColor)
        }
    }

    /// Measure ``text`` at the monospaced-digit variant of ``baseFont`` and
    /// return a monospaced variant scaled to fit BOTH ``availableWidth`` and
    /// ``availableHeight``. With ``allowGrow`` false the font only shrinks
    /// (never past ``baseFont``'s size); with ``allowGrow`` true it also scales
    /// UP to saturate a roomy budget - used by the main timer (and the
    /// auto-growing offset readouts) so the digits fill a large card. The
    /// system scales the buffer onto the floating window preserving aspect, so
    /// filling the buffer fills the window.
    ///
    /// Height-fitting matters because the width range is wide AND the height
    /// range goes down to ``minPipHeight``: a 1000×30 card has acres of width
    /// but only 30 pt of height, so without the height clamp an 80 pt readout
    /// is clipped top/bottom. The caller passes ~99% of the card height so the
    /// digits fill the card with a hairline margin.
    ///
    /// The 0.12 floor keeps the worst-case 10-char WAITING readout
    /// ("1437:00:00") readable at the narrowest allowed width; it only floors
    /// the WIDTH ratio (a tiny height is allowed to shrink the glyphs all the
    /// way down so they never clip vertically). Both the measurement and the
    /// returned font carry the ``tnum`` feature so the caller never has a
    /// measure/draw font mismatch.
    static func scaledMonoFontToFit(
        text: String,
        baseFont: UIFont,
        availableWidth: CGFloat,
        availableHeight: CGFloat = .greatestFiniteMagnitude,
        allowGrow: Bool = false,
    ) -> UIFont {
        let baseMono = monospacedDigitVariant(of: baseFont)
        guard availableWidth > 0 else { return baseMono }
        let measureAttr = NSAttributedString(string: text, attributes: [.font: baseMono])
        let measureLine = CTLineCreateWithAttributedString(measureAttr)
        let measured = CTLineGetBoundsWithOptions(measureLine, .useOpticalBounds)
        let minScale: CGFloat = 0.12
        // Width ratio is floored (keep digits legible); height ratio is not
        // (a short card must shrink past the floor rather than clip).
        let widthScale = measured.width > 0 ? max(minScale, availableWidth / measured.width) : 1
        let heightScale = (availableHeight > 0 && measured.height > 0) ? availableHeight / measured.height : 1
        var fitScale = min(widthScale, heightScale)
        // ``allowGrow`` lets the MAIN readout scale UP to fill a big card
        // (the buffer fills the window 1:1, so filling the buffer fills the
        // floating card). Offsets pass ``false`` so they never exceed their
        // ``offsetScale``-derived target - they only shrink to fit a corner.
        if !allowGrow { fitScale = min(fitScale, 1) }
        guard abs(fitScale - 1) > 0.001 else { return baseMono }
        let scaledSize = baseFont.pointSize * fitScale
        // ``UIFont.withSize`` strips descriptor attributes, so re-apply
        // ``tnum`` after sizing.
        return monospacedDigitVariant(of: baseFont.withSize(scaledSize))
    }

    private static func monospacedDigitVariant(of font: UIFont) -> UIFont {
        // Request the OpenType ``tnum`` feature via the descriptor so
        // every numeral renders at the same advance width — same
        // behaviour SwiftUI's ``.monospacedDigit()`` modifier produces.
        let featureSettings: [[UIFontDescriptor.FeatureKey: Any]] = [[
            UIFontDescriptor.FeatureKey.featureIdentifier: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.typeIdentifier: kMonospacedNumbersSelector,
        ]]
        let descriptor = font.fontDescriptor.addingAttributes([
            .featureSettings: featureSettings,
        ])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private func makeSampleBuffer(pixelBuffer: CVPixelBuffer, pipeline: RenderPipeline) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: frameRate.sampleTimescale),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid,
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: pipeline.formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer,
        )
        guard sampleStatus == noErr else { return nil }
        return sampleBuffer
    }
}

extension PiPTimerController: AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = true
            // Start the dispatch render timer here, not in
            // ``configure(...)``. While the user is still on the
            // picker, no PiP card exists; running 30–120 fps Core Text
            // passes against an off-screen layer wastes the main
            // thread. The hosting sheet's opaque preview panel covers
            // the layer so the user never sees a frozen preview during
            // this window.
            self.startRenderTimer()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = false
            // Stop driving the layer the moment PiP exits — the user
            // has either dismissed PiP or the sheet is going away.
            // Without cancelling here the timer would keep ticking, blocking
            // main-thread work until ``deinit`` ran.
            self.renderTimer?.cancel()
            self.renderTimer = nil
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void,
    ) {
        completionHandler(true)
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void,
    ) {
        completionHandler()
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions,
    ) {}
}

/// SwiftUI host for the `AVSampleBufferDisplayLayer` owned by
/// `PiPTimerController`. The layer MUST live inside a visible view
/// hierarchy before `AVPictureInPictureController.startPictureInPicture()`
/// will succeed; previously the layer was an orphan so PiP silently
/// refused to start.
struct SampleBufferLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> SampleBufferHostView {
        let view = SampleBufferHostView()
        // Match the CVPixelBuffer background (pure black) so the
        // inline placeholder behind the SwiftUI ``Text`` overlay
        // reads identically to the floating PiP card.
        view.backgroundColor = .black
        view.hostedLayer = layer
        return view
    }

    func updateUIView(_ uiView: SampleBufferHostView, context: Context) {
        uiView.hostedLayer = layer
    }
}

final class SampleBufferHostView: UIView {
    var hostedLayer: AVSampleBufferDisplayLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let hostedLayer {
                hostedLayer.frame = bounds
                layer.addSublayer(hostedLayer)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hostedLayer?.frame = bounds
    }
}
