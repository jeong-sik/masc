// Pieces of Kotlin.
import { camel, type Code, indented, number, typeFor, UNSEEN } from '../code.ts'

const HEX = 16
export const quoted = (text: string): string => `"${text.replace(/[\\"$]/g, sign => `\\${sign}`).replaceAll('\n', '\\n').replace(UNSEEN, sign => [...Array(sign.length).keys()].map(i => `\\u${sign.charCodeAt(i).toString(HEX).toUpperCase().padStart(4, '0')}`).join(''))}"`
const NAME = /^[\p{L}_][\p{L}\p{N}_]*$/u, GOES_ON = /^[\p{L}\p{N}_]/u
/** A string that has something else put into it. A name ends where no letter follows it. */
export const templated = (pieces: readonly (string | { readonly is: string })[]): string => `"${pieces.map((piece, i) => {
  if (typeof piece === 'string') return quoted(piece).slice(1, -1)
  const next = pieces[i + 1]
  return NAME.test(piece.is) && !(typeof next === 'string' && GOES_ON.test(next)) ? `$${piece.is}` : `\${${piece.is}}`
}).join('')}"`
/** A number that stands before a unit has to be in brackets where it is less than nothing. */
const before = (unit: string) => (n: number): string => { const said = number(n); return `${said.startsWith('-') ? `(${said})` : said}.${unit}` }
export const dp = before('dp'), sp = before('sp')

/** What is done to something, from the outside in: `.padding(8.dp)`. */
export type Links = readonly string[]
/** A modifier with its links, or what else an argument can be over several lines. `takes` is what that is given by whoever calls it. */
export type Given = string | false | undefined | { readonly name: string; readonly on: string; readonly links: Links } | { readonly head: string; readonly takes?: string; readonly held: Code }
export const worn = (links: Links, on = 'Modifier', name = 'modifier'): Given => (links.length || on !== 'Modifier' ? { name, on, links } : undefined)
/** The longest line that is written where it can as well be several. */
const WIDE = 116
const begun = ({ head, takes }: { readonly head: string; readonly takes?: string }): string => `${head} {${takes ? ` ${takes} ->` : ''}`
const short = (one: Exclude<Given, false | undefined>): string => (typeof one === 'string' ? one : 'links' in one ? `${one.name ? `${one.name} = ` : ''}${one.on}${one.links.join('')}` : `${begun(one)} ${one.held.join('; ')} }`)
const long = (one: Exclude<Given, false | undefined>): string[] => {
  const line = short(one)
  if (typeof one === 'string' || (line.length <= WIDE && !('head' in one && one.held.length > 1))) return [`${line},`]
  return 'links' in one ? [`${one.name ? `${one.name} = ` : ''}${one.on}`, ...indented(one.links.map((link, i) => (i < one.links.length - 1 ? link : `${link},`)))] : [begun(one), ...indented(one.held), '},']
}
/** `Row(Modifier.padding(8.dp), …) { … }`, with a line for each of what it is given where one is not enough. */
export function made(name: string, given: readonly Given[], held?: Code): string[] {
  const all = given.filter(one => one !== false && one !== undefined), line = `${name}${all.length || !held ? `(${all.map(short).join(', ')})` : ''}`
  const isShort = line.length <= WIDE && !all.some(one => typeof one !== 'string' && 'head' in one && one.held.length > 1), head = isShort ? [line] : [`${name}(`, ...indented(all.flatMap(long)), ')']
  if (!held) return head
  return held.length ? [...head.slice(0, -1), `${head.at(-1)} {`, ...indented(held), '}'] : [...head.slice(0, -1), `${head.at(-1)} {}`]
}

/** The text of a file. Kotlin steps in by four. */
export const written = (code: Code): string => `${code.join('\n').replace(/^ +/gm, room => ' '.repeat(4 * Math.floor(room.length / 2) + room.length % 2))}\n`

/** Every name that the code of a screen uses, by where it comes from. */
const FROM: Readonly<Record<string, string>> = {
  'androidx.compose.foundation': 'Image background border clickable horizontalScroll rememberScrollState verticalScroll',
  'androidx.compose.foundation.layout': 'Arrangement Box BoxScope Column ColumnScope FlexAlignItems FlexAlignSelf FlexBox FlexBoxScope FlexDirection FlexJustifyContent FlexWrap Grid GridScope GridTrackSize IntrinsicSize Row RowScope Spacer WindowInsets aspectRatio displayCutoutPadding fillMaxHeight fillMaxSize fillMaxWidth height heightIn imePadding offset padding safeDrawing safeDrawingPadding size systemBarsPadding width widthIn windowInsetsTopHeight wrapContentHeight',
  'androidx.compose.foundation.shape': 'CircleShape RoundedCornerShape',
  'androidx.compose.foundation.text.input': 'TextFieldState rememberTextFieldState',
  'androidx.compose.material3': 'Slider SliderDefaults SliderState rememberSliderState',
  'androidx.compose.runtime': 'Composable mutableStateOf remember',
  'androidx.compose.runtime.saveable': 'rememberSaveable',
  'androidx.compose.ui': 'Alignment Modifier zIndex',
  'androidx.compose.ui.draw': 'alpha clip dropShadow innerShadow',
  'androidx.compose.ui.geometry': 'Offset',
  'androidx.compose.ui.graphics': 'Brush Color CompositingStrategy PathFillType RectangleShape SolidColor StrokeCap StrokeJoin TransformOrigin graphicsLayer',
  'androidx.compose.ui.graphics.vector': 'ImageVector addPathNodes rememberVectorPainter',
  'androidx.compose.ui.input.pointer': 'pointerInput',
  'androidx.compose.ui.layout': 'ContentScale',
  'androidx.compose.ui.semantics': 'ProgressBarRangeInfo Role clearAndSetSemantics contentDescription heading progressBarRangeInfo semantics',
  'androidx.compose.ui.text': 'buildAnnotatedString',
  'androidx.compose.ui.text.style': 'TextAlign TextDecoration',
  'androidx.compose.ui.tooling.preview': 'Preview',
  'androidx.compose.ui.unit': 'Dp dp sp',
}
const PLACES = new Map(Object.entries(FROM).flatMap(([from, names]) => names.split(' ').map(name => [name, `${from}.${name}`] as const)))
/** What is set by its name, and not the name of an argument. */
const SET = /\b(?:contentDescription|progressBarRangeInfo)\b/g
/** The imports of what stands in the code, and not only in the words that it shows or in a remark. */
export function importsOf(code: Code): string[] {
  const said = code.join('\n').replace(/"(?:[^"\\]|\\.)*"/g, '').replace(/\/\*\*[^]*?\*\//g, '').replace(/\b(?:Colors|Drawings|Faces)\.\w+/g, ''), used = new Set([...said.match(/\b[A-Za-z_]\w*\b(?! =)/g) ?? [], ...said.match(SET) ?? []])
  // A value that is kept `by` something is read and written through these.
  const kept = / by rememberSaveable\b/.test(said) ? ['getValue', 'setValue'].map(name => `import androidx.compose.runtime.${name}`) : []
  return [...[...PLACES].flatMap(([name, place]) => (used.has(name) ? [`import ${place}`] : [])), ...kept].toSorted()
}

/** Neither Kotlin nor Java has these for a name of ours. */
const JAVA = new Set('abstract as assert boolean break byte case catch char class const continue default do double else enum extends final finally float for fun goto if implements import in instanceof int interface is long native new null object package private protected public return short static strictfp super switch synchronized this throw throws transient true false try typealias typeof val var void volatile when while'.split(' '))
/** The package that the code of a design is in. */
export function packageFor(design: string): string { const own = design.toLowerCase().replace(/[^a-z\d]/g, ''); return `design.${/^[a-z]/.test(own) && !JAVA.has(own) ? own : `_${own}`}` }

/** Words of Kotlin, and what the code of a view sets or calls by its bare name, which a value of the same name would stand in front of. */
export const WORDS: ReadonlySet<string> = new Set('as break class continue do else false for fun if in interface is it null object package return super this throw true try typealias typeof val var when while alpha compositingStrategy contentDescription heading progressBarRangeInfo'.split(' '))
/** What an author called something, as the name of a value. */
export const nameFor = (called: string): string | undefined => { const name = camel(called); return name !== undefined && WORDS.has(name) ? `${name}One` : name }
/** These are taken by what every file has before it says a word, and by DesignWords.kt and DesignViews.kt. */
export const NAMES: ReadonlySet<string> = new Set([...PLACES.keys(), ...'Any Array Boolean Byte Char CharSequence Choice Colors Comparable Design DesignLists DesignViews DesignWords Double Drawings Edge Enum Exception Face Faces Field Float Folds Int Lazy List Long Map Nothing Number Pair Pictures Pinned Result Parts Runs Sequence Set Short Side String Throwable Tick Triple Unit Words'.split(' ')])
/** The same as the name of a view. Those begin with a capital. */
export const viewFor = (called: string): string | undefined => { const name = camel(called) === undefined ? undefined : typeFor(called); return name !== undefined && NAMES.has(name) ? `${name}View` : name }
