package design.check

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot

/** Where every view lies, in pixels from the top left of the screen, and which of its sides nobody sees the end of: 1 across, 2 down, 3 both. */
object Told { val boxes = HashMap<String, FloatArray>(); val unseen = HashMap<String, Int>() }

fun Modifier.told(mark: String, wide: Boolean = true, high: Boolean = true): Modifier = onGloballyPositioned { at ->
    val from = at.positionInRoot()
    Told.unseen[mark] = (if (wide) 0 else 1) + (if (high) 0 else 2)
    Told.boxes[mark] = floatArrayOf(from.x, from.y, at.size.width.toFloat(), at.size.height.toFloat())
}
