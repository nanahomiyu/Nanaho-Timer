package com.allbtimer.overlay

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.PlainTooltip
import androidx.compose.material3.Text
import androidx.compose.material3.TooltipBox
import androidx.compose.material3.TooltipDefaults
import androidx.compose.material3.rememberTooltipState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ThemeSwitch(mode: String, onTheme: (String) -> Unit, showNames: Boolean = false) {
    val modes = listOf(
        ConfigStore.THEME_SYSTEM to stringResource(R.string.theme_system),
        ConfigStore.THEME_LIGHT to stringResource(R.string.theme_light),
        ConfigStore.THEME_DARK to stringResource(R.string.theme_dark),
    )
    val icons = listOf(Icons.Filled.DesktopWindows, Icons.Filled.LightMode, Icons.Filled.DarkMode)
    if (showNames) {
        // The welcome card can supply the width before the first frame.
        // Waiting for onSizeChanged briefly wraps large names one character per line.
        BoxWithConstraints {
            Segmented(modes, mode, onTheme, icons = icons, availableWidthPx = constraints.maxWidth)
        }
        return
    }
    val group = stringResource(R.string.theme_tooltip)
    val selected = modes.indexOfFirst { it.first == mode }
    val keys = radioKeys(selected, modes.size) { onTheme(modes[it].first) }
    // A tooltip box passes no minimum size on, so each cell states its own.
    SegmentTrack(selected, Modifier.width(48.dp * modes.size).semantics { contentDescription = group }) {
        modes.forEachIndexed { index, (value, name) ->
            TooltipBox(
                positionProvider = TooltipDefaults.rememberPlainTooltipPositionProvider(),
                tooltip = { PlainTooltip { Text(name) } },
                state = rememberTooltipState(),
            ) {
                Segment(index == selected, { onTheme(value) }, keys(index).size(48.dp)) { Icon(icons[index], name, Modifier.requiredSize(20.dp)) }
            }
        }
    }
}
