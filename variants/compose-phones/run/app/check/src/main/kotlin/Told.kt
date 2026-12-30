package design.check

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot

/** Where every view lies, in pixels from the top left of the screen. */
object Told { val boxes = HashMap<String, FloatArray>() }

fun Modifier.told(mark: String): Modifier = onGloballyPositioned { at ->
    val from = at.positionInRoot()
    Told.boxes[mark] = floatArrayOf(from.x, from.y, at.size.width.toFloat(), at.size.height.toFloat())
}
