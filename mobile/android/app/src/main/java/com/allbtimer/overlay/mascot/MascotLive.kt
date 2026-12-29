package com.allbtimer.overlay.mascot

import android.graphics.Bitmap
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/*
 * Her live picture, without the drawing (port of ui/src/mascot/live/livePainter.ts
 * and the face half of MascotStage.tsx `frame`): her clock on a 60 fps grid, the
 * staged lines' motions (stage.ts: intro, a loop that holds while its line shows, end, idle;
 * nothing else moves her body, no pose of her own), the gaze easing, 30 fps while she only
 * idles, blinks, the speech's face and mouth. Time is
 * injected in milliseconds from a monotonic clock.
 * [shift] moves her grid by the pause, nothing is stepped while paused, and the
 * return carries on from the same picture.
 *
 * One owner thread. Nothing allocates per frame once each face was seen.
 */
class MascotLive(
    private val fig: Figure,
    /** Her box in skeleton units (the manifest view): taps and the gaze use it. */
    private val viewX: Double, private val viewY: Double, private val viewW: Double, private val viewH: Double,
    private val rand: () -> Double = Math::random,
) {
    val actor = FigureActor(fig)

    /** What the renderer shows (read after [frame] returned with [dirty] set). */
    var dirty = true
        private set
    var still = false
        private set
    /** The mouth the last [frame] posed (0: her face's rest mouth). */
    var mouth = 0
        private set

    /** The expression and the eyes (a blink's too) the last [frame] posed. */
    var face = Face.CALM
        private set
    var cheek = false
        private set
    var eyes = Eyes.EYE1
        private set

    private var start = Double.NaN
    private var stepped = 0L
    private var drawnKey = Long.MIN_VALUE
    private val look = Look()
    private var gazeMoves = false
    /** The finger scrolls the page: her gaze goes home at the idle's pace ([lookAway]). */
    private var scrolling = false
    private var talkUntil = Double.NEGATIVE_INFINITY

    /** The pointer in her box (fractions, y down), and when it last moved (ms); NaN: none. */
    private var targetX = Double.NaN
    private var targetY = 0.0
    private var targetAt = 0.0
    private val head = DoubleArray(2)
    private val want = Look()
    private val hitWorld = FloatArray(fig.data.maxSlotVertices * 2)

    /** Blink schedule (ms). */
    internal var blinkAt = Double.NaN
        private set
    private var blinkStart = Double.NEGATIVE_INFINITY
    private var blinkShut = 0.0

    /** Her box's size (px) for the gaze reach. */
    var boxW = 1.0
    var boxH = 1.0

    /**
     * A line stages its record's motion (livePainter stage): null keeps what
     * plays, [StageMotion.Idle] releases it, a gesture is staged at her clock's
     * current grid step, once what is on stage has finished ([FigureActor.waiting] until
     * then). Its loop holds until [release] (the line is over) or until another record
     * stages something.
     */
    fun stage(motion: StageMotion?) {
        if (motion == null) return
        when (motion) {
            StageMotion.Idle -> actor.release()
            is StageMotion.Play -> actor.stage(motion.gesture)
        }
    }

    /** Cuts straight to [motion] on this frame with no waiting intro or end clip (text-only lines & guide steps). */
    fun cut(motion: StageMotion?) {
        when (motion) {
            null, StageMotion.Idle -> actor.cutToIdle()
            is StageMotion.Play -> if (!actor.cut(motion.gesture)) actor.cutToIdle()
        }
        invalidate()
    }

    /** Back to the idle ([FigureActor.release]). */
    fun release() {
        actor.release()
    }

    /** Whatever still plays is over: her calm idle, eyes open and ahead, from the next [frame] on. */
    fun rest() {
        actor.rest()
        targetX = Double.NaN
        gazeMoves = false
        look.dx = 0.0
        look.dy = 0.0
        look.w = 0.0
        talkUntil = Double.NEGATIVE_INFINITY
        blinkStart = Double.NEGATIVE_INFINITY
        blinkAt = Double.NaN
        invalidate()
    }

    /** The finger moved over her box (fractions of the box, y down). */
    fun pointer(fx: Double, fy: Double, nowMs: Double) {
        targetX = fx
        targetY = fy
        targetAt = nowMs
        scrolling = false
    }

    /**
     * The finger scrolls the page, or a window covers it: she stops following it. Her gaze goes home at the idle's
     * 30 fps: her share of a frame must not double while the page moves.
     */
    fun lookAway() {
        targetX = Double.NaN
        scrolling = true
    }

    /** A pause of `ms`: her grid and her schedules move on by it, so the return shows the same picture. */
    fun shift(ms: Double) {
        if (!start.isNaN()) start += ms
        if (!blinkAt.isNaN()) blinkAt += ms
        blinkStart += ms
        if (!targetX.isNaN()) targetAt += ms
    }

    /** Only finger movement changes the gaze target. */
    private fun gazeTarget(nowMs: Double): Look? {
        if (!targetX.isNaN() && nowMs - targetAt > GAZE_IDLE_MS) targetX = Double.NaN
        if (!targetX.isNaN() && actor.headWorld(head)) {
            val hx = (head[0] - viewX) / viewW
            val hy = 1 - (head[1] - viewY) / viewH
            val reach = max(GAZE_REACH_PX, boxH * GAZE_REACH_K)
            want.dx = clamp1(((targetX - hx) * boxW) / reach)
            want.dy = clamp1(((hy - targetY) * boxH) / reach)
            want.w = 1.0
            return want
        }
        return null
    }

    /**
     * Her body moves on to `nowMs` (livePainter advance; [frame] does it too, once): what
     * shows then is known before her line is read. Never with reduced motion.
     */
    fun advance(nowMs: Double) {
        if (start.isNaN()) start = nowMs
        val k = floor((nowMs - start) / FRAME_MS).toLong()
        if (k <= stepped) return
        // A stall longer than MAX_STEPS is skipped, not replayed (her clock moves on).
        for (i in max(stepped, k - MAX_STEPS) until k) {
            step(nowMs)
            // A clip's end is seen only once its picture was applied: each step but the last (posed by
            // [frame]) is applied too, so one inside a long frame is not missed.
            if (i < k - 1 && actor.moving) actor.state.apply(actor.skeleton)
        }
        stepped = k
    }

    /** One 60 fps grid step, matching the desktop actor. */
    private fun step(nowMs: Double) {
        actor.update(STEP_S)
        val w = gazeTarget(nowMs)
        gazeMoves = gazeMoving(w, look)
        val k = min(1.0, STEP_S * 5)
        look.dx += ((w?.dx ?: look.dx) - look.dx) * k
        look.dy += ((w?.dy ?: look.dy) - look.dy) * k
        look.w += ((w?.w ?: 0.0) - look.w) * min(1.0, STEP_S * 3)
    }

    /**
     * Poses her for `nowMs` if the picture changed ([dirty]); returns ms to the
     * next wake, or -1 (nothing moves: reduced motion with no speech).
     *
     * `speech`: the face, cheek and mouth her line shows now (null: none). Her expression and
     * her body change together: while the intro of a line that is over still plays, or one a
     * newer line waits for, its expression stays ([FigureActor.held]).
     */
    fun frame(
        nowMs: Double,
        speechFace: Face?,
        speechCheek: Boolean,
        speechMouth: Int,
        reducedMotion: Boolean,
        restFace: Face? = null,
        restCheek: Boolean = false,
    ): Long {
        if (reducedMotion) {
            if (start.isNaN()) start = nowMs
        } else advance(nowMs)
        if (blinkAt.isNaN()) blinkAt = nowMs + nextBlinkGap(rand) * 1000
        var wait = Double.POSITIVE_INFINITY
        // Her mouth follows the line even when it names no face (an unstaged line talks too).
        val mouth = speechMouth
        this.mouth = mouth
        if (speechFace != null) wait = if (reducedMotion) 100.0 else TALK_WAKE_MS
        if (reducedMotion || !actor.held) {
            // At rest: her calm face, or a guide step's (it holds the whole step; no wake of its own).
            val face = speechFace ?: restFace ?: Face.CALM
            val cheek = if (speechFace != null) speechCheek else restFace != null && restCheek
            if (face != this.face || cheek != this.cheek) {
                this.face = face
                this.cheek = cheek
                // Any change of expression starts the wait afresh (pose.ts Blinker.restart): no blink ever hides it.
                blinkStart = Double.NEGATIVE_INFINITY
                blinkAt = nowMs + nextBlinkGap(rand) * 1000
            }
        }
        var eyes = face.spec.eyes
        if (!reducedMotion) {
            if (nowMs >= blinkAt) {
                blinkStart = nowMs
                blinkShut = nextBlinkShut(rand)
                blinkAt = nowMs + (blinkShut + BLINK_HALF_S + nextBlinkGap(rand)) * 1000
            }
            val phase = blinkPhase((nowMs - blinkStart) / 1000, blinkShut)
            eyes = blinkFace(eyes, phase)
            wait = min(wait, if (phase == 0) blinkAt - nowMs else 25.0)
        }
        this.eyes = eyes
        val k = stepped
        if (mouth != 0) talkUntil = actor.now + 0.2
        // From what plays now, never from a stored end time: a finished nod must not keep 60 fps.
        val lively = actor.moving || (gazeMoves && !scrolling) || actor.now < talkUntil
        val shown = pictureStep(k, lively)
        // The picture: the grid step (or "still"), the face, the eyes, the mouth.
        val key = ((((if (reducedMotion) -1L else shown) * 32 + face.ordinal) * 2 + (if (cheek) 1 else 0)) * 8 + eyes.ordinal) * 4 + mouth
        dirty = key != drawnKey
        still = reducedMotion
        if (dirty) {
            drawnKey = key
            if (reducedMotion) actor.applyStill(face.spec, eyes, mouth, cheek)
            else actor.apply(face.spec, eyes, mouth, look, cheek)
        }
        if (!reducedMotion) {
            val next = if (lively) k + 1 else shown + IDLE_DRAW_EVERY
            wait = min(wait, max(1.0, start + next * FRAME_MS - nowMs))
        }
        return if (wait == Double.POSITIVE_INFINITY) -1 else kotlin.math.ceil(wait).toLong()
    }

    /** Forces the next [frame] to pose and report [dirty] (a new surface, a restored context). */
    fun invalidate() {
        drawnKey = Long.MIN_VALUE
    }

    /** The tap region at box fractions (y down): skeleton units, as the desktop. */
    fun regionAtBox(fx: Double, fy: Double): TapRegion = regionAt(viewX + fx * viewW, viewY + (1 - fy) * viewH)

    /**
     * Exact hit test against the currently posed skeleton and texture alpha at world point
     * `(wx, wy)` (skeleton units, y up). Called only on pointer events (zero work per frame).
     */
    fun hitTestWorld(wx: Double, wy: Double, texture: Bitmap): Boolean {
        val sk = actor.skeleton
        val skA = sk.color.a
        if (skA <= 0.05f) return false
        val texW = texture.width
        val texH = texture.height
        if (texW <= 0 || texH <= 0) return false
        val px = wx.toFloat()
        val py = wy.toFloat()
        val drawOrder = sk.drawOrder
        for (s in drawOrder.size - 1 downTo 0) {
            val slot = drawOrder[s]
            if (!slotVisible(sk, slot)) continue
            val att = slot.attachment ?: continue
            val slotAlpha = (skA * slot.color.a * att.color.a).toFloat()
            if (slotAlpha <= 0.05f) continue
            val n = slotVertices(sk, slot, hitWorld)
            if (n < 3) continue
            // Quick AABB reject before testing triangles.
            var minX = Float.POSITIVE_INFINITY
            var maxX = Float.NEGATIVE_INFINITY
            var minY = Float.POSITIVE_INFINITY
            var maxY = Float.NEGATIVE_INFINITY
            for (i in 0 until n) {
                val vx = hitWorld[i * 2]
                val vy = hitWorld[i * 2 + 1]
                if (vx < minX) minX = vx
                if (vx > maxX) maxX = vx
                if (vy < minY) minY = vy
                if (vy > maxY) maxY = vy
            }
            if (px < minX || px > maxX || py < minY || py > maxY) continue
            val uvs = att.uvs
            if (att.isMesh) {
                val tris = att.triangles
                var k = 0
                while (k + 2 < tris.size) {
                    if (hitTriangle(px, py, tris[k].toInt(), tris[k + 1].toInt(), tris[k + 2].toInt(), uvs, slotAlpha, texture, texW, texH)) {
                        return true
                    }
                    k += 3
                }
            } else if (att.corners.isNotEmpty() && n >= 4) {
                if (hitTriangle(px, py, 0, 1, 2, uvs, slotAlpha, texture, texW, texH) ||
                    hitTriangle(px, py, 2, 3, 0, uvs, slotAlpha, texture, texW, texH)
                ) {
                    return true
                }
            }
        }
        return false
    }

    private fun hitTriangle(
        px: Float,
        py: Float,
        i0: Int,
        i1: Int,
        i2: Int,
        uvs: FloatArray,
        slotAlpha: Float,
        texture: Bitmap,
        texW: Int,
        texH: Int,
    ): Boolean {
        val x0 = hitWorld[i0 * 2]
        val y0 = hitWorld[i0 * 2 + 1]
        val x1 = hitWorld[i1 * 2]
        val y1 = hitWorld[i1 * 2 + 1]
        val x2 = hitWorld[i2 * 2]
        val y2 = hitWorld[i2 * 2 + 1]
        val denom = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
        if (kotlin.math.abs(denom) < 1e-6f) return false
        val b0 = ((y1 - y2) * (px - x2) + (x2 - x1) * (py - y2)) / denom
        if (b0 < -1e-4f || b0 > 1.0001f) return false
        val b1 = ((y2 - y0) * (px - x2) + (x0 - x2) * (py - y2)) / denom
        if (b1 < -1e-4f || b1 > 1.0001f) return false
        val b2 = 1f - b0 - b1
        if (b2 < -1e-4f) return false
        val u = b0 * uvs[i0 * 2] + b1 * uvs[i1 * 2] + b2 * uvs[i2 * 2]
        val v = b0 * uvs[i0 * 2 + 1] + b1 * uvs[i1 * 2 + 1] + b2 * uvs[i2 * 2 + 1]
        val tx = (u * (texW - 1)).roundToInt().coerceIn(0, texW - 1)
        val ty = (v * (texH - 1)).roundToInt().coerceIn(0, texH - 1)
        val alpha = (texture.getPixel(tx, ty) ushr 24) and 0xFF
        return alpha * slotAlpha >= HIT_ALPHA_MIN
    }

    companion object {
        const val GRID_FPS = 60
        const val FRAME_MS = 1000.0 / GRID_FPS
        const val STEP_S = 1.0 / GRID_FPS
        /** Limit catch-up to 0.1 s of animation per update, matching the desktop actor. */
        const val MAX_STEPS = 6L
        const val TALK_WAKE_MS = 1000.0 / 30
        /** She stops following a finger that has not moved for this long. */
        const val GAZE_IDLE_MS = 3000.0
        private const val HIT_ALPHA_MIN = 26f
        const val GAZE_REACH_PX = 320.0
        const val GAZE_REACH_K = 1.2
        /** How far the canvas reaches past her box (fractions of the box: each side, above). */
        const val REACH_X = 0.12
        const val REACH_TOP = 0.03

        private fun clamp1(v: Double) = max(-1.0, min(1.0, v))
    }
}
