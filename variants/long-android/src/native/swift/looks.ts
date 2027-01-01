// What something wears, as changes to a SwiftUI view.
import type { Hex } from '../../colour.ts'
import { block, call, type Code, fine, number, thousandth } from '../code.ts'
import type { Edge, Paint, Placed, Shade, Size } from '../screen.ts'
import type { Miss } from '../styles.ts'

/** The name or the value of a colour in Swift. */
export type Ink = (colour: Hex) => string

/** What has a look, and how large it is or can get. */
export type Shown = Pick<Placed, 'look' | 'at' | 'width' | 'height'>
function shapeOf({ look: { corners }, at, width, height }: Shown): string {
  const [a, b, c, d] = corners
  if (!a && !b && !c && !d) return 'Rectangle()'
  if (a !== b || b !== c || c !== d) return call('UnevenRoundedRectangle', [a > 0 && `topLeadingRadius: ${number(a)}`, d > 0 && `bottomLeadingRadius: ${number(d)}`, c > 0 && `bottomTrailingRadius: ${number(c)}`, b > 0 && `topTrailingRadius: ${number(b)}`, 'style: .circular'])
  // Two round ends stay round where it comes out larger. Only what cannot do that is a circle.
  if (at && a >= Math.min(at.w, at.h) / 2 - 0.5) return width.is === 'fixed' && height.is === 'fixed' && Math.abs(at.w - at.h) < 0.5 ? 'Circle()' : 'Capsule(style: .circular)'
  return `RoundedRectangle(cornerRadius: ${number(a)}, style: .circular)`
}

/** Rounder than any box is large. */
const ROUND = 999
/** The same corners by their numbers. */
function radiiOf({ look: { corners }, at }: Shown): string {
  const [a, b, c, d] = corners
  if (a === b && b === c && c === d) return `.all(${at && a >= Math.min(at.w, at.h) / 2 - 0.5 ? ROUND : number(a)})`
  return call('RectangleCornerRadii', [a > 0 && `topLeading: ${number(a)}`, d > 0 && `bottomLeading: ${number(d)}`, c > 0 && `bottomTrailing: ${number(c)}`, b > 0 && `topTrailing: ${number(b)}`])
}

export const farOf = (size: Size): string => (size.is === 'fixed' ? `.points(${number(size.px)})` : `.part(${size.is === 'part' ? fine(size.of) : 1})`)
const paintOf = (paint: Paint, ink: Ink, pictureOf: (name: string) => string): Code => {
  const stops = 'stops' in paint ? `[${paint.stops.map(s => `(${ink(s.colour)}, ${thousandth(s.at)})`).join(', ')}]` : ''
  switch (paint.is) {
    case 'colour': return [ink(paint.colour)]
    case 'linear': return [call('Slope', [`angle: ${number(paint.angle)}`, paint.every !== undefined && `every: ${number(paint.every)}`, stops])]
    case 'radial': return [call('Glow', [`x: ${thousandth(paint.x)}`, `y: ${thousandth(paint.y)}`, paint.circle && 'circle: true', stops])]
    case 'picture': {
      const image = pictureOf(paint.picture)
      // One that covers all of it is larger than it, and would show around it.
      if (paint.fit === 'cover') return [`Color.clear.overlay { ${image}.resizable().scaledToFill() }.clipped()`]
      return [`${image}.resizable()${paint.fit === 'contain' ? '.scaledToFit()' : ''}`]
    }
    case 'tiles': {
      const { of, size, x, y, across, down } = paint
      if (!size) return of.is === 'picture' ? [`${pictureOf(of.picture)}.resizable(resizingMode: .tile)`] : paintOf(of, ink, pictureOf)
      return block(call('Tiles', [`width: ${farOf(size.width)}`, `height: ${farOf(size.height)}`, x !== 0 && `x: ${number(x)}`, y !== 0 && `y: ${number(y)}`, !across && 'across: false', !down && 'down: false']), paintOf(of, ink, pictureOf))
    }
  }
}

/** CSS says twice what a shadow is spread by, and so does SwiftUI not. */
const shadeOf = ({ x, y, blur, colour }: Shade, ink: Ink): string => call('', [`color: ${ink(colour)}`, `radius: ${number(blur / 2)}`, x !== 0 && `x: ${number(x)}`, y !== 0 && `y: ${number(y)}`])

const strokeOf = ({ width, colour, dashed }: Edge, ink: Ink): string => (dashed ? `strokeBorder(${ink(colour)}, style: StrokeStyle(lineWidth: ${number(width)}, dash: [${number(width * 3)}]))` : `strokeBorder(${ink(colour)}, lineWidth: ${number(width)})`)
const SIDES = { top: ['top', 'height'], right: ['trailing', 'width'], bottom: ['bottom', 'height'], left: ['leading', 'width'] } as const

export interface Worn {
  /** Behind what it holds. */
  readonly behind: Code
  /** On top of it, and what is done to it as a whole after that. */
  readonly above: Code
  readonly whole: Code
}
/** Something can stand over the edges of one that is `covered`, so they lie under what it holds and not on top. */
export function wornBy(node: Shown, covered: boolean, ink: Ink, pictureOf: (name: string) => string, miss: Miss): Worn {
  const { ground, edges, shades, opacity, cuts, turn } = node.look, shape = shapeOf(node), isPlain = shape === 'Rectangle()', [first] = ground, inner = shades.filter(s => s.inside), outer = shades.filter(s => !s.inside)
  // What is cut to a shape already needs no ground in that shape. With one, SwiftUI rounds the ends of what has a colour inside of it as well.
  const isWhole = isPlain || cuts, behind: string[] = [], lines: string[] = [], whole: string[] = [], on = covered ? '.background' : '.overlay'
  if (inner.length && first?.is !== 'colour') miss('a shadow inside it', 'SwiftUI draws one only on a colour, and here is none or something else.')
  if (inner.length && first?.is === 'colour') behind.push(`.background(${ink(first.colour)}${inner.map(s => `.shadow(.inner${shadeOf(s, ink)})`).join('')}, in: ${shape})`)
  else if (ground.length === 1 && first?.is === 'colour') behind.push(isWhole ? `.background(${ink(first.colour)})` : `.background(${ink(first.colour)}, in: ${shape})`)
  else if (ground.length) behind.push(...block('.background', [...(ground.length > 1 ? block('ZStack', ground.toReversed().flatMap(one => paintOf(one, ink, pictureOf))) : paintOf(first!, ink, pictureOf)), ...(isWhole ? [] : [`${'  '.repeat(ground.length > 1 ? 0 : 1)}.clipShape(${shape})`])]))
  const sides = Object.entries(edges) as readonly (readonly [keyof typeof SIDES, Edge])[], same = sides.length === 4 && sides.every(([, e]) => e.width === sides[0]![1].width && e.colour === sides[0]![1].colour && e.dashed === sides[0]![1].dashed)
  if (same) lines.push(`${on} { ${shape}.${strokeOf(sides[0]![1], ink)} }`)
  // A straight line would stand out of a round corner.
  const bent = same || isPlain ? [] : sides.filter(([, edge]) => !edge.dashed)
  if (bent.length) lines.push(`${on} { ${call('Edges', [...bent.map(([side, { colour, width }]) => `${SIDES[side][0]}: (${ink(colour)}, ${number(width)})`), `corners: ${radiiOf(node)}`])} }`)
  if (!same) for (const [side, edge] of sides) if (isPlain || edge.dashed) lines.push(`${on}(alignment: .${SIDES[side][0]}) { ${edge.dashed ? `Dashes(${SIDES[side][1] === 'height' ? '.horizontal' : '.vertical'}, ${ink(edge.colour)}, width: ${number(edge.width)})` : `${ink(edge.colour)}.frame(${SIDES[side][1]}: ${number(edge.width)})`} }`)
  if (cuts) whole.push(isPlain ? '.clipped()' : `.clipShape(${shape})`)
  // It falls from the shape and not from the letters.
  for (const shade of outer) whole.push(`.background { ${shape}.fill(${first?.is === 'colour' ? ink(first.colour) : ink(shade.colour)}).shadow${shadeOf(shade, ink)}${shade.spread ? `.padding(${number(-shade.spread)})` : ''} }`)
  if (opacity < 1) whole.push(`.opacity(${number(opacity)})`)
  if (turn) {
    const about = turn.about.x === 0.5 && turn.about.y === 0.5 ? '' : `, anchor: UnitPoint(x: ${number(turn.about.x)}, y: ${number(turn.about.y)})`
    if (turn.scale !== 1) whole.push(`.scaleEffect(${number(turn.scale)}${about})`)
    if (turn.degrees) whole.push(`.rotationEffect(.degrees(${number(turn.degrees)})${about})`)
    if (turn.x || turn.y) whole.push(`.offset(${[turn.x ? `x: ${number(turn.x)}` : '', turn.y ? `y: ${number(turn.y)}` : ''].filter(Boolean).join(', ')})`)
  }
  return { behind: covered ? [...lines, ...behind] : behind, above: covered ? [] : lines, whole }
}
