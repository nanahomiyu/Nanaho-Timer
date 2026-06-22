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
/// The controller does not own a `SessionManifest`. The caller provides
/// a closure that returns the current timer text (from the
/// single-source-of-truth `SharedRemoteClock`), and the controller
/// re-renders on every tick.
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
    /// property (as the previous version did) made
    /// `startPictureInPicture()` a silent no-op.
    let sampleBufferDisplayLayer = AVSampleBufferDisplayLayer()
    private var pictureInPictureController: AVPictureInPictureController?
    private var textProvider: () -> String = { "15:00:00" }
    /// Returns at most 2 entries (matching ``SessionTimeline.maxOffsets``):
    /// index 0 → bottom-leading "SS" readout, index 1 → bottom-trailing.
    /// Empty array means advanced mode is off.
    private var offsetTextProvider: () -> [String] = { [] }
    private var frameRate: PiPFrameRate = .defaultValue
    private let renderSize = CGSize(width: 420, height: 180)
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
        frameRate: PiPFrameRate,
    ) {
        textProvider = cardTextProvider
        self.offsetTextProvider = offsetTextProvider
        self.frameRate = frameRate
        // Force a redraw on the first ``renderFrame`` after reconfigure
        // even if the formatted text happens to match the previously-
        // drawn frame. Today this only matters when the caller swaps
        // ``cardTextProvider`` mid-session (timezone or battle-time
        // change in ``PiPTimerSheet``); the pipeline itself is keyed
        // to a fixed ``renderSize`` so it stays valid across configure
        // calls. If a future caller resizes the card, invalidate
        // ``pipeline`` here as well.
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
        drawCard(text: text, offsets: offsets, context: context, pipeline: pipeline)
        return pixelBuffer
    }

    private func makePipeline() -> RenderPipeline? {
        let width = Int(renderSize.width)
        let height = Int(renderSize.height)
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

    /// Horizontal padding (px) reserved on each side of the timer text
    /// so the readout never sits flush against the card edge. Symmetric
    /// vertical padding is enforced implicitly by the centering math.
    private static let cardHorizontalPadding: CGFloat = 12

    private func drawCard(text: String, offsets: [String], context: CGContext, pipeline: RenderPipeline) {
        let bounds = CGRect(x: 0, y: 0, width: renderSize.width, height: renderSize.height)
        context.setFillColor(pipeline.backgroundColor)
        context.fill(bounds)

        // Build a Core Text line. ``font(size:)`` resolves the bundled
        // Inter Bold when registered, else the system bold face — both
        // ship tabular digits via the ``monospacedDigit()`` modifier
        // SwiftUI applied previously, but Core Text needs the feature
        // requested explicitly via ``UIFont.fontDescriptor`` flags.
        //
        // Long-text scaling: the readout grows past the canonical
        // ``MM:SS:CC`` (8 chars) when the user picks a battle several
        // hours out — WAITING remaining can hit four-digit minutes
        // ("1437:00:00", 10 chars). At a fixed 80 pt the longer string
        // overflows the 420-wide pixel buffer and the PiP card clips
        // leading or trailing digits. The previous SwiftUI
        // ``minimumScaleFactor`` was lost when rendering moved to
        // direct Core Text. Measure the line at the base font, then
        // recreate the font at a scaled size if it doesn't fit the
        // available width (renderSize.width minus symmetric padding).
        let availableWidth = renderSize.width - 2 * Self.cardHorizontalPadding
        let baseFont = FontLoader.uiKitTimerFont(size: pipeline.fontSize, weight: .bold)
        // Measure and draw with the SAME monospaced-digit variant. Going
        // through the proportional base font for either step would let
        // measurement and drawing disagree on glyph advances for the
        // system fallback face (Inter Bold's ``tnum`` is identical
        // mono/proportional, but the system bold is not).
        let monoFont = scaledMonoFontToFit(text: text, baseFont: baseFont, availableWidth: availableWidth)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: UIColor(cgColor: pipeline.textColor),
        ]
        let attr = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attr)
        let lineBounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        // Centred horizontally and vertically. Core Text draws from
        // the baseline so add half the cap-height on top of the
        // vertical centre to seat the glyphs visually.
        let x = (renderSize.width - lineBounds.width) / 2 - lineBounds.origin.x
        let y = (renderSize.height - lineBounds.height) / 2 - lineBounds.origin.y
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)

        // Advanced-mode offset readouts. Drawn AFTER the main line so
        // they sit visually on top of any background-only pixels in the
        // bottom corners. Font size is ~28 pt against the 80 pt main —
        // small enough not to compete, large enough to read in the
        // floating PiP card. Same monospaced-digit variant so
        // measurement matches drawing across the system fallback face.
        //
        // Each corner string is run through ``scaledMonoFontToFit`` with
        // its own width budget so a longer-than-expected offset string
        // (today always two-character "SS", but defensively checked)
        // never clips the buffer or runs into the centred main line.
        // The width budget is half of the available width minus a
        // ``2 × cornerInset`` gap that keeps the two corner readouts
        // visually separated from each other and from the card edges.
        guard !offsets.isEmpty else { return }
        let offsetFontSize = pipeline.fontSize * 0.32
        let offsetBaseFont = FontLoader.uiKitTimerFont(size: offsetFontSize, weight: .bold)
        let offsetColor = UIColor(red: 0.61, green: 0.69, blue: 0.83, alpha: 1.0)
        let cornerInset: CGFloat = 8
        let baselineY: CGFloat = 4
        let offsetWidthBudget = max(0, (renderSize.width - 4 * cornerInset) / 2)
        if let firstText = offsets.first {
            let firstFont = scaledMonoFontToFit(
                text: firstText,
                baseFont: offsetBaseFont,
                availableWidth: offsetWidthBudget,
            )
            let attr = NSAttributedString(string: firstText, attributes: [
                .font: firstFont,
                .foregroundColor: offsetColor,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let lineBounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            // Bottom-left: x at left edge + inset; y at baseline so
            // glyph descenders clear the bottom edge by ``baselineY``.
            let x = cornerInset - lineBounds.origin.x
            let y = baselineY - lineBounds.origin.y
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
        if offsets.count >= 2 {
            let secondText = offsets[1]
            let secondFont = scaledMonoFontToFit(
                text: secondText,
                baseFont: offsetBaseFont,
                availableWidth: offsetWidthBudget,
            )
            let attr = NSAttributedString(string: secondText, attributes: [
                .font: secondFont,
                .foregroundColor: offsetColor,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let lineBounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            // Bottom-right: x at right edge minus inset minus width.
            let x = renderSize.width - cornerInset - lineBounds.width - lineBounds.origin.x
            let y = baselineY - lineBounds.origin.y
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
    }

    /// Measure ``text`` at the monospaced-digit variant of ``baseFont``
    /// and return either that variant (if it already fits) or a
    /// downscaled monospaced variant whose rendered width matches
    /// ``availableWidth``. A 0.5 floor caps the shrink so the readout
    /// stays legible even in pathological long strings.
    ///
    /// Both the measurement and the returned font carry the ``tnum``
    /// feature so the caller never has a measure/draw font mismatch.
    private func scaledMonoFontToFit(text: String, baseFont: UIFont, availableWidth: CGFloat) -> UIFont {
        let baseMono = monospacedDigitVariant(of: baseFont)
        guard availableWidth > 0 else { return baseMono }
        let measureAttr = NSAttributedString(string: text, attributes: [.font: baseMono])
        let measureLine = CTLineCreateWithAttributedString(measureAttr)
        let measuredWidth = CTLineGetBoundsWithOptions(measureLine, .useOpticalBounds).width
        guard measuredWidth > availableWidth else { return baseMono }
        let minScale: CGFloat = 0.5
        let scale = max(minScale, availableWidth / measuredWidth)
        let scaledSize = max(baseFont.pointSize * scale, baseFont.pointSize * minScale)
        // ``UIFont.withSize`` strips descriptor attributes, so re-apply
        // ``tnum`` after sizing.
        return monospacedDigitVariant(of: baseFont.withSize(scaledSize))
    }

    private func monospacedDigitVariant(of font: UIFont) -> UIFont {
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
            // Without cancelling here the timer would keep ticking,
            // blocking main-thread work until ``deinit`` ran.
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
/// will succeed; an orphan layer causes PiP to silently refuse to start.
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
