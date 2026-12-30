// The Kotlin that every screen of a design needs beside what Compose has: words
// as a browser sets them, things that stand freely, and grounds that come again.
// They are plain functions in the package of the design, to be read and changed.
import { quoted } from './code.ts'

/** `lang` is the language of the page, by which Android ends lines and chooses among the letters of a font. `design` names the folder that its fonts and pictures have in the app. */
export const viewsFor = (pack: string, lang: string, design: string): string => `package ${pack}

import android.content.res.AssetManager
import android.graphics.BitmapFactory
import android.graphics.Typeface
import android.graphics.fonts.Font as FontFile
import android.graphics.fonts.FontFamily as FontFiles
import android.os.Build
import android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.LinearGradientShader
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.RadialGradientShader
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.BaselineShift
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.isSpecified
import androidx.compose.ui.unit.offset
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The folder of this design among the files of the app. */
private const val FILES = ${quoted(design)}

// -- Words --

/** The language of the design. */
private val LANGUAGE: LocaleList? = ${lang ? `LocaleList(${quoted(lang)})` : 'null'}

/**
 * One font of the design, or that of the phone where it has no file. \`above\` and \`below\` are how far
 * it reaches from the line that its letters stand on, for a size of one.
 */
class Face(private val file: String?, val weight: Int, val above: Float = 1.17f, val below: Float = 0.29f, private val next: Face? = null) {
  private var made: FontFamily? = null

  /** This one, and for the letters that it does not have another. Before version 10 Android has no such thing, and shows all of them in the other. */
  infix fun or(other: Face): Face = Face(file, weight, above, below, next?.or(other) ?: other)

  @Composable
  @ReadOnlyComposable
  internal fun family(): FontFamily {
    val assets = LocalContext.current.applicationContext.assets
    return made ?: read(assets).also { made = it }
  }

  private fun read(assets: AssetManager): FontFamily = when {
    file == null -> FontFamily.Default
    next == null -> FontFamily(Font("$FILES/fonts/$file", assets, FontWeight(weight)))
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> {
      val files = generateSequence(this) { it.next }.mapNotNull { it.file }.map { FontFiles.Builder(FontFile.Builder(assets, "$FILES/fonts/$it").build()).build() }.toList()
      FontFamily(Typeface.CustomFallbackBuilder(files.first()).apply { for (one in files.drop(1)) addCustomFallback(one) }.build())
    }
    else -> next.read(assets)
  }
}

/** A number that a text shows, without a point where it needs none. */
fun plain(number: Double): String = if (number % 1 == 0.0) number.toLong().toString() else number.toString()

@Composable
@ReadOnlyComposable
private fun lettering(
  face: Face,
  size: TextUnit,
  line: TextUnit,
  ink: Color,
  tracking: TextUnit,
  lined: TextDecoration,
  even: Boolean,
  italic: Boolean,
  align: TextAlign = TextAlign.Start,
  breaks: LineBreak = LineBreak.Simple,
): TextStyle {
  // A line that is lower than its font has to be cut to that. Any other gets half of what is left on each side.
  val isLow = line.value < size.value * (face.above + face.below)
  return TextStyle(
    color = ink,
    fontSize = size,
    fontWeight = FontWeight(face.weight),
    fontStyle = if (italic) FontStyle.Italic else FontStyle.Normal,
    fontFamily = face.family(),
    fontFeatureSettings = if (even) "tnum" else null,
    letterSpacing = tracking,
    localeList = LANGUAGE,
    textDecoration = lined,
    textAlign = align,
    // Android takes the next whole pixel for every line, so many of them together would come out too high.
    lineHeight = with(LocalDensity.current) { (line.roundToPx() - 0.01f).toSp() },
    lineBreak = breaks,
    platformStyle = PlatformTextStyle(includeFontPadding = false),
    lineHeightStyle = LineHeightStyle(
      LineHeightStyle.Alignment.Center,
      if (isLow) LineHeightStyle.Trim.Both else LineHeightStyle.Trim.None,
      if (isLow) LineHeightStyle.Mode.Tight else LineHeightStyle.Mode.Fixed,
    ),
  )
}

/**
 * Words the way the design sets them. \`even\` gives all digits the same width, \`straight\` words never go
 * on in a new line, \`balanced\` lines are about as long as each other, and without \`byWord\` a line can end
 * after any letter of Korean, Chinese or Japanese.
 */
@Composable
fun Words(
  text: CharSequence,
  face: Face,
  size: TextUnit,
  line: TextUnit,
  ink: Color,
  modifier: Modifier = Modifier,
  tracking: TextUnit = 0.sp,
  lined: TextDecoration = TextDecoration.None,
  even: Boolean = false,
  italic: Boolean = false,
  align: TextAlign = TextAlign.Start,
  rows: Int = Int.MAX_VALUE,
  straight: Boolean = false,
  balanced: Boolean = false,
  byWord: Boolean = true,
) {
  val breaks = LineBreak(
    if (balanced) LineBreak.Strategy.Balanced else LineBreak.Strategy.Simple,
    LineBreak.Strictness.Default,
    if (byWord) LineBreak.WordBreak.Phrase else LineBreak.WordBreak.Default,
  )
  BasicText(
    text as? AnnotatedString ?: AnnotatedString(text.toString()),
    modifier,
    lettering(face, size, line, ink, tracking, lined, even, italic, align, breaks),
    overflow = if (rows == Int.MAX_VALUE) TextOverflow.Visible else TextOverflow.Ellipsis,
    softWrap = !straight,
    maxLines = rows,
  )
}

/** Some words among others, with what is different about them. Raised ones say their face and their size as well. */
@Composable
@ReadOnlyComposable
fun AnnotatedString.Builder.append(
  text: String,
  face: Face? = null,
  size: TextUnit = TextUnit.Unspecified,
  ink: Color = Color.Unspecified,
  tracking: TextUnit = TextUnit.Unspecified,
  lined: TextDecoration? = null,
  even: Boolean? = null,
  italic: Boolean? = null,
  ground: Color = Color.Unspecified,
  raised: TextUnit = TextUnit.Unspecified,
) {
  val style = SpanStyle(
    color = ink,
    fontSize = size,
    fontWeight = face?.let { FontWeight(it.weight) },
    fontStyle = italic?.let { if (it) FontStyle.Italic else FontStyle.Normal },
    fontFamily = face?.family(),
    fontFeatureSettings = even?.let { if (it) "tnum" else "" },
    letterSpacing = tracking,
    baselineShift = if (raised.isSpecified) BaselineShift(raised.value / (size.value * (face?.above ?: 1f))) else null,
    background = ground,
    textDecoration = lined,
  )
  withStyle(style) { append(text) }
}

// -- What people fill in --

/** A field to write in. \`hint\` shows as long as nothing stands in it, and \`name\` is what it is called for whoever does not see it. */
@Composable
fun Field(
  state: TextFieldState,
  face: Face,
  size: TextUnit,
  line: TextUnit,
  ink: Color,
  modifier: Modifier = Modifier,
  tracking: TextUnit = 0.sp,
  lined: TextDecoration = TextDecoration.None,
  even: Boolean = false,
  italic: Boolean = false,
  hint: String = "",
  hintInk: Color = ink,
  many: Boolean = false,
  name: String = "",
) {
  BasicTextField(
    state,
    if (name.isEmpty()) modifier else modifier.semantics { contentDescription = name },
    textStyle = lettering(face, size, line, ink, tracking, lined, even, italic),
    lineLimits = if (many) TextFieldLineLimits.Default else TextFieldLineLimits.SingleLine,
    cursorBrush = SolidColor(ink),
    decorator = { field ->
      Box(contentAlignment = if (many) Alignment.TopStart else Alignment.CenterStart) {
        if (state.text.isEmpty() && hint.isNotEmpty()) {
          Words(hint, face, size, line, hintInk, Modifier.clearAndSetSemantics {}, tracking, lined, even, italic, straight = !many)
        }
        Box(Modifier.fillMaxWidth(), propagateMinConstraints = true) { field() }
      }
    },
  )
}

/** A box to tick, or a \`round\` one of several, as a browser draws them. */
@Composable
fun Tick(isOn: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier, round: Boolean = false, name: String = "") {
  val pressed = if (round) Modifier.selectable(isOn, role = Role.RadioButton) { onChange(true) } else Modifier.toggleable(isOn, role = Role.Checkbox, onValueChange = onChange)
  Spacer(
    modifier
      .then(pressed)
      .then(if (name.isEmpty()) Modifier else Modifier.semantics { contentDescription = name })
      .defaultMinSize(13.dp, 13.dp)
      .drawBehind {
        val unit = size.minDimension / 13
        val accent = Color(0xFF0075FF)
        val edge = Color(0xFF767676)
        translate((size.width - 13 * unit) / 2, (size.height - 13 * unit) / 2) {
          val middle = Offset(6.5f * unit, 6.5f * unit)
          when {
            round -> {
              drawCircle(Color.White, 6.5f * unit, middle)
              drawCircle(if (isOn) accent else edge, 6 * unit, middle, style = Stroke(unit))
              if (isOn) drawCircle(accent, 4 * unit, middle)
            }
            isOn -> {
              drawBox(accent, 0f, 13 * unit, 2 * unit)
              val hook = Path().apply { moveTo(2.9f * unit, 6.7f * unit); lineTo(5.4f * unit, 9.2f * unit); lineTo(10.2f * unit, 3.8f * unit) }
              drawPath(hook, Color.White, style = Stroke(1.9f * unit, cap = StrokeCap.Butt, join = StrokeJoin.Miter))
            }
            else -> {
              drawBox(edge, 0f, 13 * unit, 2 * unit)
              drawBox(Color.White, unit, 11 * unit, unit)
            }
          }
        }
      },
  )
}

private fun DrawScope.drawBox(color: Color, from: Float, side: Float, corner: Float) =
  drawRoundRect(color, Offset(from, from), Size(side, side), CornerRadius(corner))

/** A part of the screen that its title opens and closes. */
@Composable
fun Folds(
  title: @Composable () -> Unit,
  modifier: Modifier = Modifier,
  isOpen: Boolean = false,
  gap: Dp = 0.dp,
  content: @Composable ColumnScope.() -> Unit,
) {
  var open by rememberSaveable { mutableStateOf(isOpen) }
  val says = Modifier.semantics { if (open) collapse { open = false; true } else expand { open = true; true } }
  Column(modifier, verticalArrangement = Arrangement.spacedBy(gap)) {
    Box(says.clickable(role = Role.Button) { open = !open }, propagateMinConstraints = true) { title() }
    if (open) content()
  }
}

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
    val placeables = measurables.map { it.measure(room) }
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

/** A picture that gets as narrow as a FlexBox makes it, where it would keep the width of its file at least. */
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
