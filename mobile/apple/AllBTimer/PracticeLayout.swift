import CoreGraphics

/// Single layout for the battle scene, shared with `packages/shared/src/practice/layout.ts`.
///
/// The HUD is the game's own 1334 x 750 canvas, centred on the stage; only the
/// court goes to the edges. Numbers are canvas units unless they are a minimum
/// in points.
struct PracticeLayout: Equatable {
    /// `left`, `right`, `top`: a cutout or a visible system bar. `bottom`: a visible
    /// system bar only. `indicator`: a home indicator, which pictures may lie beside
    /// or under, but nothing that takes a press.
    struct Insets: Equatable {
        var left: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0, indicator: CGFloat = 0
    }

    /// Text sizes, points.
    struct TextSizes: Equatable {
        var menu: CGFloat = 0, name: CGFloat = 0, namePad: CGFloat = 0, nameSquare: CGFloat = 0, nameGap: CGFloat = 0
        var pillTime: CGFloat = 0, pillLevel: CGFloat = 0, battleClock: CGFloat = 0, score: CGFloat = 0, auto: CGFloat = 0
        var chat: CGFloat = 0, ringCount: CGFloat = 0, ringLabel: CGFloat = 0, streak: CGFloat = 0, timing: CGFloat = 0
    }

    static let canvas = CGSize(width: 1334, height: 750)
    /// The two legions, the same in every language: never translated, never cut.
    static let legionLeft = "バシャンドレ"
    static let legionRight = "クエレブレ"
    /// The smallest side of anything that takes a press.
    static let touch: CGFloat = 48

    private(set) var size = CGSize.zero
    /// The system's window buttons, opened; empty in a full screen.
    private(set) var controls = CGRect.zero
    /// One canvas unit in points.
    private(set) var u: CGFloat = 0
    private(set) var menu = CGRect.zero, home = CGRect.zero, nameLeft = CGRect.zero, nameRight = CGRect.zero
    private(set) var battleClock = CGRect.zero, scoreLeft = CGRect.zero, scoreRight = CGRect.zero, scoreBar = CGRect.zero
    private(set) var cards: [CGRect] = [], badges: [CGRect] = []
    private(set) var ring = CGRect.zero, streak = CGRect.zero, emblem = CGRect.zero
    private(set) var auto = CGRect.zero, list = CGRect.zero, emote = CGRect.zero, pencil = CGRect.zero, bubble = CGRect.zero
    private(set) var chatStrip = CGRect.zero, chatText = CGRect.zero
    private(set) var timingBar = CGRect.zero, call = CGRect.zero, log = CGRect.zero
    private(set) var pill = CGRect.zero, subtitle = CGRect.zero, homeTouch = CGRect.zero
    private(set) var text = TextSizes()
    private(set) var showsRingLabel = false
    /// The hand again, as numbers a frame can use: diameter, way to the next card, first centre.
    private(set) var d: CGFloat = 0, pitch: CGFloat = 0, cardCy: CGFloat = 0
    private var firstCx: CGFloat = 0

    init() {}

    /// `timer` is where the player's timer rests: only the pill and the subtitle make room for it.
    /// `controls` is the area of the system's opened window buttons in the leading top corner: HOME alone
    /// makes room for them, and only where they lie on its touch area.
    init(size: CGSize, insets: Insets, timer: CGRect?, controls: CGSize = .zero) {
        self.size = size
        self.controls = CGRect(origin: .zero, size: controls)
        // A cutout lives in the empty side margin. When it is wider the canvas moves
        // aside, and shrinks only when both sides together have no room.
        let u = min((size.width - insets.left - insets.right) / Self.canvas.width, size.height / Self.canvas.height)
        self.u = u
        let canvasW = Self.canvas.width * u
        let left = max(insets.left, min((size.width - canvasW) / 2, size.width - insets.right - canvasW))
        let right = left + canvasW
        let top = insets.top
        let bottom = size.height - insets.bottom
        let mid = (left + right) / 2
        func centred(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat? = nil) -> CGRect {
            CGRect(x: x - w / 2, y: y - (h ?? w) / 2, width: w, height: h ?? w)
        }

        // Top row.
        let topCy = top + max(30 * u, 16)
        let plateH = max(35 * u, 24)
        let plateY = topCy - plateH / 2
        let barW = 640 * u
        let barX = mid - barW / 2
        let menuW = max(80 * u, 44)
        menu = CGRect(x: right - 10 * u - menuW, y: plateY, width: menuW, height: plateH)
        home = CGRect(x: left + 10 * u, y: plateY, width: menuW, height: plateH)
        let nameX = max(121 * u, 10 * u + menuW + 4)
        let nameW = min(190 * u, barX - 8 * u - left - nameX)
        nameLeft = CGRect(x: left + nameX, y: plateY, width: nameW, height: plateH)
        nameRight = CGRect(x: right - nameX - nameW, y: plateY, width: nameW, height: plateH)
        battleClock = centred(mid, top + 32.2 * u, 100 * u, 32 * u)
        scoreLeft = CGRect(x: barX, y: top + 23 * u, width: 200 * u, height: 25 * u)
        scoreRight = CGRect(x: barX + barW - 200 * u, y: top + 23 * u, width: 200 * u, height: 25 * u)
        scoreBar = CGRect(x: barX, y: top + 56 * u, width: barW, height: 18 * u)

        // The hand: the pitch keeps the discs apart, growing to the left.
        let d = max(96 * u, Self.touch)
        let pitch = max(119 * u, d + 3)
        let lift = max(0, insets.indicator + 2 - (140 * u - d / 2) - insets.bottom)
        let handCy = bottom - 140 * u - lift
        let s = d / 96
        let firstCx = right - 171 * u - 4 * pitch
        self.d = d
        self.pitch = pitch
        cardCy = handCy
        self.firstCx = firstCx
        for i in 0..<PracticeScene.handSize {
            let x = firstCx + CGFloat(i) * pitch
            cards.append(centred(x, handCy, d))
            badges.append(centred(x + 38 * s, handCy - 32 * s, 53 * s))
        }
        let ringD = 92 * u
        ring = centred(min(right - 769 * u, cards[0].minX - 4 - ringD / 2), handCy, ringD)
        streak = centred(right - 47 * u, bottom - 146 * u - lift, 66 * u)
        emblem = centred(left + 55 * u, bottom - 148 * u - lift, 85 * u)

        // Bottom row.
        let rowCy = bottom - 49 * u
        let autoW = max(80 * u, 40)
        auto = centred(left + 16 * u + autoW / 2, bottom - 48.5 * u, autoW, max(35 * u, 18))
        list = centred(left + 170 * u, rowCy, 38 * u, 23 * u)
        emote = centred(left + 260.5 * u, rowCy, 29.3 * u)
        pencil = centred(right - 167.5 * u, rowCy, 25.5 * u)
        bubble = centred(right - 60 * u, rowCy, 35.7 * u, 27 * u)
        let stripX = left + 317 * u
        chatStrip = CGRect(x: stripX, y: bottom - 70 * u, width: right - 117 * u - stripX, height: 40 * u)
        let chatH = max(18 * u, 12)
        let chatX = left + 343 * u
        chatText = CGRect(x: chatX, y: bottom - 50.5 * u - chatH / 2, width: pencil.minX - 12 * u - chatX, height: chatH)

        // The app's own parts: the fast/slow bar just above the hand, CALL above it.
        let hitH = max(26 * u, 20)
        let hitW = max(400 * u, 262)
        timingBar = CGRect(x: mid - hitW / 2, y: handCy - 58.5 * s - max(8 * u, 4) - hitH, width: hitW, height: hitH)
        let callH = max(142 * u, 80)
        let callCy = min(top + 0.49 * (bottom - top), timingBar.minY - 6 - callH / 2)
        call = centred(mid, callCy, max(225 * u, 146), callH)
        let logW = min(300 * u, menu.maxX - (barX + barW) - 8 * u)
        log = CGRect(x: menu.maxX - logW, y: plateY + plateH + 7, width: logW, height: max(28 * u, 20))

        // The pill stands 4 pt under a timer that rests on its place, while it fits above CALL.
        let pillH = max(32 * u, 22)
        let pillW = max(176 * u, 112)
        let hanging = timer.flatMap { $0.minX < mid + pillW / 2 && $0.maxX > mid - pillW / 2 ? $0 : nil }
        var pillY = top + 86 * u
        if let t = hanging, t.minY < pillY + pillH, t.maxY > pillY - 4, t.maxY + 4 + pillH <= call.minY {
            pillY = t.maxY + 4
        }
        pill = CGRect(x: mid - pillW / 2, y: pillY, width: pillW, height: pillH)
        // The subtitle is centred in the gap above CALL, or under it when only that one holds a line (27 pt).
        var from = pill.maxY
        if let t = hanging, t.minY < call.minY { from = max(from, t.maxY) }
        let above = (y: from + 4, h: call.minY - from - 8)
        let below = (y: call.maxY + 4, h: timingBar.minY - call.maxY - 8)
        let slot = above.h >= 27 || above.h >= below.h ? above : below
        let subW = min(560 * u + 80, 2 * (log.minX - 6 - mid))
        subtitle = CGRect(x: mid - subW / 2, y: slot.y, width: subW, height: max(0, slot.h))
        // HOME takes the whole corner.
        homeTouch = CGRect(x: left, y: top, width: max(Self.touch, home.maxX - left),
                           height: max(Self.touch, topCy + plateH / 2 - top))
        if !self.controls.isEmpty, homeTouch.intersects(self.controls) {
            // The system takes every press there: HOME stands right under the buttons.
            homeTouch = CGRect(x: left, y: self.controls.maxY, width: homeTouch.width, height: max(Self.touch, plateH))
            home.origin.y = homeTouch.midY - plateH / 2
        }

        text.menu = max(23.5 * u, 12)
        text.namePad = max(3, 10 * u)
        text.nameSquare = max(7, 13 * u)
        text.nameGap = max(3, 8 * u)
        let nameRoom = nameW - text.namePad - text.nameSquare - text.nameGap - max(2, 4 * u)
        text.name = min(max(17 * u, 11), nameRoom / 6.1)
        text.pillTime = max(24 * u, 16)
        text.pillLevel = max(16 * u, 11)
        text.battleClock = 31 * u
        text.score = max(23.5 * u, 12)
        text.auto = max(23.5 * u, 11)
        text.chat = chatH
        text.ringCount = 30 * u
        text.ringLabel = max(13 * u, 7)
        text.streak = max(24 * u, 11)
        text.timing = max(16 * u, 11)
        // Under 48 pt five Chinese letters would touch the arc.
        showsRingLabel = ringD >= 48
    }

    /// The centre of a card at `slot`, fractions on the way between two.
    @inline(__always) func cardCx(_ slot: CGFloat) -> CGFloat { firstCx + slot * pitch }

    /// How far from its centre a card takes a press: a little past the disc, never into the next one.
    var reach: CGFloat { min(0.6 * d, pitch / 2) }

    /// Which hand slot a touch at `p` hits, or -1.
    func slotAt(_ p: CGPoint) -> Int {
        for s in cards.indices {
            let dx = p.x - cardCx(CGFloat(s)), dy = p.y - cardCy
            if dx * dx + dy * dy <= reach * reach { return s }
        }
        return -1
    }
}
