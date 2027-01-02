// The Kotlin that sets the words of a design as a browser does, and that people
// write and choose with. It goes with every screen, beside DesignViews.kt.
import { quoted } from './code.ts'

/** `lang` is the language of the page, by which Android ends lines and chooses among the letters of a font. */
export const lettersFor = (pack: string, lang: string): string => `package ${pack}

import android.content.res.AssetManager
import android.graphics.Typeface
import android.graphics.fonts.Font as FontFile
import android.graphics.fonts.FontFamily as FontFiles
import android.os.Build
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicSecureTextField
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.input.TextFieldDecorator
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusProperties
import androidx.compose.ui.focus.FocusPropertiesModifierNode
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawStyle
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.requireDensity
import androidx.compose.ui.node.requireLayoutCoordinates
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.relocation.BringIntoViewModifierNode
import androidx.compose.ui.relocation.bringIntoView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.collapse
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.expand
import androidx.compose.ui.semantics.hintText
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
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
import androidx.compose.ui.text.style.TextMotion
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.isSpecified
import androidx.compose.ui.unit.offset
import androidx.compose.ui.unit.sp
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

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

  /**
   * How Compose shares out the room that its letters leave in a line. A browser puts them on a whole px, which is
   * not always the middle. In a line that is lower than they are, the share is what they lose below.
   */
  internal fun share(size: Float, line: Float): Float {
    val up = (above * size).roundToInt()
    val down = (below * size).roundToInt()
    val left = line - (above + below) * size
    val top = floor((line - up - down) / 2) + up - above * size
    val share = (if (left < 0) left - top else top) / left
    return if (file != null && share.isFinite()) share.coerceIn(0f, 1f) else 0.5f
  }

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
  // A line that is lower than its font has to be cut to that. Any other keeps what is left above and below.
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
    // Letters stand between two pixels in a browser. Android would move each to a whole one, and lines would end elsewhere.
    textMotion = TextMotion.Animated,
    lineHeightStyle = LineHeightStyle(
      LineHeightStyle.Alignment(face.share(size.value, line.value)),
      if (isLow) LineHeightStyle.Trim.Both else LineHeightStyle.Trim.None,
      if (isLow) LineHeightStyle.Mode.Tight else LineHeightStyle.Mode.Fixed,
    ),
  )
}

/**
 * A browser counts the space after the last letter of a line as well. Android does not from version 15 on. Letters
 * that stand closer than usual would take more room than they do there, and a line that just fits would not.
 */
private fun Modifier.counting(tracking: TextUnit): Modifier =
  if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM || tracking.value == 0f) this
  else layout { words, asked ->
    val last = ceil(-tracking.toPx()).toInt()
    val set = words.measure(asked.offset(horizontal = last))
    layout(asked.constrainWidth(set.width - last), set.height) { set.place(0, 0) }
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
    // One line needs all of its width, also where someone asks for the least.
    (if (straight) modifier.width(IntrinsicSize.Max) else modifier).counting(tracking),
    lettering(face, size, line, ink, tracking, lined, even, italic, align, breaks),
    overflow = if (rows == Int.MAX_VALUE) TextOverflow.Visible else TextOverflow.Ellipsis,
    softWrap = !straight,
    maxLines = rows,
  )
}

/** Some words among others, with what is different about them. Raised ones say their face and their size as well. Those with an \`onClick\` are a link. */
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
  onClick: (() -> Unit)? = null,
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
  if (onClick == null) withStyle(style) { append(text) }
  else withLink(LinkAnnotation.Clickable(text) { onClick() }) { withStyle(style) { append(text) } }
}

// -- What people fill in --

/** The line that somebody writes stays in sight with the edge of the box around it. By itself it would stand on the keyboard, with that edge below. */
private class ShowsItsEdge : Modifier.Node(), BringIntoViewModifierNode, FocusPropertiesModifierNode {
  private fun withEdge(line: Rect): Rect {
    val around = with(requireDensity()) { 16.dp.toPx() }
    return Rect(line.left, max(0f, line.top - around), line.right, min(requireLayoutCoordinates().size.height.toFloat(), line.bottom + around))
  }

  /** While somebody writes. */
  override suspend fun bringIntoView(childCoordinates: LayoutCoordinates, boundsProvider: () -> Rect?) = bringIntoView {
    boundsProvider()?.translate(requireLayoutCoordinates().localPositionOf(childCoordinates, Offset.Zero))?.let(::withEdge)
  }

  /** While the keyboard rises. */
  override fun applyFocusProperties(focusProperties: FocusProperties) {
    val line = focusProperties.focusRect
    if (line !== FocusProperties.UnsetFocusRect) focusProperties.focusRect = withEdge(line)
  }
}

private data object ItsEdge : ModifierNodeElement<ShowsItsEdge>() {
  override fun create() = ShowsItsEdge()
  override fun update(node: ShowsItsEdge) = Unit
}

/**
 * A field to write in. Whoever touches its \`box\` writes there, and the keyboard covers none of that. \`hint\` shows as
 * long as nothing stands in it, \`name\` is what it is called for whoever does not see it, and what somebody writes in a
 * \`secret\` one shows as dots.
 */
@Composable
fun Field(
  state: TextFieldState,
  face: Face,
  size: TextUnit,
  line: TextUnit,
  ink: Color,
  modifier: Modifier = Modifier,
  box: Modifier = Modifier,
  tracking: TextUnit = 0.sp,
  lined: TextDecoration = TextDecoration.None,
  even: Boolean = false,
  italic: Boolean = false,
  hint: String = "",
  hintInk: Color = ink,
  many: Boolean = false,
  secret: Boolean = false,
  enabled: Boolean = true,
  name: String = "",
) {
  // A description would be read in place of what somebody wrote.
  val called = (if (name.isEmpty()) modifier else modifier.semantics { hintText = listOf(name, hint).filter { it.isNotEmpty() }.distinct().joinToString() }).then(ItsEdge)
  val style = lettering(face, size, line, ink, tracking, lined, even, italic)
  val hinted = TextFieldDecorator { field ->
    Box(box, contentAlignment = if (many) Alignment.TopStart else Alignment.CenterStart) {
      if (state.text.isEmpty() && hint.isNotEmpty()) {
        Words(hint, face, size, line, hintInk, Modifier.clearAndSetSemantics {}, tracking, lined, even, italic, straight = !many)
      }
      Box(Modifier.fillMaxWidth(), propagateMinConstraints = true) { field() }
    }
  }
  if (secret) {
    BasicSecureTextField(state, called, enabled, textStyle = style, cursorBrush = SolidColor(ink), decorator = hinted)
  } else {
    BasicTextField(
      state,
      called,
      enabled,
      textStyle = style,
      lineLimits = if (many) TextFieldLineLimits.Default else TextFieldLineLimits.SingleLine,
      cursorBrush = SolidColor(ink),
      decorator = hinted,
    )
  }
}

/** A box to tick, or a \`round\` one of several, as a browser draws them. One that is not \`enabled\` is grey, and shows what is behind it. */
@Composable
fun Tick(isOn: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier, round: Boolean = false, name: String = "", tint: Color = Color(0xFF0075FF), enabled: Boolean = true) {
  val pressed = if (round) Modifier.selectable(isOn, enabled, Role.RadioButton) { onChange(true) } else Modifier.toggleable(isOn, enabled, Role.Checkbox, onValueChange = onChange)
  Box(
    modifier
      .then(pressed)
      .then(if (name.isEmpty()) Modifier else Modifier.semantics { contentDescription = name })
      .defaultMinSize(13.dp, 13.dp)
      .drawBehind {
        val side = size.minDimension
        val line = 1.dp.toPx()
        val ink = if (!enabled) Color(0x4D767676) else if (isOn) tint else Color(0xFF767676)
        fun box(color: Color, inset: Float, style: DrawStyle = Fill) =
          drawRoundRect(color, Offset(inset, inset), Size(side - 2 * inset, side - 2 * inset), CornerRadius(if (round) side / 2 else 2 * line), style)
        translate((size.width - side) / 2, (size.height - side) / 2) {
          box(if (enabled) Color.White else Color(0xADF5F5F5), 0.2f * line)
          if (isOn && !round) {
            box(ink, 0f)
            val hook = Path().apply { moveTo(0.2f * side, 0.5f * side); lineTo(0.4f * side, 0.7f * side); lineTo(0.8f * side, 0.2f * side) }
            drawPath(hook, Color.White, if (enabled) 1f else 0.6f, Stroke(0.16f * side, cap = StrokeCap.Butt, join = StrokeJoin.Miter))
          } else {
            box(ink, line / 2, Stroke(line))
            if (isOn) box(ink, 0.2f * side)
          }
        }
      },
  )
}

/** A press on it opens and closes something. */
fun Modifier.opens(isOpen: Boolean, change: (Boolean) -> Unit): Modifier =
  semantics { if (isOpen) collapse { change(false); true } else expand { change(true); true } }
    .clickable(role = Role.Button) { change(!isOpen) }

/** A part of the screen that its title opens and closes. That is told whether it is open. */
@Composable
fun Folds(
  title: @Composable (isOpen: Boolean) -> Unit,
  modifier: Modifier = Modifier,
  isOpen: Boolean = false,
  gap: Dp = 0.dp,
  content: @Composable ColumnScope.() -> Unit,
) {
  var open by rememberSaveable { mutableStateOf(isOpen) }
  Column(modifier, verticalArrangement = Arrangement.spacedBy(gap)) {
    Box(Modifier.opens(open) { open = it }, propagateMinConstraints = true) { title(open) }
    if (open) content()
  }
}
`
