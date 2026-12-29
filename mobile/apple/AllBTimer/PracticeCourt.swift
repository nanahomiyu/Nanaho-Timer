import CoreGraphics
import Foundation
import ImageIO

/// The court behind the practice stage (`<resources>/practice/court.webp`,
/// 5200 x 2080 overscan image): cropped with the game's camera FOV framing
/// (narrower than 16:9 keeps horizontal framing fixed and adds top/bottom;
/// wider than 16:9 keeps vertical framing fixed and adds left/right), drawn
/// once from an uncached ImageIO decode into a bitmap of the stage's pixels. The pages
/// have it plain; a round has a copy with the game's darkening in the same pixels, so the
/// field is one static image either way. Same crop and shade as the web
/// (`ui/src/app/practice/court.ts`) and Android (`PracticeCourt.kt`): keep the stops
/// equal on all three.
enum PracticeCourt {
    static let width = 5_200
    static let height = 2_080
    /// The tallest decode on every host: a 1440p screen's own rows (web, Android, Apple).
    static let maxRows: CGFloat = 1_440
    private static let cameraBaseAspect: Double = 1_334.0 / 750.0
    private static let cameraBaseVfovDeg: Double = 10.0
    private static let cameraFocalMasterPx: Double = 12_818.8133
    private static let cameraMasterHeight: Double = 3_200.0

    /// The round's darkening, black over the full height: alpha (0-255) at each stop, behind
    /// the top row and behind the bottom row, the middle clear.
    static let scrimRGB: UInt32 = 0x000000
    static let scrimStops: [CGFloat] = [0, 0.02, 0.08, 0.16, 0.25, 0.3, 0.72, 0.8, 0.88, 0.94, 1]
    static let scrimAlphas: [UInt8] = [191, 168, 120, 66, 15, 0, 0, 28, 82, 138, 191]

    /// The centred camera-FOV source rect inside the overscan court image for the
    /// stage's aspect (5:4 to 32:9 exact; extreme aspects clamp to source bounds
    /// while preserving the stage's aspect).
    static func coverCrop(source: CGSize, stage: CGSize) -> CGRect {
        guard source.width > 0, source.height > 0, stage.width > 0, stage.height > 0 else {
            return CGRect(origin: .zero, size: source)
        }
        let sw = Double(source.width)
        let sh = Double(source.height)
        let r = Double(stage.width) / Double(stage.height)
        let focal = cameraFocalMasterPx * (sh / cameraMasterHeight)
        let vfovDeg = r < cameraBaseAspect ? cameraBaseVfovDeg * cameraBaseAspect / r : cameraBaseVfovDeg
        var ch = 2.0 * focal * tan(vfovDeg * .pi / 360.0)
        var cw = ch * r
        if cw > sw {
            cw = sw
            ch = cw / r
        }
        if ch > sh {
            ch = sh
            cw = ch * r
        }
        let w = CGFloat(min(sw, max(1.0, cw)))
        let h = CGFloat(min(sh, max(1.0, ch)))
        return CGRect(x: (source.width - w) / 2, y: (source.height - h) / 2, width: w, height: h)
    }

    /// The decoded size for a stage of `stage` pixels: those pixels, never more
    /// than the crop holds nor `maxRows` rows.
    static func pixels(crop: CGRect, stage: CGSize) -> CGSize {
        let scale = min(min(1, maxRows / crop.height), max(stage.width / crop.width, stage.height / crop.height))
        return CGSize(width: max(1, (crop.width * scale).rounded()), height: max(1, (crop.height * scale).rounded()))
    }

    static var url: URL? {
        Bundle.main.url(forResource: "court", withExtension: "webp", subdirectory: "practice")
    }

    /// The court for a stage of `stage` pixels, plain, or nil when the asset is
    /// missing. Blocking; safe off the main thread.
    static func image(stage: CGSize) -> CGImage? {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let full = CGSize(width: width, height: height)
        let crop = coverCrop(source: full, stage: stage)
        let out = pixels(crop: crop, stage: stage)
        // ImageIO decodes the whole WebP before scaling a thumbnail. Decode once
        // without caching and draw just the crop to limit peak memory. Only the
        // stage bitmap needs to stay resident.
        guard let court = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let part = court.cropping(to: crop.integral),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: Int(out.width), height: Int(out.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(origin: .zero, size: out))
        return ctx.makeImage()
    }

    /// A copy of `court` with the round's darkening. The picture hangs over the stage by
    /// `overhang` (a share of its height) above and below. Safe off the main thread.
    static func darkened(_ court: CGImage, overhang: CGFloat) -> CGImage? {
        let size = CGSize(width: court.width, height: court.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: court.width, height: court.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(court, in: CGRect(origin: .zero, size: size))
        let shade = PracticeArt.gradient(zip(scrimAlphas, scrimStops).map { (PracticeArt.rgb(scrimRGB, CGFloat($0) / 255), $1) })
        // Stop 0 is the stage's top edge: y runs up here.
        ctx.drawLinearGradient(shade, start: CGPoint(x: 0, y: size.height * (1 - overhang)), end: CGPoint(x: 0, y: size.height * overhang),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        return ctx.makeImage()
    }
}
