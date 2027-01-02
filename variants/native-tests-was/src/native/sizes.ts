// How something takes its room, in the words that toolkits share.
import type { Area, LayoutBox, Style } from '../eyes/layout.ts'
import type { Across, Along, Bounds, End, Inset, Part, Sides, Size } from './screen.ts'
import { edgeWidths, isPx, type Miss, partIn, px } from './styles.ts'
import { displayOf, isSized } from './words.ts'

export type Side = 'width' | 'height'
/** What an element stands among: blocks above each other, the things of a row, a column or a grid, what is in a line of words, or nothing that holds it in its place. */
export type Among = 'flow' | 'row' | 'column' | 'grid' | 'line' | 'free'
export interface Place { readonly among: Among; /** How what is around it sets it across, where it does not say so itself. */ readonly x: Across; readonly y: Across }

export const FLOW: Place = { among: 'flow', x: 'stretch', y: 'start' }
export const FREE: Place = { among: 'free', x: 'start', y: 'start' }

const ENDS = { width: ['left', 'right'], height: ['top', 'bottom'] } as const
const BOTH = ['width', 'height'] as const
const HUGS: Size = { is: 'hug' }, FILLS: Size = { is: 'fill', share: 1 }

export const acrossOf = (value: string | undefined, usual: Across): Across => {
  const is = (value ?? 'normal').replace(/^(unsafe|safe) /, '')
  return /^(auto|normal|legacy.*)$/.test(is) ? usual : is === 'stretch' ? 'stretch' : /^(center|space-around|space-evenly)$/.test(is) ? 'center' : /^(flex-end|flow-end|end|self-end|right|last baseline)$/.test(is) ? 'end' : /baseline/.test(is) ? 'baseline' : 'start'
}
export const alongOf = (value: string | undefined): Along => {
  const is = (value ?? 'normal').replace(/^(unsafe|safe) /, '')
  return is === 'space-between' ? 'between' : is === 'space-around' ? 'around' : is === 'space-evenly' ? 'evenly' : is === 'center' ? 'center' : /^(flex-end|flow-end|end|right)$/.test(is) ? 'end' : 'start'
}
/** Where what flows in it stands when it is higher than that. A button has it in its middle by itself. */
export function standsIn({ tag, style }: Pick<LayoutBox, 'tag' | 'style'>): End {
  const says = style['align-content'], along = alongOf(says)
  if (says === undefined && /^(button|input)$/.test(tag)) return 'center'
  return along === 'between' ? 'start' : along === 'around' || along === 'evenly' ? 'center' : along
}
/** By what it sits in what holds it. */
export const sitsIn = ({ style }: Pick<LayoutBox, 'style'>, side: Side, { among, x, y }: Place): Across =>
  (side === 'width' ? (among === 'grid' ? acrossOf(style['justify-self'], x) : among === 'column' ? acrossOf(style['align-self'], x) : x) : among === 'grid' || among === 'row' ? acrossOf(style['align-self'], y) : y)

export function padOf(style: Style): Sides {
  const edges = edgeWidths(style)
  return { top: edges.top + px(style['padding-top']), right: edges.right + px(style['padding-right']), bottom: edges.bottom + px(style['padding-bottom']), left: edges.left + px(style['padding-left']) }
}
const wider = (part: Part, by: number): Part => { const and = (part.and ?? 0) + by; return { is: 'part', of: part.of, ...(and ? { and } : {}) } }

/** What `box-sizing: content-box` counts to a side beside what was asked for. */
const besideIn = (style: Style, side: Side): number => { const pad = padOf(style); return style['box-sizing'] === undefined ? 0 : side === 'width' ? pad.left + pad.right : pad.top + pad.bottom }
/** What it takes of the page. Of what the styles put before or after something, a browser tells only how large it is. */
export const areaOf = ({ at, style }: LayoutBox): Area => at ?? { x: 0, y: 0, w: px(style['width']) + besideIn(style, 'width'), h: px(style['height']) + besideIn(style, 'height') }

/** `came` is how large it came out, for what cannot be said otherwise. */
export function sizeOf(box: LayoutBox, side: Side, place: Place, miss: Miss): Size {
  const { style, asked, tag } = box, { among } = place, along = among === (side === 'width' ? 'row' : 'column'), { w, h } = areaOf(box), came = side === 'width' ? w : h
  const read = (value: string): Size => {
    if (isPx(value)) return { is: 'fixed', px: px(value) + besideIn(style, side) }
    if (/^(stretch|-webkit-fill-available)$/.test(value)) return FILLS
    if (/content/.test(value)) return HUGS
    const part = partIn(value)
    // Among others in a row all of it is not what they leave.
    if (part) { const all = wider(part, besideIn(style, side)); return all.of === 1 && !all.and && !along ? FILLS : all }
    miss('a size that is reckoned', `Its ${side} is "${value.slice(0, 60)}", and what that came to on this frame stands there.`)
    return { is: 'fixed', px: came }
  }
  const basis = along ? asked['flex-basis'] : undefined, share = along ? Number(style['flex-grow'] ?? 0) : 0
  if (share > 0) {
    const said = basis === undefined ? asked[side] : basis, from = said === undefined ? 'content' : isPx(said) ? px(said) : partIn(said)?.of ? partIn(said)! : /^0/.test(said) ? 0 : 'content'
    return { is: 'fill', share, ...(from === 0 ? {} : { from }) }
  }
  if (basis !== undefined && basis !== 'content') return read(basis)
  const said = asked[side]
  // A picture or a drawing without a size has that of its file, or what follows from its other side.
  if (said !== undefined) return read(said)
  if (isSized(box) && !/^(button|input|select|textarea)$/.test(tag)) return { is: 'fixed', px: came }
  if (among === 'free') return ENDS[side].every(end => asked[end] !== undefined) ? FILLS : HUGS
  if (along || among === 'line') return HUGS
  const isPushed = ENDS[side].some(end => asked[`margin-${end}`] === 'auto')
  if (among === 'flow') return side === 'width' && !isSized(box) && displayOf(box) !== 'table' ? FILLS : HUGS
  return sitsIn(box, side, place) === 'stretch' && !isPushed ? FILLS : HUGS
}

/** The sizes that it does not go below, or above. What is a share of something else is left out where it holds back nothing. */
export function boundsOf(box: LayoutBox, which: 'min' | 'max', miss: Miss): Bounds {
  const one = (side: Side): number | undefined => {
    const said = box.asked[`${which}-${side}`]
    if (said === undefined || /^(100%|auto|none)$|content/.test(said)) return undefined
    if (isPx(said)) return px(said) || which === 'max' ? px(said) + besideIn(box.style, side) : undefined
    miss(`a ${which === 'min' ? 'least' : 'greatest'} size that is reckoned`, `Its ${which}-${side} is "${said.slice(0, 60)}", and nothing holds it to that.`)
    return undefined
  }
  const width = one('width'), height = one('height')
  return { ...(width === undefined ? {} : { width }), ...(height === undefined ? {} : { height }) }
}

export function ratioOf({ style }: LayoutBox): number | undefined {
  const [, w, h = '1'] = /([\d.]+)(?:\s*\/\s*([\d.]+))?$/.exec(style['aspect-ratio'] ?? '') ?? []
  return w && Number(h) ? Number(w) / Number(h) : undefined
}

/** How far it stands from the edges of what it is placed in. Where nothing says it, it stands where the page came to it. */
export function insetsOf(box: LayoutBox, holder: { readonly at: Area; readonly edges: Sides }, miss: Miss): Partial<Record<keyof Sides, Inset>> {
  const { asked, at } = box, { edges } = holder, from: Partial<Record<keyof Sides, Inset>> = {}
  const inside = { x: holder.at.x + edges.left, y: holder.at.y + edges.top, right: holder.at.x + holder.at.w - edges.right, bottom: holder.at.y + holder.at.h - edges.bottom }
  const came = at && { left: at.x - inside.x, top: at.y - inside.y, right: inside.right - at.x - at.w, bottom: inside.bottom - at.y - at.h }
  for (const side of ['top', 'right', 'bottom', 'left'] as const) {
    const said = asked[side], margin = px(asked[`margin-${side}`])
    if (said === undefined) continue
    const part = partIn(said), and = (part?.and ?? 0) + margin
    if (part) { from[side] = { part: part.of, ...(and ? { and } : {}) }; continue }
    if (!isPx(said)) miss('a place that is reckoned', 'It stays as far from there as it came out on this frame.', 'approximated')
    from[side] = { px: (isPx(said) ? px(said) + margin : came?.[side] ?? px(said)) + edges[side] }
  }
  // Between two sides something of a size of its own keeps to the first, or to where its margins send it.
  for (const size of BOTH) {
    const [a, b] = ENDS[size]
    if (!from[a] || !from[b] || asked[size] === undefined) continue
    const isSent = asked[`margin-${a}`] === 'auto', isMiddle = isSent && asked[`margin-${b}`] === 'auto'
    delete from[isSent && !isMiddle ? a : b]
    if (!isMiddle || !came) continue
    from[a] = { px: came[a] + edges[a] }
    miss('something that its margins hold in the middle', 'It stays as far from there as it came out on this frame.', 'approximated')
  }
  if (!from.left && !from.right) from.left = { px: (came?.left ?? 0) + edges.left }
  if (!from.top && !from.bottom) from.top = { px: (came?.top ?? 0) + edges.top }
  // What is as large as all of that goes on beyond one end as far as it begins after the other. What has a limit keeps to its end.
  for (const size of BOTH) {
    if (sizeOf(box, size, FREE, () => {}).is !== 'fill' || asked[`max-${size}`] !== undefined) continue
    const [a, b] = ENDS[size], [has, other] = from[a] ? [a, b] as const : [b, a] as const, far = from[has]!
    from[other] ??= 'part' in far ? { part: -far.part, ...(far.and ? { and: -far.and } : {}) } : { px: edges[a] + edges[b] - far.px }
  }
  return from
}
