// What an element looks like, read from what its styles come to.
import type { Hex } from '../colour.ts'
import type { Area, Style } from '../eyes/layout.ts'
import type { Outcome } from '../loss.ts'
import type { Corners, Edge, Edges, Fit, Look, Paint, Shade, Sides, Stop, Turn } from './screen.ts'

/** Tells of what no toolkit is given as it was. */
export type Miss = (what: string, say: string, outcome?: Outcome) => void

export const px = (value: string | undefined): number => { const n = parseFloat(value ?? ''); return Number.isFinite(n) ? n : 0 }
const CLEAR = /^#[\da-f]{6}00$/
const isHex = (value: string): value is Hex => /^#([\da-f]{6}|[\da-f]{8})$/.test(value)
/** None for one that shows nothing. */
export const colourOf = (value: string | undefined): Hex | undefined => (value !== undefined && isHex(value) && !CLEAR.test(value) ? value : undefined)

/** Cuts a list at its commas, but not at those inside brackets. */
export function listed(value: string, at = ','): string[] {
  const all: string[] = []
  let deep = 0, from = 0
  for (let i = 0; i < value.length; i++) {
    const c = value[i]
    if (c === '(') deep++
    else if (c === ')') deep--
    else if (c === at && !deep) { all.push(value.slice(from, i).trim()); from = i + 1 }
  }
  return [...all, value.slice(from).trim()].filter(Boolean)
}

const TOWARDS: Readonly<Record<string, number>> = { 'to top': 0, 'to right': 90, 'to bottom': 180, 'to left': 270 }
/** In degrees. Towards a corner it depends on the box. */
function angleIn(first: string, { w, h }: Pick<Area, 'w' | 'h'>): number | undefined {
  if (first in TOWARDS) return TOWARDS[first]
  const corner = /^to (?:(top|bottom) (left|right)|(left|right) (top|bottom))$/.exec(first)
  if (corner) {
    const up = (corner[1] ?? corner[4]) === 'top', right = (corner[2] ?? corner[3]) === 'right', slope = (Math.atan2(h, w) * 180) / Math.PI
    return up ? (right ? slope : 360 - slope) : right ? 180 - slope : 180 + slope
  }
  const turned = /^(-?[\d.]+)(deg|turn|rad)$/.exec(first)
  return turned ? Number(turned[1]) * (turned[2] === 'turn' ? 360 : turned[2] === 'rad' ? 180 / Math.PI : 1) : undefined
}

/** The colours of a gradient, each at its share of a way that is so long. Where one has no place of its own, it stands between its neighbours. */
function stopsIn(parts: readonly string[], long: number): Stop[] | undefined {
  const placed: { colour: Hex; at: number | undefined }[] = []
  for (const part of parts) {
    const [colour = '', ...places] = part.split(/\s+/), at = places.map(p => (p.endsWith('%') ? px(p) / 100 : px(p) / long))
    if (!isHex(colour)) return undefined
    placed.push(...(at.length ? at.map(one => ({ colour, at: one })) : [{ colour, at: undefined }]))
  }
  if (placed.length < 2) return undefined
  placed[0]!.at ??= 0
  placed.at(-1)!.at ??= 1
  return placed.map(({ colour, at }, i) => {
    if (at !== undefined) return { colour, at }
    const before = placed.findLastIndex((p, j) => j < i && p.at !== undefined), after = placed.findIndex((p, j) => j > i && p.at !== undefined), a = placed[before]!.at!, b = placed[after]!.at!
    return { colour, at: a + ((b - a) * (i - before)) / (after - before) }
  })
}

const HEAD = /^(repeating-)?(linear|radial)-gradient\((.*)\)$/s
function gradientOf(image: string, box: Pick<Area, 'w' | 'h'>): Paint | undefined {
  const [, again, kind, inside = ''] = HEAD.exec(image) ?? []
  if (!kind) return undefined
  const parts = listed(inside), first = parts[0] ?? ''
  if (kind === 'linear') {
    const said = angleIn(first, box), angle = said ?? 180, turn = (angle * Math.PI) / 180, long = Math.abs(box.w * Math.sin(turn)) + Math.abs(box.h * Math.cos(turn)), stops = stopsIn(said === undefined ? parts : parts.slice(1), long)
    if (!stops) return undefined
    if (!again) return { is: 'linear', angle, stops }
    const end = stops.at(-1)!.at
    return end ? { is: 'linear', angle, stops: stops.map(s => ({ ...s, at: s.at / end })), every: end * long } : undefined
  }
  const at = /\bat ([\d.]+)% ([\d.]+)%/.exec(first), hasShape = !isHex(first.split(/\s+/)[0] ?? ''), x = at ? Number(at[1]) / 100 : 0.5, y = at ? Number(at[2]) / 100 : 0.5
  // A circle or an ellipse that ends at the farthest corner is the usual one. Any other is drawn as that.
  const stops = again ? undefined : stopsIn(hasShape ? parts.slice(1) : parts, Math.hypot(Math.max(x, 1 - x) * box.w, Math.max(y, 1 - y) * box.h))
  return stops && { is: 'radial', x, y, stops }
}

export const fitOf = (value: string | undefined): Fit => (value === 'cover' || value === 'contain' || value === 'none' ? value : value === 'scale-down' ? 'contain' : 'fill')

/** `pictureAt` knows the name of a picture by its address. */
export function groundOf(style: Style, box: Pick<Area, 'w' | 'h'>, pictureAt: (address: string) => string | undefined, miss: Miss): Paint[] {
  const colour = colourOf(style['background-color']), sizes = listed(style['background-size'] ?? 'auto')
  const images = listed(style['background-image'] ?? 'none').filter(image => image !== 'none')
  const painted = images.flatMap((image, i): readonly Paint[] => {
    const address = /^url\("([^]*)"\)$/.exec(image)?.[1], size = sizes[i % sizes.length] ?? 'auto'
    if (address !== undefined) {
      const picture = pictureAt(address)
      if (picture === undefined) { miss('a picture in its ground', 'The design has no picture of that name.'); return [] }
      const from = listed(style['background-position'] ?? '0% 0%')[i % sizes.length] ?? '0% 0%', repeats = listed(style['background-repeat'] ?? 'repeat')[i % sizes.length] ?? 'repeat'
      const fit = size === 'cover' || size === 'contain' ? size : size === '100% 100%' ? 'fill' : 'none', tiled = fit === 'none' && repeats === 'repeat'
      if (fit === 'none' && size !== 'auto') miss('how large a picture behind it is', `The styles say ${size}. Here it is as large as its file.`, 'approximated')
      if (fit === 'none' && !tiled && repeats !== 'no-repeat') miss('a picture that comes again to one side', 'It is there once.', 'approximated')
      if (fit === 'cover' ? from !== '50% 50%' : fit === 'none' && !tiled && from !== '0% 0%') miss('where a picture behind it stands', fit === 'cover' ? 'Its middle is seen.' : 'It begins at the top left.', 'approximated')
      return [{ is: 'picture', picture, fit, ...(tiled ? { tiled } : {}) }]
    }
    if (size !== 'auto') { miss('a ground in tiles', 'It is laid in pieces of its own size, and only its colour is here.'); return [] }
    const paint = gradientOf(image, box)
    if (!paint) miss('a gradient', `Nothing here can say "${image.slice(0, 60)}".`)
    return paint ? [paint] : []
  })
  return [...painted, ...(colour ? [{ is: 'colour', colour } as const] : [])]
}

const SIDES = ['top', 'right', 'bottom', 'left'] as const
/** How wide its edges are, seen or not. */
export const edgeWidths = (style: Style): Sides => {
  const one = (side: string) => (style[`border-${side}-style`] === undefined ? 0 : px(style[`border-${side}-width`]))
  return { top: one('top'), right: one('right'), bottom: one('bottom'), left: one('left') }
}
export function edgesOf(style: Style): Edges {
  const widths = edgeWidths(style)
  return Object.fromEntries(SIDES.flatMap((side): readonly (readonly [string, Edge])[] => {
    const colour = colourOf(style[`border-${side}-color`])
    return widths[side] && colour ? [[side, { width: widths[side], colour, dashed: /dashed|dotted/.test(style[`border-${side}-style`] ?? '') }]] : []
  }))
}

const CORNERS = ['top-left', 'top-right', 'bottom-right', 'bottom-left'] as const
/** Two that meet on a side share it, as a browser has them do. */
export function cornersOf(style: Style, { w, h }: Pick<Area, 'w' | 'h'>): Corners {
  const [a = 0, b = 0, c = 0, d = 0] = CORNERS.map(corner => {
    const [x = '0px', y = x] = (style[`border-${corner}-radius`] ?? '0px').split(' '), of = (value: string, side: number) => (value.endsWith('%') ? (px(value) / 100) * side : px(value))
    return Math.min(of(x, w), of(y, h))
  })
  const most = Math.min(1, w / (a + b || 1), w / (c + d || 1), h / (a + d || 1), h / (b + c || 1)), fit = (r: number) => Math.round(r * most * 100) / 100
  return [fit(a), fit(b), fit(c), fit(d)]
}

export const shadesOf = (style: Style): Shade[] => listed(style['box-shadow'] ?? 'none').flatMap(one => {
  const colour = colourOf(/#[\da-f]{6,8}/.exec(one)?.[0]), [x = 0, y = 0, blur = 0, spread = 0] = [...one.replace(/#[\da-f]+/, '').matchAll(/-?[\d.]+(?=px)/g)].map(m => Number(m[0]))
  return colour ? [{ x, y, blur, spread, colour, inside: /\binset\b/.test(one) }] : []
})

const nearly = (n: number) => Math.round(n * 1000) / 1000
export function turnOf(style: Style, { w, h }: Pick<Area, 'w' | 'h'>, miss: Miss): Turn | undefined {
  const matrix = /^matrix\(([^)]+)\)$/.exec(style['transform'] ?? ''), [a = 1, b = 0, c = 0, d = 1, e = 0, f = 0] = matrix ? matrix[1]!.split(',').map(Number) : []
  if (style['transform'] !== undefined && !matrix) miss('a turn in space', 'It is turned in three dimensions, and stands as if nothing had turned it.')
  const [, own = ''] = /([-\d.]+)deg$/.exec(style['rotate'] ?? '') ?? [], [sx = 1, sy = sx] = (style['scale'] ?? '').split(' ').filter(Boolean).map(Number), [tx = '0px', ty = '0px'] = (style['translate'] ?? '').split(' ').filter(Boolean)
  const scaleX = Math.hypot(a, b) * sx, scaleY = Math.hypot(c, d) * sy, mirrored = a * d - b * c < 0, along = (value: string, side: number) => (value.endsWith('%') ? (px(value) / 100) * side : px(value))
  if (Math.abs(scaleX - scaleY) > 0.01 || Math.abs(a * c + b * d) > 0.01 || mirrored) miss('a slant', 'It is slanted, mirrored or stretched to one side, and only turned and scaled here.')
  const [ox = w / 2, oy = h / 2] = (style['transform-origin'] ?? '').split(' ').filter(Boolean).map(px)
  const turn: Turn = {
    degrees: nearly((Math.atan2(b, a) * 180) / Math.PI + Number(own || 0)), scale: nearly(scaleX), x: nearly(e + along(tx, w)), y: nearly(f + along(ty, h)),
    about: { x: w ? nearly(ox / w) : 0.5, y: h ? nearly(oy / h) : 0.5 },
  }
  return turn.degrees || turn.scale !== 1 || turn.x || turn.y ? turn : undefined
}

const UNSAID: readonly (readonly [property: string, what: string])[] = [
  ['filter', 'a filter'], ['backdrop-filter', 'a filter on what is behind it'], ['mix-blend-mode', 'a way to blend with what is below'], ['clip-path', 'a cut to a shape'], ['mask-image', 'a mask'],
  ['float', 'something that others go around'], ['object-position', 'which part of a picture is seen'],
]
/** The same for words. What holds them hands these down, so one of them is told once for all the words that have it. */
export const UNSAID_OF_WORDS: readonly (readonly [property: string, what: string])[] = [
  ['text-shadow', 'a shadow behind letters'], ['-webkit-text-stroke-width', 'a line around letters'], ['font-variant-caps', 'small capitals'], ['word-spacing', 'more room between words'], ['writing-mode', 'words from top to bottom'],
]
export function lookOf(style: Style, box: Pick<Area, 'w' | 'h'>, pictureAt: (address: string) => string | undefined, miss: Miss): Look {
  for (const [property, what] of UNSAID) if (style[property] !== undefined) miss(what, `Its ${property} is "${style[property].slice(0, 60)}", and nothing here says it.`)
  if (style['background-clip'] === 'text') miss('letters filled with a gradient or a picture', 'They have the first of its colours.', 'approximated')
  const turn = turnOf(style, box, miss), shades = shadesOf(style)
  return {
    ground: style['background-clip'] === 'text' ? [] : groundOf(style, box, pictureAt, miss), edges: edgesOf(style), corners: cornersOf(style, box), shades,
    opacity: Number(style['opacity'] ?? 1), cuts: /hidden|clip|auto|scroll/.test(`${style['overflow-x'] ?? ''} ${style['overflow-y'] ?? ''}`), ...(turn ? { turn } : {}),
  }
}
