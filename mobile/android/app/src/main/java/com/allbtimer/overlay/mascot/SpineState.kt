package com.allbtimer.overlay.mascot

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/*
 * Tracks and crossfades follow `packages/shared/src/mascot/spine/state.ts`.
 * Use doubles for times and weights and preserve the order of operations
 * so that poses agree across platforms.
 */

/** Per-timeline role of an entry inside a crossfade chain. */
private const val FIRST = 0 // the first entry to animate this property: blends from setup
private const val SUBSEQUENT = 1 // a lower track or an older entry animates it: blends from current
private const val HOLD = 2 // leaving, and the entry it fades into animates it too: applies fully
private const val HOLD_FADE = 3 // as HOLD, fading with a newer crossfade that does not animate it

/** Maps a crossfade's linear progress 0..1 to its weight 0..1. */
typealias MixEase = (Double) -> Double

class AnimationStateData(val skeletonData: SkeletonData) {
    var defaultMix = 0.0
    /** Easing given to every new entry's crossfade (null: linear). */
    var mixEase: MixEase? = null
    private val mixes = HashMap<String, Double>()

    fun setMix(from: String, to: String, duration: Double) {
        mixes["$from\u0000$to"] = duration
    }

    fun getMix(from: Animation, to: Animation): Double = mixes["${from.name}\u0000${to.name}"] ?: defaultMix
}

class TrackEntry(val animation: Animation, val trackIndex: Int, var loop: Boolean) {
    /** Seconds before this entry starts (queued entries count down). */
    var delay = 0.0
    /** Seconds this entry has played (times its timeScale). */
    var trackTime = 0.0
    /** Track time at the last apply (-1: never applied). */
    var trackLast = -1.0
    var nextTrackLast = -1.0
    var timeScale = 1.0
    var alpha = 1.0
    var mixDuration = 0.0
    var mixTime = 0.0
    var mixEase: MixEase? = null
    /** How far the crossfade this entry interrupted had got (its older entries keep that share). */
    var interruptAlpha = 1.0
    /** Sum of the weights this entry applied with while leaving (0: it no longer shows). */
    var totalAlpha = 0.0
    var mixingFrom: TrackEntry? = null
    var next: TrackEntry? = null
    var attachmentThreshold = 0.0
    var drawOrderThreshold = 0.0
    internal val roles = IntArray(animation.timelines.size)
    internal val fadeWith = arrayOfNulls<TrackEntry>(animation.timelines.size)
    /** Per rotate timeline: the direction memory of a rotation crossfade (total, last difference). */
    internal val turn = DoubleArray(animation.timelines.size * 2)
    internal var turnFresh = true

    /** The animation time this entry shows now. */
    fun animationTime(): Double {
        val duration = animation.duration
        if (loop) return if (duration == 0.0) 0.0 else trackTime % duration
        return min(trackTime, duration)
    }
}

class AnimationState(val data: AnimationStateData) {
    val tracks = ArrayList<TrackEntry?>()
    private var rolesDirty = false

    fun getCurrent(track: Int): TrackEntry? = tracks.getOrNull(track)

    private fun find(name: String): Animation =
        data.skeletonData.animations[name] ?: throw IllegalArgumentException("spine: no animation \"$name\"")

    /** Plays `name` now on `track`, crossfading from whatever plays there. */
    fun setAnimation(track: Int, name: String, loop: Boolean): TrackEntry {
        val current = getCurrent(track)
        current?.next = null
        val entry = entry(find(name), track, loop, current)
        setCurrent(track, entry)
        return entry
    }

    /** Queues `name` after the last entry of `track` (delay <= 0: see state.ts). */
    fun addAnimation(track: Int, name: String, loop: Boolean, delay0: Double = 0.0): TrackEntry {
        var last = getCurrent(track)
        while (last?.next != null) last = last.next
        val animation = find(name)
        val entry = entry(animation, track, loop, last)
        var delay = delay0
        if (last == null) {
            setCurrent(track, entry)
        } else {
            last.next = entry
            if (delay <= 0) {
                val duration = last.animation.duration
                delay = if (duration != 0.0) delay + duration - data.getMix(last.animation, animation) else 0.0
            }
        }
        entry.delay = delay
        return entry
    }

    /** Drops what is queued after [entry] (Spine's clearNext). */
    fun clearNext(entry: TrackEntry) {
        entry.next = null
    }

    private fun entry(animation: Animation, track: Int, loop: Boolean, last: TrackEntry?): TrackEntry {
        val e = TrackEntry(animation, track, loop)
        e.mixDuration = if (last != null) data.getMix(last.animation, animation) else 0.0
        e.mixEase = data.mixEase
        return e
    }

    private fun setCurrent(track: Int, entry: TrackEntry) {
        while (tracks.size <= track) tracks.add(null)
        val from = tracks[track]
        tracks[track] = entry
        if (from != null) {
            entry.mixingFrom = from
            entry.mixTime = 0.0
            if (from.mixingFrom != null && from.mixDuration > 0) entry.interruptAlpha *= min(1.0, from.mixTime / from.mixDuration)
            from.turnFresh = true
        }
        rolesDirty = true
    }

    /** Advances every track by `delta` seconds. */
    fun update(delta: Double) {
        for (i in tracks.indices) {
            val current = tracks[i] ?: continue
            current.trackLast = current.nextTrackLast
            var step = delta * current.timeScale
            if (current.delay > 0) {
                current.delay -= step
                if (current.delay > 0) continue
                step = -current.delay
                current.delay = 0.0
            }
            val next = current.next
            if (next != null) {
                val late = current.trackLast - next.delay
                if (late >= 0) {
                    next.delay = 0.0
                    next.trackTime = late + delta * next.timeScale
                    current.trackTime += step
                    setCurrent(i, next)
                    var e: TrackEntry? = next
                    while (e?.mixingFrom != null) {
                        e.mixTime += step
                        e = e.mixingFrom
                    }
                    continue
                }
            }
            if (current.mixingFrom != null && advanceFades(current, delta)) {
                current.mixingFrom = null
                rolesDirty = true
            }
            current.trackTime += step
        }
    }

    private fun advanceFades(to: TrackEntry, delta: Double): Boolean {
        val from = to.mixingFrom ?: return true
        val finished = advanceFades(from, delta)
        from.trackLast = from.nextTrackLast
        if (to.mixTime > 0 && (to.mixTime >= to.mixDuration || to.timeScale == 0.0)) {
            if (from.totalAlpha == 0.0 || to.mixDuration == 0.0) {
                to.mixingFrom = from.mixingFrom
                to.interruptAlpha = from.interruptAlpha
                rolesDirty = true
            }
            return finished
        }
        from.trackTime += delta * from.timeScale
        to.mixTime += delta * to.timeScale
        return false
    }

    /** Poses `sk` from every track (bones and slots; call updateWorldTransform after). */
    fun apply(sk: Skeleton) {
        if (rolesDirty) assignRoles()
        for (i in tracks.indices) {
            val current = tracks[i] ?: continue
            if (current.delay > 0) continue
            val base = if (i == 0) Base.CURRENT else Base.LAYERED
            var mix = current.alpha
            if (current.mixingFrom != null) mix *= applyLeaving(current, sk, base)
            val time = current.animationTime()
            val timelines = current.animation.timelines
            if (mix == 1.0) {
                for (tl in timelines) applyTimeline(tl, sk, time, 1.0, Base.SETUP)
            } else {
                val fresh = current.turnFresh
                current.turnFresh = false
                for (t in timelines.indices) {
                    val tl = timelines[t]
                    val b = if (current.roles[t] == FIRST) Base.SETUP else base
                    if (tl is RotateTimeline) mixRotation(current, t, sk, time, mix, b, fresh)
                    else applyTimeline(tl, sk, time, mix, b)
                }
            }
            current.nextTrackLast = current.trackTime
        }
    }

    /** Applies the entries `to` is fading in from (oldest first); returns `to`'s crossfade fraction. */
    private fun applyLeaving(to: TrackEntry, sk: Skeleton, base0: Base): Double {
        val from = to.mixingFrom!!
        if (from.mixingFrom != null) applyLeaving(from, sk, base0)
        var base = base0
        var mix: Double
        if (to.mixDuration == 0.0) {
            mix = 1.0
            base = Base.SETUP
        } else {
            mix = min(1.0, to.mixTime / to.mixDuration)
            to.mixEase?.let { mix = it(mix) }
        }
        val attachments = mix < from.attachmentThreshold
        val drawOrder = mix < from.drawOrderThreshold
        val time = from.animationTime()
        val timelines = from.animation.timelines
        val full = from.alpha * to.interruptAlpha
        val fading = full * (1 - mix)
        val fresh = from.turnFresh
        from.turnFresh = false
        from.totalAlpha = 0.0
        for (t in timelines.indices) {
            val tl = timelines[t]
            val b: Base
            val alpha: Double
            when (from.roles[t]) {
                SUBSEQUENT -> {
                    if (!attachments && tl is AttachmentTimeline) continue
                    if (!drawOrder && tl is DrawOrderTimeline) continue
                    b = base
                    alpha = fading
                }
                FIRST -> {
                    b = Base.SETUP
                    alpha = fading
                }
                HOLD -> {
                    b = Base.SETUP
                    alpha = full
                }
                else -> {
                    val w = from.fadeWith[t]!!
                    val x = min(1.0, w.mixTime / w.mixDuration)
                    b = Base.SETUP
                    alpha = full * max(0.0, 1 - (w.mixEase?.invoke(x) ?: x))
                }
            }
            from.totalAlpha += alpha
            if (tl is RotateTimeline) mixRotation(from, t, sk, time, alpha, b, fresh)
            else applyTimeline(tl, sk, time, alpha, b, true)
        }
        from.nextTrackLast = from.trackTime
        return mix
    }

    /** Rotation inside a crossfade (state.ts mixRotation: keeps the turn's direction). */
    private fun mixRotation(entry: TrackEntry, t: Int, sk: Skeleton, time: Double, alpha: Double, base: Base, fresh: Boolean) {
        val tl = entry.animation.timelines[t] as? RotateTimeline ?: return
        val mem = entry.turn
        if (fresh) mem[t * 2] = 0.0
        if (alpha == 1.0) {
            applyTimeline(tl, sk, time, 1.0, base)
            return
        }
        val bone = sk.bones[tl.bone]
        val keyed = rotationAt(tl, time)
        if (keyed.isNaN()) {
            if (base == Base.SETUP) bone.rotation = bone.data.rotation
            return
        }
        val target = bone.data.rotation + keyed
        val from = if (base == Base.SETUP) bone.data.rotation else bone.rotation
        var diff = target - from
        val total: Double
        if (diff == 0.0) {
            total = mem[t * 2]
        } else {
            diff = wrapDeg(diff)
            val lastTotal = if (fresh) 0.0 else mem[t * 2]
            val lastDiff = if (fresh) diff else mem[t * 2 + 1]
            var keep = signOf(lastTotal)
            if (signOf(lastDiff) != signOf(diff) && abs(lastDiff) <= 90) keep = 0.0
            var tot = diff
            if (keep != 0.0 && keep != signOf(diff)) tot += 360 * keep
            total = tot
            mem[t * 2] = total
        }
        mem[t * 2 + 1] = diff
        bone.rotation = wrapDeg(from + total * alpha)
    }

    private fun assignRoles() {
        rolesDirty = false
        val seen = HashSet<Int>()
        for (head in tracks) {
            if (head == null) continue
            val chain = ArrayList<TrackEntry>()
            var e: TrackEntry? = head
            while (e != null) {
                chain.add(0, e)
                e = e.mixingFrom
            }
            for (k in chain.indices) {
                val en = chain[k]
                val to = chain.getOrNull(k + 1)
                val ids = en.animation.propertyIds
                for (t in ids.indices) {
                    val id = ids[t]
                    en.fadeWith[t] = null
                    if (!seen.add(id)) {
                        en.roles[t] = SUBSEQUENT
                        continue
                    }
                    if (to == null || id !in to.animation.propertySet) {
                        en.roles[t] = FIRST
                        continue
                    }
                    en.roles[t] = HOLD
                    for (m in k + 2 until chain.size) {
                        val newer = chain[m]
                        if (id in newer.animation.propertySet) continue
                        if (newer.mixDuration > 0) {
                            en.roles[t] = HOLD_FADE
                            en.fadeWith[t] = newer
                        }
                        break
                    }
                }
            }
        }
    }
}
