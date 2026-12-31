// The Kotlin that every screen of a design needs beside what Compose has: things
// that stand freely, grounds that come again, and pictures. These are plain
// functions in the package of the design, to be read and changed.
import { quoted } from './code.ts'

/** `design` names the folder that its fonts and pictures have in the app. */
export const viewsFor = (pack: string, design: string): string => `package ${pack}

import android.graphics.BitmapFactory
import android.os.Build
import android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.LinearGradientShader
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.RadialGradientShader
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.times
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.isSpecified
import androidx.compose.ui.unit.offset
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The folder of this design among the files of the app. */
internal const val FILES = ${quoted(design)}

// -- Where things stand --

/** How much of all there is something has, and no more than that. */
fun share(done: Number, all: Number): Float = (done.toFloat() / all.toFloat()).coerceIn(0f, 1f)

/** Parts of the box around something: how far it stands from a side of that, or how large it is. */
class Parts(
  val start: Float = 0f,
  val top: Float = 0f,
  val end: Float = 0f,
  val bottom: Float = 0f,
  val width: Float = 0f,
  val height: Float = 0f,
)

/**
 * Something that stands so far from the sides of the box around it, and changes nothing of how large
 * that is. Between two sides it fills the room there. What \`parts\` says is added to that.
 */
@Composable
fun BoxScope.Pinned(
  modifier: Modifier = Modifier,
  start: Dp = Dp.Unspecified,
  top: Dp = Dp.Unspecified,
  end: Dp = Dp.Unspecified,
  bottom: Dp = Dp.Unspecified,
  width: Dp = Dp.Unspecified,
  height: Dp = Dp.Unspecified,
  parts: Parts = Parts(),
  content: @Composable () -> Unit,
) {
  Layout(content, modifier.matchParentSize()) { measurables, constraints ->
    // Whoever asks how large it would like to be hears that it needs nothing.
    if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) return@Layout layout(0, 0) {}
    val across = constraints.maxWidth
    val down = constraints.maxHeight
    fun told(fixed: Dp, part: Float, whole: Int): Int? =
      if (fixed.isSpecified || part != 0f) ((if (fixed.isSpecified) fixed.toPx() else 0f) + part * whole).roundToInt() else null
    val left = told(start, parts.start, across)
    val right = told(end, parts.end, across)
    val above = told(top, parts.top, down)
    val below = told(bottom, parts.bottom, down)
    val wide = told(width, parts.width, across) ?: if (left != null && right != null) across - left - right else null
    val high = told(height, parts.height, down) ?: if (above != null && below != null) down - above - below else null
    // Words end their lines where the box does.
    val room = Constraints(
      minWidth = max(0, wide ?: 0),
      maxWidth = max(0, wide ?: (across - (left ?: 0) - (right ?: 0))),
      minHeight = max(0, high ?: 0),
      maxHeight = if (high == null) Constraints.Infinity else max(0, high),
    )
    val placeables = measurables.map { one ->
      // However little is left beside it, it has room for its longest word.
      val least = if (wide == null) one.minIntrinsicWidth(Constraints.Infinity) else 0
      one.measure(if (least > room.maxWidth) room.copy(maxWidth = least) else room)
    }
    layout(across, down) {
      for (one in placeables) one.placeRelative(left ?: (across - (right ?: 0) - one.width), above ?: (down - (below ?: 0) - one.height))
    }
  }
}

/** As far apart as there is room for, and never closer than this. */
fun between(least: Dp): Arrangement.HorizontalOrVertical =
  object : Arrangement.HorizontalOrVertical by Arrangement.SpaceBetween {
    override val spacing = least
  }

/** Room that it takes beyond its place, which is a margin below zero. */
fun Modifier.closer(start: Dp = 0.dp, top: Dp = 0.dp, end: Dp = 0.dp, bottom: Dp = 0.dp): Modifier = layout { measurable, constraints ->
  val x = start.roundToPx()
  val y = top.roundToPx()
  val across = x + end.roundToPx()
  val down = y + bottom.roundToPx()
  val placeable = measurable.measure(constraints.offset(across, down))
  layout(constraints.constrainWidth(placeable.width - across), constraints.constrainHeight(placeable.height - down)) { placeable.placeRelative(-x, -y) }
}

/** This size, whether there is room for it or not. What has no room sticks out at the end. */
fun Modifier.whole(width: Dp = Dp.Unspecified, height: Dp = Dp.Unspecified): Modifier = layout { measurable, constraints ->
  val across = if (width.isSpecified) width.roundToPx() else null
  val down = if (height.isSpecified) height.roundToPx() else null
  val placeable = measurable.measure(
    Constraints(across ?: constraints.minWidth, across ?: constraints.maxWidth, down ?: constraints.minHeight, down ?: constraints.maxHeight),
  )
  layout(constraints.constrainWidth(placeable.width), constraints.constrainHeight(placeable.height)) { placeable.placeRelative(0, 0) }
}

/** A part of the width that there is, and so much more. */
fun Modifier.partWidth(of: Float, and: Dp = 0.dp): Modifier = layout { measurable, constraints ->
  val across = if (constraints.hasBoundedWidth) max(0, (constraints.maxWidth * of + and.toPx()).roundToInt()) else null
  val placeable = measurable.measure(if (across == null) constraints else constraints.copy(minWidth = across, maxWidth = across))
  layout(constraints.constrainWidth(placeable.width), constraints.constrainHeight(placeable.height)) { placeable.placeRelative(0, 0) }
}

/** A part of the height that there is, and so much more. */
fun Modifier.partHeight(of: Float, and: Dp = 0.dp): Modifier = layout { measurable, constraints ->
  val down = if (constraints.hasBoundedHeight) max(0, (constraints.maxHeight * of + and.toPx()).roundToInt()) else null
  val placeable = measurable.measure(if (down == null) constraints else constraints.copy(minHeight = down, maxHeight = down))
  layout(constraints.constrainWidth(placeable.width), constraints.constrainHeight(placeable.height)) { placeable.placeRelative(0, 0) }
}

/** As wide as it is made, and it asks for no width of its own. A FlexBox keeps a picture as wide as its file, and a Grid makes columns as wide as the words across them. */
fun Modifier.gives(): Modifier = layout { measurable, constraints ->
  val placeable = measurable.measure(constraints)
  layout(if (constraints.hasBoundedWidth) placeable.width else 0, placeable.height) { placeable.placeRelative(0, 0) }
}

/** Turned, larger or smaller, and moved from where it stands. */
fun Modifier.turned(degrees: Float = 0f, scale: Float = 1f, x: Dp = 0.dp, y: Dp = 0.dp, about: TransformOrigin = TransformOrigin.Center): Modifier =
  graphicsLayer {
    rotationZ = degrees
    scaleX = scale
    scaleY = scale
    translationX = x.toPx()
    translationY = y.toPx()
    transformOrigin = about
  }

// -- What things wear --

enum class Side { Top, Right, Bottom, Left }

/** Dashes as long as those of a browser, with a whole one at each end. */
private fun DrawScope.dashes(width: Dp, length: Float): PathEffect {
  val dash = width.toPx() * if (width < 3.dp) 3 else 2
  val gap = width.toPx() * if (width < 3.dp) 2 else 1
  val many = max(2, ((length + gap) / (dash + gap)).roundToInt())
  return PathEffect.dashPathEffect(floatArrayOf(dash, max(1f, (length - many * dash) / (many - 1))))
}

/** A line along one side, under what it holds. */
fun Modifier.edge(side: Side, width: Dp, color: Color, dashed: Boolean = false): Modifier = drawBehind {
  val half = width.toPx() / 2
  val (from, to) = when (side) {
    Side.Top -> Offset(0f, half) to Offset(size.width, half)
    Side.Right -> Offset(size.width - half, 0f) to Offset(size.width - half, size.height)
    Side.Bottom -> Offset(0f, size.height - half) to Offset(size.width, size.height - half)
    Side.Left -> Offset(half, 0f) to Offset(half, size.height)
  }
  drawLine(color, from, to, 2 * half, pathEffect = if (dashed) dashes(width, (to - from).getDistance()) else null)
}

/** The edges of a box with round corners that are not all alike. Where two colours meet, a line from the outer corner through the inner one divides them, as in a browser. */
fun Modifier.edges(shape: Shape, top: Pair<Dp, Color>? = null, right: Pair<Dp, Color>? = null, bottom: Pair<Dp, Color>? = null, left: Pair<Dp, Color>? = null): Modifier = drawBehind {
  val outline = shape.createOutline(size, layoutDirection, this)
  val outer = if (outline is Outline.Rounded) outline.roundRect else RoundRect(0f, 0f, size.width, size.height)
  val lines = listOf(top, right, bottom, left)
  val widths = lines.map { it?.first?.toPx() ?: 0f }
  val (t, r, b, l) = widths
  val corners = listOf(Offset.Zero, Offset(size.width, 0f), Offset(size.width, size.height), Offset(0f, size.height))
  val ways = listOf(Offset(l, t), Offset(-r, t), Offset(-r, -b), Offset(l, -b))
  val radii = listOf(outer.topLeftCornerRadius, outer.topRightCornerRadius, outer.bottomRightCornerRadius, outer.bottomLeftCornerRadius)
  val inner = radii.mapIndexed { i, radius -> CornerRadius(max(0f, radius.x - abs(ways[i].x)), max(0f, radius.y - abs(ways[i].y))) }
  val ring = Path().apply {
    fillType = PathFillType.EvenOdd
    addRoundRect(outer)
    addRoundRect(RoundRect(l, t, max(l, size.width - r), max(t, size.height - b), inner[0], inner[1], inner[2], inner[3]))
  }
  for ((color, sides) in lines.indices.filter { widths[it] > 0 }.groupBy { lines[it]!!.second }) {
    val part = Path()
    for (i in sides) {
      val next = (i + 1) % 4
      val isLevel = i % 2 == 0
      val most = (if (isLevel) size.width else size.height) / max(widths[(i + 3) % 4] + widths[next], 0.01f)
      // It goes as far in as the curve of its corner does.
      fun far(corner: Int) = min(most, max(1f, (if (isLevel) radii[corner].y else radii[corner].x) / widths[i]))
      val around = listOf(corners[i] - ways[i], corners[i] + ways[i] * far(i), corners[next] + ways[next] * far(next), corners[next] - ways[next])
      around.forEachIndexed { at, (x, y) -> if (at == 0) part.moveTo(x, y) else part.lineTo(x, y) }
      part.close()
    }
    clipPath(part) { drawPath(ring, color) }
  }
}

/** A line all around that lies under what stands on it, where the border of Compose lies over that. */
fun Modifier.line(width: Dp, color: Color, shape: Shape = RectangleShape, dashed: Boolean = false): Modifier = drawBehind {
  val around = Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@drawBehind)) }
  clipPath(around) { drawPath(around, color, style = Stroke(2 * width.toPx(), pathEffect = if (dashed) dashes(width, size.width) else null)) }
}

/** The shadow of CSS: \`blur\` is what it says there. */
@Composable
@ReadOnlyComposable
fun shade(color: Color, blur: Dp, x: Dp = 0.dp, y: Dp = 0.dp, spread: Dp = 0.dp): Shadow =
  // Android blurs by 0.577 of a radius and half a pixel, and a browser by half of its own.
  Shadow(with(LocalDensity.current) { max(0f, (blur.toPx() / 2 - 0.5f) / 0.57735f).toDp() }, color, spread, DpOffset(x, y))

/** Colours along an angle, up at 0 and to the right at 90. With \`every\` they begin again after that. */
@Composable
@ReadOnlyComposable
fun slope(angle: Float, vararg stops: Pair<Float, Color>, every: Dp = Dp.Unspecified): Brush =
  Slope(angle, stops.toList(), if (every.isSpecified) with(LocalDensity.current) { every.toPx() } else 0f)

private data class Slope(val angle: Float, val stops: List<Pair<Float, Color>>, val every: Float) : ShaderBrush() {
  override fun createShader(size: Size): Shader {
    val turn = angle * PI.toFloat() / 180
    val way = Offset(sin(turn), -cos(turn))
    val length = abs(size.width * way.x) + abs(size.height * way.y)
    val from = Offset(size.width / 2, size.height / 2) - way * (length / 2)
    return LinearGradientShader(from, from + way * (if (every > 0) every else length), stops.map { it.second }, stops.map { it.first }, if (every > 0) TileMode.Repeated else TileMode.Clamp)
  }
}

/** Colours outwards from a point, which is told as parts of the width and of the height, to the farthest corner. */
fun glow(x: Float, y: Float, vararg stops: Pair<Float, Color>, circle: Boolean = false): Brush = Glow(x, y, stops.toList(), circle)

private data class Glow(val x: Float, val y: Float, val stops: List<Pair<Float, Color>>, val circle: Boolean) : ShaderBrush() {
  override fun createShader(size: Size): Shader {
    val centre = Offset(size.width * x, size.height * y)
    val across = max(centre.x, size.width - centre.x)
    val down = max(centre.y, size.height - centre.y)
    val radius = max(0.01f, if (circle) hypot(across, down) else across * sqrt(2f))
    val shader = RadialGradientShader(centre, radius, stops.map { it.second }, stops.map { it.first })
    if (!circle && across > 0) shader.setLocalMatrix(android.graphics.Matrix().apply { setScale(1f, down / across, centre.x, centre.y) })
    return shader
  }
}

private fun DrawScope.within(shape: Shape, draw: DrawScope.() -> Unit) =
  clipPath(Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@within)) }) { draw() }

/** A picture as the ground of something. */
fun Modifier.ground(picture: Painter, scale: ContentScale = ContentScale.Crop, shape: Shape = RectangleShape): Modifier = drawBehind {
  val own = picture.intrinsicSize.takeIf { it.isSpecified } ?: size
  val seen = own * scale.computeScaleFactor(own, size)
  within(shape) { translate((size.width - seen.width) / 2, (size.height - seen.height) / 2) { with(picture) { draw(seen) } } }
}

/**
 * A picture or some colours again and again as a ground. One of them is so large, or such a part of the
 * whole (\`wide\`, \`high\`), or else as large as the picture is. They come again to the right with \`across\`
 * and downwards with \`down\`.
 */
fun Modifier.tiles(
  picture: Painter,
  width: Dp = Dp.Unspecified,
  height: Dp = Dp.Unspecified,
  wide: Float = 0f,
  high: Float = 0f,
  x: Dp = 0.dp,
  y: Dp = 0.dp,
  across: Boolean = true,
  down: Boolean = true,
  shape: Shape = RectangleShape,
): Modifier = drawBehind {
  val own = picture.intrinsicSize.takeIf { it.isSpecified } ?: size
  within(shape) { tiled(sized(width, wide, size.width, own.width), sized(height, high, size.height, own.height), x.toPx(), y.toPx(), across, down) { with(picture) { draw(size) } } }
}

fun Modifier.tiles(
  brush: Brush,
  width: Dp = Dp.Unspecified,
  height: Dp = Dp.Unspecified,
  wide: Float = 0f,
  high: Float = 0f,
  x: Dp = 0.dp,
  y: Dp = 0.dp,
  across: Boolean = true,
  down: Boolean = true,
  shape: Shape = RectangleShape,
): Modifier = drawBehind {
  within(shape) { tiled(sized(width, wide, size.width, size.width), sized(height, high, size.height, size.height), x.toPx(), y.toPx(), across, down) { drawRect(brush) } }
}

private fun DrawScope.sized(fixed: Dp, part: Float, whole: Float, own: Float): Float = if (fixed.isSpecified) fixed.toPx() else if (part > 0) part * whole else own

private fun DrawScope.tiled(width: Float, height: Float, x: Float, y: Float, across: Boolean, down: Boolean, one: DrawScope.() -> Unit) {
  if (width < 0.5f || height < 0.5f) return
  val whole = size
  // The first of them begins at or before the edge.
  val left = if (across) x - ceil(x / width) * width else x
  val top = if (down) y - ceil(y / height) * height else y
  val columns = if (across) ceil((whole.width - left) / width).toInt() else 1
  val rows = if (down) ceil((whole.height - top) / height).toInt() else 1
  for (i in 0 until columns) for (j in 0 until rows) {
    val from = Offset(left + i * width, top + j * height)
    // A gradient goes from one end of what is drawn on to the other, so that has to be as large as one piece.
    inset(from.x, from.y, whole.width - from.x - width, whole.height - from.y - height) { one() }
  }
}

// -- Pictures --

/** A picture of this design. How large it is is known at once, and the rest is read while nobody waits for it. */
@Composable
fun picture(file: String): Painter {
  val assets = LocalContext.current.applicationContext.assets
  val density = LocalDensity.current.density
  val size = remember(file, density) {
    val only = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    assets.open("$FILES/pictures/$file").use { BitmapFactory.decodeStream(it, null, only) }
    Size(only.outWidth * density, only.outHeight * density)
  }
  val bitmap by produceState<ImageBitmap?>(null, file) {
    value = withContext(Dispatchers.IO) { assets.open("$FILES/pictures/$file").use { BitmapFactory.decodeStream(it) }?.asImageBitmap() }
  }
  return remember(bitmap, size) { Picture(bitmap, size) }
}

private class Picture(private val bitmap: ImageBitmap?, override val intrinsicSize: Size) : Painter() {
  override fun DrawScope.onDraw() {
    if (bitmap != null) drawImage(bitmap, dstSize = IntSize(size.width.roundToInt(), size.height.roundToInt()))
  }
}

/** The clock and the signs beside it can be read on the ground of this screen, whether the phone is set to dark or not. */
@Composable
fun BarsOn(isDark: Boolean) {
  val view = LocalView.current
  SideEffect {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      view.windowInsetsController?.setSystemBarsAppearance(if (isDark) 0 else APPEARANCE_LIGHT_STATUS_BARS, APPEARANCE_LIGHT_STATUS_BARS)
    }
  }
}
`
