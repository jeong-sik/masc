// A drawing as an ImageVector. Android shows no SVG by itself.
import { type Code, indented, thousandth } from '../code.ts'
import type { Loss } from '../../loss.ts'
import { drawnFrom, type Line, type Shape, type Shine } from '../drawn.ts'
import type { Point } from '../strokes.ts'
import { dp, made, quoted } from './code.ts'
import { literal } from './theme.ts'

const float = (n: number): string => `${thousandth(n)}f`
const point = ({ x, y }: Point): string => `Offset(${float(x)}, ${float(y)})`
function brushOf(shine: Shine): string {
  if (shine.is === 'colour') return `SolidColor(${literal(shine.colour)})`
  const stops = shine.stops.map(({ at, colour }) => `${float(at)} to ${literal(colour)}`).join(', ')
  return shine.is === 'linear' ? `Brush.linearGradient(${stops}, start = ${point(shine.from)}, end = ${point(shine.to)})` : `Brush.radialGradient(${stops}, center = ${point(shine.about)}, radius = ${float(shine.far)})`
}
const CAPS = { butt: undefined, round: 'StrokeCap.Round', square: 'StrokeCap.Square' } as const, JOINS = { miter: undefined, round: 'StrokeJoin.Round', bevel: 'StrokeJoin.Bevel' } as const, MITER = 4
const lineOf = ({ shine, width, cap, join, miter }: Line): readonly (string | false | undefined)[] => [`stroke = ${brushOf(shine)}`, `width = ${float(width)}`, CAPS[cap] && `cap = ${CAPS[cap]}`, JOINS[join] && `join = ${JOINS[join]}`, join === 'miter' && miter !== MITER && `miter = ${float(miter)}`]
const strokesOf = ({ path, evenOdd, fill, stroke }: Shape): Code => made('path', [quoted(path), fill && `fill = ${brushOf(fill)}`, fill && evenOdd && 'evenOdd = true', ...(stroke ? lineOf(stroke) : [])])
/** Those that come one after another behind the same edge stand behind it together. */
function within(shapes: readonly Shape[], deep = 0): Code {
  const all: string[] = []
  for (let i = 0; i < shapes.length;) {
    const edge = shapes[i]!.clips[deep], same = shapes.slice(i).findIndex(one => one.clips[deep] !== edge), end = same < 0 ? shapes.length : i + same, some = shapes.slice(i, end)
    all.push(...(edge === undefined ? some.flatMap(strokesOf) : [`within(${quoted(edge)}) {`, ...indented(within(some, deep + 1)), '}']))
    i = end
  }
  return all
}
/** What stands in `DRAWING`. */
export const DRAWING_USES = 'Brush Dp ImageVector PathFillType StrokeCap StrokeJoin addPathNodes'
/** What the drawings are made with. */
export const DRAWING: Code = `private fun drawing(width: Dp, height: Dp, across: Float, down: Float, parts: ImageVector.Builder.() -> Unit): ImageVector =
  ImageVector.Builder(defaultWidth = width, defaultHeight = height, viewportWidth = across, viewportHeight = down).apply(parts).build()

private fun ImageVector.Builder.path(
  line: String,
  fill: Brush? = null,
  evenOdd: Boolean = false,
  stroke: Brush? = null,
  width: Float = 0f,
  cap: StrokeCap = StrokeCap.Butt,
  join: StrokeJoin = StrokeJoin.Miter,
  miter: Float = 4f,
) {
  addPath(
    addPathNodes(line),
    if (evenOdd) PathFillType.EvenOdd else PathFillType.NonZero,
    fill = fill,
    stroke = stroke,
    strokeLineWidth = width,
    strokeLineCap = cap,
    strokeLineJoin = join,
    strokeLineMiter = miter,
  )
}

/** Nothing of these parts shows outside of the line. */
private fun ImageVector.Builder.within(line: String, parts: ImageVector.Builder.() -> Unit) {
  addGroup(clipPathData = addPathNodes(line))
  parts()
  clearGroup()
}`.split('\n')
export function vectorOf(name: string, svg: string): { readonly code: Code; readonly lost: readonly Pick<Loss, 'what' | 'say'>[] } {
  const { width, height, across, down, shapes, lost } = drawnFrom(svg)
  return {
    lost: shapes ? lost.map(what => ({ what, say: 'A drawing of Android has nothing like it, and shows the rest.' })) : [{ what: 'a drawing this large', say: 'The code of an app has no room for all of its shapes, and its place stays empty. A PNG or a WebP of it would show.' }],
    code: made(`val ${name} by lazy`, [], made('drawing', [dp(width), dp(height), float(across), float(down)], within(shapes ?? []))),
  }
}
