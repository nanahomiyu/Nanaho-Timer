package com.allbtimer.overlay

import kotlin.math.max
import kotlin.math.min

/**
 * Every platform uses the same preview scale. The close-up is true to
 * size as far as it fits, then keeps growing until it meets its edge at 300 %; the map
 * beside it carries the timer's true share of a landscape screen. All lengths are dp
 * floats, never rounded: sizes are transforms of one layout, so nothing can shake.
 *
 * [stageW] the stage's width; [stageH] its forced height (the pinned strip, a sheet), or
 * null on the page; [faceW] x [faceH] the timer box at 100 % as it is with its milliseconds,
 * whether they show or not (hiding them must not enlarge the digits); [shownW] its width as
 * shown, for the map's bar; [screenW] x [screenH] the display, its longer side first.
 */
internal class PreviewSize(
    stageW: Double, stageH: Double?,
    private val faceW: Double, private val faceH: Double,
    screenW: Double, screenH: Double,
    private val shownW: Double = faceW,
    /** The strip's meter under the map, wrapped as it is. */
    meterH: Double = METER_H,
) {
    /** A short stage: the map beside the close-up, the meter under the map, no label. */
    val strip = stageH != null && stageH < STRIP_BELOW

    val mapW = min(124.0, 56 * screenW / screenH)
    val mapH = mapW * screenH / screenW

    /** The room the close-up may fill. */
    val roomW = max(1.0, if (strip) stageW - mapW - 36 else stageW - 32)
    val height = stageH ?: min(232.0, max(168.0, 88 + 3 * faceH * min(1.0, roomW / (3 * faceW))))
    val roomH = max(1.0, if (strip) height - 16 else height - 88)

    /** The close-up's scale at 300 %, and at 100 % (1 when 125 % would still fit). */
    private val most = min(3.0, min(roomW / faceW, roomH / faceH))
    private val whole = min(1.0, most / 1.25)

    val centreX = if (strip) 12 + roomW / 2 else stageW / 2
    val centreY = if (strip) height / 2 else 12 + roomH / 2
    val mapX = stageW - 12 - mapW
    val mapY = if (strip) max(0.0, (height - (mapH + 4 + meterH)) / 2) else height - 12 - mapH
    val barY = mapY + 0.04 * mapH
    private val share = mapW / screenW

    /** The close-up's scale for a size of [p] (1 = 100 %): strictly growing over the whole range. */
    fun scale(p: Double): Double = if (p <= 1) p * whole else whole + (most - whole) * (p - 1) / 2

    fun barW(p: Double): Double = min(mapW, max(2.0, shownW * p * share))
    fun barH(p: Double): Double = min(0.96 * mapH, max(2.0, faceH * p * share))
    fun barX(p: Double): Double = mapX + (mapW - barW(p)) / 2

    companion object {
        const val STRIP_BELOW = 132.0
        const val METER_H = 14.0
    }
}

/**
 * The full-screen timer's preview: its whole landscape screen as one framed picture with the
 * caption below, on the page and in the strip alike, only smaller. Lengths in dp.
 */
internal class PreviewFrame(stageW: Double, stageH: Double?, screenW: Double, screenH: Double) {
    val strip = stageH != null && stageH < PreviewSize.STRIP_BELOW
    private val top = if (strip) 8.0 else 12.0
    /** Under the picture: the caption's line(s) and their margins. */
    private val foot = if (strip) 24.0 else 50.0
    private val ratio = screenW / screenH
    val height = stageH ?: min(232.0, (stageW - 32) / ratio + top + foot)
    val frameH = max(1.0, min(height - top - foot, (stageW - 32) / ratio))
    val frameW = frameH * ratio
    val x = (stageW - frameW) / 2
    val y = top + (height - top - foot - frameH) / 2
}
