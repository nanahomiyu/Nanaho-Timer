package com.allbtimer.overlay.wizard

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/*
 * The wizard's mark (the desktop ui/src/components/BindRune.tsx): three strands
 * on a 24-unit box, each drawn as glow, body and core. Below 24 px the strokes
 * thicken and the glow stays unblurred at half strength, so the mark holds at
 * button size.
 */

private class Strand(val path: Path, val glow: Color, val body: Color, val core: Color)

private val STRANDS by lazy {
    listOf(
        Strand(parse("M4 22.3V1.4l8.08 5.15M20.15 11.7V1.4L4 11.7"), Color(0xFFB136B5), Color(0xFFE04CE2), Color(0xFFFF82FF)),
        Strand(parse("M4 22.3l16.15-10.6"), Color(0xFF047CB9), Color(0xFF01C6F1), Color(0xFF00E6FC)),
        Strand(parse("M12.08 6.55l8.07 5.15v10.6"), Color(0xFF6C65AB), Color(0xFFDEEEFB), Color(0xFFFDFFFE)),
    )
}

private fun parse(d: String): Path = PathParser().parsePathString(d).toPath()

@Composable
fun BindRune(size: Dp = 20.dp, modifier: Modifier = Modifier) {
    Canvas(modifier.size(size)) {
        val small = size < 24.dp
        val glowW = if (small) 2.7f else 1.7f
        val glowA = if (small) 0.5f else 0.8f
        val bodyW = if (small) 1.75f else 1.0f
        val coreW = if (small) 0.85f else 0.48f
        val k = this.size.minDimension / 24f
        scale(k, k, pivot = androidx.compose.ui.geometry.Offset.Zero) {
            fun line(w: Float) = Stroke(width = w, cap = StrokeCap.Round, join = StrokeJoin.Round)
            for (s in STRANDS) drawPath(s.path, s.glow, alpha = glowA, style = line(glowW))
            for (s in STRANDS) drawPath(s.path, s.body, style = line(bodyW))
            for (s in STRANDS) drawPath(s.path, s.core, style = line(coreW))
        }
    }
}
