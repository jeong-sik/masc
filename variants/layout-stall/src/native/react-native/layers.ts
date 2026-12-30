// What of a look is a view of its own in React Native: a picture behind
// something, a gradient that comes again, and dashes that are not on every side.
import type { Code } from '../code.ts'
import { BARE, type Drawing, type Edge, type Fit, type Node, type Paint, type Sides } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { comesAgain, drawnAgain } from './again.ts'
import { element, type Style } from './code.ts'
import { type Sheet, wearing } from './sheet.ts'
import { type Ink, isEven, wornBy } from './style.ts'

/** What shows a picture: a file that the app loads, or the text of a drawing. */
export type Shown = { readonly is: 'file'; readonly source: string } | { readonly is: 'drawing'; readonly xml: string }
interface Names { readonly ink: Ink; readonly drawing: (drawing: Pick<Drawing, 'svg' | 'called' | 'means'>) => string; readonly picture: (file: string) => Shown }

export const PLACES = ['top', 'right', 'bottom', 'left'] as const
export const COVERS: Style = { position: 'absolute', top: 0, right: 0, bottom: 0, left: 0 }
/** How an SVG lies in its room where it is not as wide for its height as that. */
const KEEPS = { cover: 'xMidYMid slice', contain: 'xMidYMid meet', fill: 'none', none: 'xMidYMid meet' } as const
const RESIZE = { cover: 'cover', contain: 'contain', fill: 'stretch', none: 'center' } as const
/** React Native gives a picture the size of its file where its style does not say another. */
export const ofRoom = (room: Style): Style => ({ ...(room['width'] === undefined ? { width: 'auto' } : {}), ...(room['height'] === undefined ? { height: 'auto' } : {}), ...room })

/** A node without what lies below it in views of their own. */
export interface Parted<N extends Node> { readonly node: N; readonly upper: readonly Paint[]; readonly dashes: Code }
export interface Layers {
  /** A picture in a room that its style gives. */
  readonly shown: (file: string, fit: Fit | 'repeat', given: readonly (string | false | undefined)[], once?: () => void) => Code
  readonly parted: <N extends Node>(node: N) => Parted<N>
  readonly layersOf: (node: Node, upper: readonly Paint[]) => Code
}
export function layering({ styled, use }: Sheet, { ink, drawing, picture }: Names, missAt: (node: Node) => Miss): Layers {
  const wears = (called: string, style: Style) => wearing(styled(called, style))
  const shown: Layers['shown'] = (file, fit, given, once) => {
    const one = picture(file)
    if (one.is === 'file') return element(use('Image'), [`source={${one.source}}`, ...given, fit !== 'cover' && `resizeMode="${fit === 'repeat' ? fit : RESIZE[fit]}"`])
    if (fit === 'repeat') once?.()
    return element(use('View'), given, element('SvgXml', [`xml={${one.xml}}`, 'width="100%"', 'height="100%"', `preserveAspectRatio="${KEEPS[fit === 'repeat' ? 'none' : fit]}"`]))
  }
  /** iOS draws dashes only on a view that has them on every side, so one side is cut out of such a view. */
  const dashesOf = (side: keyof Sides, { width, colour }: Edge): Code => {
    const [long, ends] = side === 'top' || side === 'bottom' ? ['height', ['left', 'right']] as const : ['width', ['top', 'bottom']] as const, at = (px: number): Style => ({ position: 'absolute', [side]: 0, ...Object.fromEntries(ends.map(end => [end, px])) })
    return element(use('View'), [wears('dashes', { ...at(0), [long]: width, overflow: 'hidden' })], element('View', [wears('dash', { ...at(-width), [long]: 4 * width, borderWidth: width, borderStyle: 'dashed', borderColor: ink(colour) })]))
  }
  const parted: Layers['parted'] = node => {
    const { ground, edges } = node.look, lowest = ground.findLastIndex(paint => paint.is === 'picture' || paint.is === 'tiles' || comesAgain(paint)), dashed = isEven(edges) ? [] : PLACES.filter(side => edges[side]?.dashed)
    if (lowest < 0 && !dashed.length) return { node, upper: [], dashes: [] }
    // What it keeps free inside has room for them already.
    const others = Object.fromEntries(Object.entries(edges).filter(([side]) => !dashed.some(one => one === side)))
    return { node: { ...node, look: { ...node.look, ground: ground.slice(lowest + 1), edges: others } }, upper: ground.slice(0, lowest + 1), dashes: dashed.flatMap(side => dashesOf(side, edges[side]!)) }
  }
  const layersOf: Layers['layersOf'] = (node, upper) => {
    const { look: { corners, edges }, at } = node, round = corners.some(Boolean) ? wornBy({ ...BARE, corners }, ink) : {}
    // They lie inside its border.
    const edge = (side: keyof typeof edges) => edges[side]?.width ?? 0, inside = at && { w: at.w - edge('left') - edge('right'), h: at.h - edge('top') - edge('bottom') }
    const pictured = (file: string, fit: Fit | 'repeat', once?: () => void) => shown(file, fit, [wears('ground', { ...COVERS, ...ofRoom({}), ...round }), 'aria-hidden'], once)
    return upper.toReversed().flatMap(paint => {
      if (paint.is === 'picture') return pictured(paint.picture, paint.fit)
      if (comesAgain(paint)) {
        const { svg, left, top } = drawnAgain(paint.is === 'tiles' ? { ...paint, x: paint.x - edge('left'), y: paint.y - edge('top') } : paint, inside), isShifted = left !== 0 || top !== 0
        const again = element('SvgXml', [`xml={${drawing({ svg, called: paint.is === 'tiles' ? 'tiles' : 'stripes', means: {} })}}`, 'width="100%"', 'height="100%"'])
        return element(use('View'), [wears('shade', { ...COVERS, ...round, ...(corners.some(Boolean) || isShifted ? { overflow: 'hidden' } : {}) })], isShifted ? element('View', [wears('shifted', { ...COVERS, top, left })], again) : again)
      }
      if (paint.is === 'tiles') {
        if (paint.size && paint.of.is === 'picture') missAt(node)('a picture in tiles of a size', 'They are as large as its file.', 'approximated')
        return paint.of.is === 'picture' ? pictured(paint.of.picture, 'repeat', () => missAt(node)('a drawing laid in tiles', 'It is there once.', 'approximated')) : []
      }
      return element(use('View'), [wears('shade', { ...COVERS, ...round, ...wornBy({ ...BARE, ground: [paint] }, ink) })])
    })
  }
  return { shown, parted, layersOf }
}
