// What an element looks like, read from what its styles come to.
import type { Area, LayoutBox, Style } from '../eyes/layout.ts'
import { groundOf, type PictureAt } from './grounds.ts'
import { BARE, type Corners, type Edge, type Edges, EMPTY, FILLS, type Fit, type Free, type Look, PLAINLY, type Shade, type Turn } from './screen.ts'
import { colourOf, edgeWidths, listed, type Miss, px } from './styles.ts'

export const fitOf = (value: string | undefined): Fit => (value === 'cover' || value === 'contain' || value === 'none' ? value : value === 'scale-down' ? 'contain' : 'fill')

const SIDES = ['top', 'right', 'bottom', 'left'] as const
export function edgesOf(style: Style): Edges {
  const widths = edgeWidths(style)
  return Object.fromEntries(SIDES.flatMap((side): readonly (readonly [string, Edge])[] => {
    const colour = colourOf(style[`border-${side}-color`])
    return widths[side] && colour ? [[side, { width: widths[side], colour, dashed: /dashed|dotted/.test(style[`border-${side}-style`] ?? '') }]] : []
  }))
}

const CORNERS = ['top-left', 'top-right', 'bottom-right', 'bottom-left'] as const
/** Two that meet on a side share it, as a browser has them do. */
function cornersOf(style: Style, { w, h }: Pick<Area, 'w' | 'h'>): Corners {
  const [a = 0, b = 0, c = 0, d = 0] = CORNERS.map(corner => {
    const [x = '0px', y = x] = (style[`border-${corner}-radius`] ?? '0px').split(' '), of = (value: string, side: number) => (value.endsWith('%') ? (px(value) / 100) * side : px(value))
    return Math.min(of(x, w), of(y, h))
  })
  const most = Math.min(1, w / (a + b || 1), w / (c + d || 1), h / (a + d || 1), h / (b + c || 1)), fit = (r: number) => Math.round(r * most * 100) / 100
  return [fit(a), fit(b), fit(c), fit(d)]
}

/** A line around it that takes neither room nor a touch, so far outside of its edge. */
export function ringOf(style: Style, corners: Corners, { x, y, w, h }: Area): Free | undefined {
  const width = px(style['outline-width']), colour = colourOf(style['outline-color']), far = px(style['outline-offset']) + width
  if (style['outline-style'] === undefined || !width || !colour) return undefined
  const edge: Edge = { width, colour, dashed: /dashed|dotted/.test(style['outline-style']) }, beside = { px: -far }, round = (r: number) => (r ? Math.max(0, r + far) : 0), [a, b, c, d] = corners
  return {
    from: { top: beside, right: beside, bottom: beside, left: beside }, held: false,
    node: { ...PLAINLY, ...EMPTY, through: 'all', at: { x: x - far, y: y - far, w: w + 2 * far, h: h + 2 * far }, width: FILLS, height: FILLS, look: { ...BARE, edges: { top: edge, right: edge, bottom: edge, left: edge }, corners: [round(a), round(b), round(c), round(d)] } },
  }
}

const shadesOf = (style: Style): Shade[] => listed(style['box-shadow'] ?? 'none').flatMap(one => {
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
/** `pieces` are what of its ground has a place of its own there. They stand behind what it holds. */
export function lookOf({ style, files }: Pick<LayoutBox, 'style' | 'files'>, at: Pick<Area, 'w' | 'h'>, pictureAt: PictureAt, miss: Miss): { readonly look: Look; readonly pieces: readonly Free[] } {
  for (const [property, what] of UNSAID) if (style[property] !== undefined) miss(what, `Its ${property} is "${style[property].slice(0, 60)}", and nothing here says it.`)
  if (style['background-clip'] === 'text') miss('letters filled with a gradient or a picture', 'They have the first of its colours.', 'approximated')
  const turn = turnOf(style, at, miss), corners = cornersOf(style, at), { ground, pieces } = style['background-clip'] === 'text' ? { ground: [], pieces: [] } : groundOf({ style, ...(files ? { files } : {}) }, at, corners, pictureAt, miss)
  return {
    look: {
      ground, edges: edgesOf(style), corners, shades: shadesOf(style), opacity: Number(style['opacity'] ?? 1),
      cuts: /hidden|clip|auto|scroll/.test(`${style['overflow-x'] ?? ''} ${style['overflow-y'] ?? ''}`), ...(turn ? { turn } : {}),
    },
    pieces,
  }
}
