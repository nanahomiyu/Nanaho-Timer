import SwiftUI

/*
 * The wizard's mark (the desktop ui/src/components/BindRune.tsx): three strands
 * on a 24-unit box, each a neon tube of glow, body and core. From 24 pt up the
 * glow is blurred; below it the strokes thicken and the glow stays unblurred at
 * half strength, so the mark holds at button size.
 */
struct BindRune: View {
    var size: CGFloat = 20

    private struct Strand {
        let path: Path
        let glow: Color
        let body: Color
        let core: Color
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }

    private static let strands: [Strand] = [
        // Mannaz, pink: M4 22.3V1.4l8.08 5.15M20.15 11.7V1.4L4 11.7
        Strand(path: Path { p in
            p.move(to: CGPoint(x: 4, y: 22.3))
            p.addLine(to: CGPoint(x: 4, y: 1.4))
            p.addLine(to: CGPoint(x: 12.08, y: 6.55))
            p.move(to: CGPoint(x: 20.15, y: 11.7))
            p.addLine(to: CGPoint(x: 20.15, y: 1.4))
            p.addLine(to: CGPoint(x: 4, y: 11.7))
        }, glow: rgb(0xB136B5), body: rgb(0xE04CE2), core: rgb(0xFF82FF)),
        // The Tir diagonal, cyan: M4 22.3l16.15-10.6
        Strand(path: Path { p in
            p.move(to: CGPoint(x: 4, y: 22.3))
            p.addLine(to: CGPoint(x: 20.15, y: 11.7))
        }, glow: rgb(0x047CB9), body: rgb(0x01C6F1), core: rgb(0x00E6FC)),
        // The white strokes: M12.08 6.55l8.07 5.15v10.6
        Strand(path: Path { p in
            p.move(to: CGPoint(x: 12.08, y: 6.55))
            p.addLine(to: CGPoint(x: 20.15, y: 11.7))
            p.addLine(to: CGPoint(x: 20.15, y: 22.3))
        }, glow: rgb(0x6C65AB), body: rgb(0xDEEEFB), core: rgb(0xFDFFFE)),
    ]

    var body: some View {
        let small = size < 24
        let k = size / 24
        let glowW: CGFloat = small ? 2.7 : 1.7
        let bodyW: CGFloat = small ? 1.75 : 1.0
        let coreW: CGFloat = small ? 0.85 : 0.48
        Canvas { ctx, _ in
            ctx.scaleBy(x: k, y: k)
            func line(_ w: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
            var glow = ctx
            if small {
                glow.opacity = 0.5
            } else {
                glow.addFilter(.blur(radius: 0.3))
            }
            for s in Self.strands { glow.stroke(s.path, with: .color(s.glow), style: line(glowW)) }
            for s in Self.strands { ctx.stroke(s.path, with: .color(s.body), style: line(bodyW)) }
            for s in Self.strands { ctx.stroke(s.path, with: .color(s.core), style: line(coreW)) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
