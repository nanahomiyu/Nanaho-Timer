package com.allbtimer.overlay.mascot

import kotlin.math.roundToInt

/**
 * Her posed skeleton as one triangle mesh (the TS SpineRenderer's buffers):
 * world positions (skeleton units, y up), texture uvs 0..1, a premultiplied
 * colour per vertex (ARGB for Canvas.drawVertices) and 16-bit
 * indices, in draw order. Buffers are sized once from the figure; [build]
 * allocates nothing.
 */
class MascotMesh(data: SkeletonData) {
    val positions = FloatArray(data.totalVertices * 2)
    val uvs = FloatArray(data.totalVertices * 2)
    /** Canvas.drawVertices colours (ARGB, not premultiplied: Skia premultiplies). */
    val argb = IntArray(data.totalVertices)
    val indices = ShortArray(data.totalIndices)
    var vertexCount = 0
        private set
    var indexCount = 0
        private set
    private val world = FloatArray(data.maxSlotVertices * 2)

    fun build(sk: Skeleton) {
        var v = 0
        var ix = 0
        val skc = sk.color
        for (slot in sk.drawOrder) {
            if (!slotVisible(sk, slot)) continue
            val att = slot.attachment ?: continue
            val n = slotVertices(sk, slot, world)
            val a = skc.a * slot.color.a * att.color.a
            val r = skc.r * slot.color.r * att.color.r
            val g = skc.g * slot.color.g * att.color.g
            val b = skc.b * slot.color.b * att.color.b
            val argb = ((a * 255).roundToInt() shl 24) or ((r * 255).roundToInt() shl 16) or ((g * 255).roundToInt() shl 8) or (b * 255).roundToInt()
            val u = att.uvs
            for (i in 0 until n) {
                positions[(v + i) * 2] = world[i * 2]
                positions[(v + i) * 2 + 1] = world[i * 2 + 1]
                uvs[(v + i) * 2] = u[i * 2]
                uvs[(v + i) * 2 + 1] = u[i * 2 + 1]
                this.argb[v + i] = argb
            }
            if (att.isMesh) {
                val t = att.triangles
                for (k in t.indices) indices[ix + k] = (v + t[k]).toShort()
                ix += t.size
            } else if (att.corners.isNotEmpty()) {
                for (k in QUAD.indices) indices[ix + k] = (v + QUAD[k]).toShort()
                ix += QUAD.size
            }
            v += n
        }
        vertexCount = v
        indexCount = ix
    }

    private companion object {
        val QUAD = shortArrayOf(0, 1, 2, 2, 3, 0)
    }
}
