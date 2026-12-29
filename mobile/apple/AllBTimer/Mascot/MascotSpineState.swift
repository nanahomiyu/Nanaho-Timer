import Foundation

/*
 * Tracks and crossfades follow `packages/shared/src/mascot/spine/state.ts`.
 * Use Double for times and weights and preserve the order of operations
 * so that poses agree across platforms.
 *
 * - A crossfade from A to B over `mixDuration`: a property both animate goes
 *   from A's value to B's; one only A animates goes back to setup; one only B
 *   animates comes in from setup. Attachment and draw-order keys switch at the
 *   start of the crossfade.
 * - A crossfade interrupted by another keeps the half-faded pose.
 * - Rotations crossfade the short way as measured on the fade's first frame and
 *   keep that direction.
 * - A queued entry with delay <= 0 starts so that its crossfade ends when the
 *   previous entry's animation ends.
 * - Higher tracks apply over lower ones.
 *
 * Entries reference each other both ways while a crossfade runs (`mixingFrom`
 * back, `next` / `fadeWith` forward); the links break as fades complete, and
 * `clearTracks` / deinit break whatever is left, so no chain outlives the state.
 * Per frame (`update`, `apply`) nothing is allocated: the role pass reuses its
 * scratch table and walks the chain in place.
 */

/// Per-timeline role of an entry inside a crossfade chain.
private let roleFirst: UInt8 = 0 // the first entry to animate this property: blends from setup
private let roleSubsequent: UInt8 = 1 // a lower track or an older entry animates it: blends from current
private let roleHold: UInt8 = 2 // leaving, and the entry it fades into animates it too: applies fully
private let roleHoldFade: UInt8 = 3 // as HOLD, fading with a newer crossfade that does not animate it

final class SpineAnimationStateData {
    let skeletonData: SpineSkeletonData
    var defaultMix = 0.0
    private var mixes: [String: Double] = [:]

    init(_ skeletonData: SpineSkeletonData) {
        self.skeletonData = skeletonData
    }

    func setMix(_ from: String, _ to: String, _ duration: Double) {
        mixes[from + "\u{0}" + to] = duration
    }

    func getMix(_ from: SpineAnimation, _ to: SpineAnimation) -> Double {
        mixes[from.name + "\u{0}" + to.name] ?? defaultMix
    }
}

final class SpineTrackEntry {
    let animation: SpineAnimation
    let trackIndex: Int
    var loop: Bool
    /// Seconds before this entry starts (queued entries count down).
    var delay = 0.0
    /// Seconds this entry has played (times its timeScale).
    var trackTime = 0.0
    /// Track time at the last apply (-1: never applied).
    var trackLast = -1.0
    var nextTrackLast = -1.0
    var timeScale = 1.0
    var alpha = 1.0
    var mixDuration = 0.0
    var mixTime = 0.0
    /// How far the crossfade this entry interrupted had got (its older entries keep that share).
    var interruptAlpha = 1.0
    /// Sum of the weights this entry applied with while leaving (0: it no longer shows).
    var totalAlpha = 0.0
    fileprivate(set) var mixingFrom: SpineTrackEntry?
    fileprivate(set) var next: SpineTrackEntry?
    /// Below these crossfade fractions a leaving entry's attachment / draw-order keys still apply.
    var attachmentThreshold = 0.0
    var drawOrderThreshold = 0.0
    /// Roles per timeline, and the newer entry a HOLD_FADE fades with.
    fileprivate var roles: [UInt8]
    fileprivate var fadeWith: [SpineTrackEntry?]
    /// Per rotate timeline: the direction memory of a rotation crossfade (total, last difference).
    fileprivate var turn: [Double]
    fileprivate var turnFresh = true

    init(_ animation: SpineAnimation, trackIndex: Int, loop: Bool) {
        self.animation = animation
        self.trackIndex = trackIndex
        self.loop = loop
        let n = animation.timelines.count
        roles = [UInt8](repeating: 0, count: n)
        fadeWith = [SpineTrackEntry?](repeating: nil, count: n)
        turn = [Double](repeating: 0, count: n * 2)
    }

    /// The animation time this entry shows now.
    func animationTime() -> Double {
        let duration = animation.duration
        if loop { return duration == 0 ? 0 : trackTime.truncatingRemainder(dividingBy: duration) }
        return min(trackTime, duration)
    }
}

final class SpineAnimationState {
    let data: SpineAnimationStateData
    private(set) var tracks: [SpineTrackEntry?] = []
    private var rolesDirty = false
    /// Scratch of the role pass: the properties seen, a table over every property id stamped
    /// with the pass number (a Set or an array cleared per pass allocates in Debug).
    private var seenStamp: [UInt32]
    private var seenPass: UInt32 = 0
    private let propertySpan: Int

    init(_ data: SpineAnimationStateData) {
        self.data = data
        propertySpan = max(1, data.skeletonData.bones.count, data.skeletonData.slots.count)
        seenStamp = [UInt32](repeating: 0, count: 5 * propertySpan)
    }

    deinit {
        clearTracks()
    }

    func getCurrent(_ track: Int) -> SpineTrackEntry? {
        track >= 0 && track < tracks.count ? tracks[track] : nil
    }

    /// Plays `animation` now on `track`, crossfading from whatever plays there.
    @discardableResult
    func setAnimation(_ track: Int, _ animation: SpineAnimation, loop: Bool) -> SpineTrackEntry {
        let current = getCurrent(track)
        current?.next = nil
        let entry = makeEntry(track, animation, loop, current)
        setCurrent(track, entry)
        return entry
    }

    /// `setAnimation` by name (throws for an unknown animation).
    @discardableResult
    func setAnimation(_ track: Int, name: String, loop: Bool) throws -> SpineTrackEntry {
        setAnimation(track, try find(name), loop: loop)
    }

    /**
     * Queues `animation` after the last entry of `track`. With `delay` <= 0 it
     * starts `-delay` seconds before its crossfade would end with the end of the
     * previous entry's animation.
     */
    @discardableResult
    func addAnimation(_ track: Int, _ animation: SpineAnimation, loop: Bool, delay: Double = 0) -> SpineTrackEntry {
        var last = getCurrent(track)
        while let n = last?.next { last = n }
        let entry = makeEntry(track, animation, loop, last)
        var delay = delay
        if let last {
            last.next = entry
            if delay <= 0 {
                let duration = last.animation.duration
                delay = duration != 0 ? delay + duration - data.getMix(last.animation, animation) : 0
            }
        } else {
            setCurrent(track, entry)
        }
        entry.delay = delay
        return entry
    }

    /// `addAnimation` by name (throws for an unknown animation).
    @discardableResult
    func addAnimation(_ track: Int, name: String, loop: Bool, delay: Double = 0) throws -> SpineTrackEntry {
        addAnimation(track, try find(name), loop: loop, delay: delay)
    }

    func clearTrack(_ track: Int) {
        guard track >= 0, track < tracks.count else { return }
        Self.unlink(tracks[track])
        tracks[track] = nil
        rolesDirty = true
    }

    /// Drops what is queued after `entry` (Spine's clearNext).
    func clearNext(_ entry: SpineTrackEntry) {
        var q = entry.next
        entry.next = nil
        while let queued = q {
            q = queued.next
            queued.next = nil
        }
    }

    func clearTracks() {
        for head in tracks { Self.unlink(head) }
        tracks.removeAll()
        rolesDirty = true
    }

    /// Breaks the links of a dropped chain (and its queue) so its entries are freed.
    private static func unlink(_ head: SpineTrackEntry?) {
        var e = head
        while let entry = e {
            var q = entry.next
            entry.next = nil
            while let queued = q {
                q = queued.next
                queued.next = nil
            }
            for i in entry.fadeWith.indices { entry.fadeWith[i] = nil }
            e = entry.mixingFrom
            entry.mixingFrom = nil
        }
    }

    private func find(_ name: String) throws -> SpineAnimation {
        guard let a = data.skeletonData.animations[name] else { throw SpineFormatError("no animation \"\(name)\"") }
        return a
    }

    private func makeEntry(_ track: Int, _ animation: SpineAnimation, _ loop: Bool, _ last: SpineTrackEntry?) -> SpineTrackEntry {
        let e = SpineTrackEntry(animation, trackIndex: track, loop: loop)
        e.mixDuration = last.map { data.getMix($0.animation, animation) } ?? 0
        return e
    }

    private func setCurrent(_ track: Int, _ entry: SpineTrackEntry) {
        while tracks.count <= track { tracks.append(nil) }
        let from = tracks[track]
        tracks[track] = entry
        if let from {
            entry.mixingFrom = from
            entry.mixTime = 0
            // Interrupting a crossfade: the entries it was leaving keep the share they still had.
            if from.mixingFrom != nil && from.mixDuration > 0 { entry.interruptAlpha *= min(1, from.mixTime / from.mixDuration) }
            from.turnFresh = true
        }
        rolesDirty = true
    }

    /// Advances every track by `delta` seconds.
    func update(_ delta: Double) {
        var i = 0
        while i < tracks.count {
            defer { i += 1 }
            guard let current = tracks[i] else { continue }
            current.trackLast = current.nextTrackLast
            var step = delta * current.timeScale
            if current.delay > 0 {
                current.delay -= step
                if current.delay > 0 { continue }
                step = -current.delay
                current.delay = 0
            }
            if let next = current.next {
                let late = current.trackLast - next.delay
                if late >= 0 {
                    next.delay = 0
                    next.trackTime = late + delta * next.timeScale
                    current.trackTime += step
                    // The promoted entry points back at `current` (mixingFrom): drop the
                    // forward link, or the two keep each other alive once both are dropped.
                    current.next = nil
                    setCurrent(i, next)
                    var e: SpineTrackEntry? = next
                    while let entry = e, entry.mixingFrom != nil {
                        entry.mixTime += step
                        e = entry.mixingFrom
                    }
                    continue
                }
            }
            if current.mixingFrom != nil && advanceFades(current, delta) {
                current.mixingFrom = nil
                rolesDirty = true
            }
            current.trackTime += step
        }
    }

    /**
     * Advances the crossfades into `to`. A leaving entry is dropped once its fade
     * has completed and it no longer shows (an older entry can still show while a
     * newer fade it is held for runs; it then stays, paused). True when every fade
     * down the chain has completed: the caller then drops the whole chain.
     */
    private func advanceFades(_ to: SpineTrackEntry, _ delta: Double) -> Bool {
        guard let from = to.mixingFrom else { return true }
        let finished = advanceFades(from, delta)
        from.trackLast = from.nextTrackLast
        if to.mixTime > 0 && (to.mixTime >= to.mixDuration || to.timeScale == 0) {
            if from.totalAlpha == 0 || to.mixDuration == 0 {
                to.mixingFrom = from.mixingFrom
                to.interruptAlpha = from.interruptAlpha
                // `from` leaves the chain: its own links go with it (an older entry's `next`
                // may point at it while it points back at that entry).
                from.mixingFrom = nil
                from.next = nil
                // (An unoptimised `for in` allocates per pass, and every cut comes through here.)
                var k = 0
                while k < from.fadeWith.count {
                    from.fadeWith[k] = nil
                    k += 1
                }
                rolesDirty = true
            }
            return finished
        }
        from.trackTime += delta * from.timeScale
        to.mixTime += delta * to.timeScale
        return false
    }

    /// Poses `skeleton` from every track (bones and slots; call updateWorldTransform after).
    func apply(_ skeleton: SpineSkeleton) {
        if rolesDirty { assignRoles() }
        var i = 0
        while i < tracks.count {
            defer { i += 1 }
            guard let current = tracks[i], current.delay <= 0 else { continue }
            let base: SpineBase = i == 0 ? .current : .layered
            var mix = current.alpha
            if current.mixingFrom != nil { mix *= applyLeaving(current, skeleton, base) }
            let time = current.animationTime()
            let timelines = current.animation.timelines
            if mix == 1 {
                var t = 0
                while t < timelines.count {
                    Spine.applyTimeline(timelines[t], skeleton, time, 1, .setup)
                    t += 1
                }
            } else {
                let fresh = current.turnFresh
                current.turnFresh = false
                var t = 0
                while t < timelines.count {
                    let tl = timelines[t]
                    let b: SpineBase = current.roles[t] == roleFirst ? .setup : base
                    if tl.kind == .rotate {
                        mixRotation(current, t, skeleton, time, mix, b, fresh)
                    } else {
                        Spine.applyTimeline(tl, skeleton, time, mix, b)
                    }
                    t += 1
                }
            }
            current.nextTrackLast = current.trackTime
        }
    }

    /// Applies the entries `to` is fading in from (oldest first); returns `to`'s crossfade fraction.
    private func applyLeaving(_ to: SpineTrackEntry, _ skeleton: SpineSkeleton, _ base0: SpineBase) -> Double {
        guard let from = to.mixingFrom else { return 1 }
        if from.mixingFrom != nil { _ = applyLeaving(from, skeleton, base0) }
        var base = base0
        var mix: Double
        if to.mixDuration == 0 {
            // A cut: one frame that hands the leaving entry's properties back.
            mix = 1
            base = .setup
        } else {
            mix = min(1, to.mixTime / to.mixDuration)
        }
        let attachments = mix < from.attachmentThreshold
        let drawOrder = mix < from.drawOrderThreshold
        let time = from.animationTime()
        let timelines = from.animation.timelines
        let full = from.alpha * to.interruptAlpha
        let fading = full * (1 - mix)
        let fresh = from.turnFresh
        from.turnFresh = false
        from.totalAlpha = 0
        var t = 0
        while t < timelines.count {
            defer { t += 1 }
            let tl = timelines[t]
            let b: SpineBase
            let alpha: Double
            switch from.roles[t] {
            case roleSubsequent:
                if !attachments && tl.kind == .attachment { continue }
                if !drawOrder && tl.kind == .drawOrder { continue }
                b = base
                alpha = fading
            case roleFirst:
                b = .setup
                alpha = fading
            case roleHold:
                b = .setup
                alpha = full
            default:
                b = .setup
                if let w = from.fadeWith[t] {
                    let x = min(1, w.mixTime / w.mixDuration)
                    alpha = full * max(0, 1 - x)
                } else {
                    alpha = full
                }
            }
            from.totalAlpha += alpha
            if tl.kind == .rotate {
                mixRotation(from, t, skeleton, time, alpha, b, fresh)
            } else {
                Spine.applyTimeline(tl, skeleton, time, alpha, b, out: true)
            }
        }
        from.nextTrackLast = from.trackTime
        return mix
    }

    /**
     * Rotation inside a crossfade. The difference to the keyed angle is taken the
     * short way on the fade's first frame; afterwards the turn keeps its direction
     * even when the short way flips (the difference passing 180), and only re-picks
     * it when the difference passes 0.
     */
    private func mixRotation(_ entry: SpineTrackEntry, _ t: Int, _ skeleton: SpineSkeleton, _ time: Double, _ alpha: Double,
                             _ base: SpineBase, _ fresh: Bool) {
        let tl = entry.animation.timelines[t]
        guard tl.kind == .rotate else { return }
        if fresh { entry.turn[t * 2] = 0 }
        if alpha == 1 {
            Spine.applyTimeline(tl, skeleton, time, 1, base)
            return
        }
        let bone = skeleton.bones[tl.bone]
        guard let keyed = Spine.rotationAt(tl, time) else {
            if base == .setup { bone.rotation = bone.data.rotation }
            return
        }
        let target = bone.data.rotation + keyed
        let from = base == .setup ? bone.data.rotation : bone.rotation
        var diff = target - from
        let total: Double
        if diff == 0 {
            total = entry.turn[t * 2]
        } else {
            diff = Spine.wrapDeg(diff)
            let lastTotal = fresh ? 0 : entry.turn[t * 2]
            let lastDiff = fresh ? diff : entry.turn[t * 2 + 1]
            // Keep turning the way the last frame turned (the first frame turns the short way)...
            var keep = Spine.sign(lastTotal)
            // ...unless the difference passed through 0 (not 180): then the short way again.
            if Spine.sign(lastDiff) != Spine.sign(diff) && abs(lastDiff) <= 90 { keep = 0 }
            var tot = diff
            if keep != 0 && keep != Spine.sign(diff) { tot += 360 * keep }
            total = tot
            entry.turn[t * 2] = total
        }
        entry.turn[t * 2 + 1] = diff
        bone.rotation = Spine.wrapDeg(from + total * alpha)
    }

    /**
     * Gives every timeline of every entry its role, track by track, oldest entry
     * first: the first entry to animate a property blends it from setup, later ones
     * from what is there; a leaving entry holds a property the entry it fades into
     * also animates (so the fade goes A to B, not through setup), unless a still
     * newer fade does not animate it.
     */
    private func assignRoles() {
        rolesDirty = false
        seenPass &+= 1
        if seenPass == 0 {
            for i in seenStamp.indices { seenStamp[i] = 0 }
            seenPass = 1
        }
        var h = 0
        while h < tracks.count {
            defer { h += 1 }
            guard let head = tracks[h] else { continue }
            var length = 0
            var e: SpineTrackEntry? = head
            while let entry = e {
                length += 1
                e = entry.mixingFrom
            }
            // Oldest first (k = 0 is the oldest); a chain is a few entries deep, so each is found by walking.
            var k = 0
            while k < length {
                let en = entryAt(head, length - 1 - k)
                let to: SpineTrackEntry? = k + 1 < length ? entryAt(head, length - 2 - k) : nil
                let ids = en.animation.propertyIds
                var t = 0
                while t < ids.count {
                    defer { t += 1 }
                    let id = ids[t]
                    en.fadeWith[t] = nil
                    // Property ids are kind << 16 + bone or slot index (SpineTimeline.propertyId).
                    let slot = (id >> 16) * propertySpan + (id & 0xFFFF)
                    if seenStamp[slot] == seenPass {
                        en.roles[t] = roleSubsequent
                        continue
                    }
                    seenStamp[slot] = seenPass
                    guard let to, to.animation.propertySet.contains(id) else {
                        en.roles[t] = roleFirst
                        continue
                    }
                    en.roles[t] = roleHold
                    var m = k + 2
                    while m < length {
                        let newer = entryAt(head, length - 1 - m)
                        if newer.animation.propertySet.contains(id) {
                            m += 1
                            continue
                        }
                        if newer.mixDuration > 0 {
                            en.roles[t] = roleHoldFade
                            en.fadeWith[t] = newer
                        }
                        break
                    }
                }
                k += 1
            }
        }
    }

    /// The entry `steps` links down the mixingFrom chain from `head` (0: head itself).
    private func entryAt(_ head: SpineTrackEntry, _ steps: Int) -> SpineTrackEntry {
        var e = head
        var n = steps
        while n > 0, let older = e.mixingFrom {
            e = older
            n -= 1
        }
        return e
    }
}
