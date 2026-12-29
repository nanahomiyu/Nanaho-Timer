package com.allbtimer.overlay.mascot

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.os.Build
import android.view.View

/**
 * Her figure through the view system (not a GL surface, which would draw over
 * her bubble):
 * one `Canvas.drawVertices` mesh with the figure texture as a bitmap shader,
 * drawn by HWUI on the RenderThread (GPU) on API 29+, which is where the
 * framework accelerates drawVertices; API 26-28 draw it on a software layer.
 * A plain View: transparent over the setup screen, composited with it, and
 * the framework keeps (and on a new surface redraws) her last picture, so a
 * return from the background shows the same picture without stepping her.
 *
 * The canvas reaches [MascotLive.REACH_X] past her box each side and
 * [MascotLive.REACH_TOP] above it; the host sizes and places this view.
 * Main thread only.
 */
@SuppressLint("ViewConstructor")
class MascotCanvasView(context: Context, private val mesh: MascotMesh, texture: Bitmap) : View(context) {
    /** The world rectangle shown (skeleton units, y up): her box plus the reach. */
    var viewX = 0.0
    var viewY = 0.0
    var viewW = 1.0
    var viewH = 1.0

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
        shader = BitmapShader(texture, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
            // Texture coordinates arrive as 0..1: the shader's space is the bitmap scaled to 1 x 1.
            setLocalMatrix(Matrix().apply { setScale(1f / texture.width, 1f / texture.height) })
        }
    }
    private var hasPicture = false

    init {
        texture.setHasMipMap(true)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) setLayerType(LAYER_TYPE_SOFTWARE, null)
    }

    /** The skeleton was posed: rebuild the mesh and redraw. */
    fun show(sk: Skeleton) {
        mesh.build(sk)
        hasPicture = true
        invalidate()
    }

    fun clear() {
        hasPicture = false
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        if (!hasPicture || mesh.indexCount == 0) return
        val sx = (width / viewW).toFloat()
        val sy = (height / viewH).toFloat()
        val save = canvas.save()
        // World (y up) to view pixels (y down).
        canvas.scale(sx, -sy)
        canvas.translate((-viewX).toFloat(), (-(viewY + viewH)).toFloat())
        canvas.drawVertices(
            Canvas.VertexMode.TRIANGLES, mesh.vertexCount * 2, mesh.positions, 0, mesh.uvs, 0,
            mesh.argb, 0, mesh.indices, 0, mesh.indexCount, paint,
        )
        canvas.restoreToCount(save)
    }
}
