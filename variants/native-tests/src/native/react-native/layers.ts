// What of a look is a view of its own in React Native: a picture behind
// something, what comes again and again, and dashes that are not on every side.
import type { Code } from '../code.ts'
import { BARE, type Drawing, type Edge, type Fit, type Node, type Paint, type Sides, type Size } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { comesAgain, drawnAgain } from './again.ts'
import { element, giving, type Style } from './code.ts'
import { type Sheet, wearing } from './sheet.ts'
import { type Ink, isEven, wornBy } from './style.ts'

/** What shows a picture: a file that the app loads, or the text of a drawing. */
export type Shown = { readonly is: 'file'; readonly source: string } | { readonly is: 'drawing'; readonly xml: string }
interface Names { readonly ink: Ink; readonly drawing: (drawing: Pick<Drawing, 'svg' | 'called' | 'means'>) => string; readonly picture: (file: string) => Shown }

export const PLACES = ['top', 'right', 'bottom', 'left'] as const
/** The line above or below at each corner, and the one beside it, as `corners` has them. */
const MEETING = [['top', 'left'], ['top', 'right'], ['bottom', 'right'], ['bottom', 'left']] as const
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
  readonly shown: (file: string, fit: Fit, given: readonly (string | false | undefined)[]) => Code
  readonly parted: <N extends Node>(node: N) => Parted<N>
  readonly layersOf: (node: Node, upper: readonly Paint[]) => Code
}
export function layering({ styled, use }: Sheet, { ink, drawing, picture }: Names, missAt: (node: Node) => Miss): Layers {
  const wears = (called: string, style: Style) => wearing(styled(called, style))
  const shown: Layers['shown'] = (file, fit, given) => {
    const one = picture(file)
    if (one.is === 'file') return element(use('Image'), [`source={${one.source}}`, ...given, fit !== 'cover' && `resizeMode="${RESIZE[fit]}"`])
    return element(use('View'), given, element('SvgXml', [`xml={${one.xml}}`, 'width="100%"', 'height="100%"', `preserveAspectRatio="${KEEPS[fit]}"`]))
  }
  /** iOS draws dashes only on a view that has them on every side, so one side is cut out of such a view. */
  const dashesOf = (side: keyof Sides, { width, colour }: Edge): Code => {
    const [long, ends] = side === 'top' || side === 'bottom' ? ['height', ['left', 'right']] as const : ['width', ['top', 'bottom']] as const, at = (px: number): Style => ({ position: 'absolute', [side]: 0, ...Object.fromEntries(ends.map(end => [end, px])) })
    return element(use('View'), [wears('dashes', { ...at(0), [long]: width, overflow: 'hidden' })], element('View', [wears('dash', { ...at(-width), [long]: 4 * width, borderWidth: width, borderStyle: 'dashed', borderColor: ink(colour) })]))
  }
  const parted: Layers['parted'] = node => {
    const { ground, edges, corners } = node.look, lowest = ground.findLastIndex(paint => paint.is === 'picture' || paint.is === 'tiles' || comesAgain(paint)), dashed = isEven(edges) ? [] : PLACES.filter(side => edges[side]?.dashed)
    // It looks for the place where such a line ends on one that goes straight down, for which its sum has no answer.
    if (MEETING.some(([side, beside], i) => edges[side] && !edges[beside] && corners[i]! > edges[side].width)) missAt(node)('a line that ends in a round corner', 'React Native ends it before the corner does.', 'approximated')
    if (lowest < 0 && !dashed.length) return { node, upper: [], dashes: [] }
    // What it keeps free inside has room for them already.
    const others = Object.fromEntries(Object.entries(edges).filter(([side]) => !dashed.some(one => one === side)))
    return { node: { ...node, look: { ...node.look, ground: ground.slice(lowest + 1), edges: others } }, upper: ground.slice(0, lowest + 1), dashes: dashed.flatMap(side => dashesOf(side, edges[side]!)) }
  }
  const layersOf: Layers['layersOf'] = (node, upper) => {
    const { look: { corners, edges }, at } = node, round = corners.some(Boolean) ? wornBy({ ...BARE, corners }, ink) : {}
    // They lie inside its border.
    const edge = (side: keyof typeof edges) => edges[side]?.width ?? 0, inside = at && { w: at.w - edge('left') - edge('right'), h: at.h - edge('top') - edge('bottom') }
    const pictured = (file: string, fit: Fit) => shown(file, fit, [wears('ground', { ...COVERS, ...ofRoom({}), ...round }), 'aria-hidden'])
    const tiled = (name: string, { size, file, x, y, across, down }: Extract<Paint, { is: 'tiles' }>): Code => {
      const one = picture(name), miss = missAt(node)
      if (one.is === 'drawing') { miss('a drawing laid in tiles', 'It is there once.', 'approximated'); return pictured(name, 'none') }
      // What a browser cannot read it does not show.
      if (!file) return []
      if (size && [size.width, size.height].some(side => side.is !== 'fixed')) miss('a picture in tiles that go with the width of the screen', 'They are as large as on this one.', 'approximated')
      const long = (side: Size, whole: number) => (side.is === 'fixed' ? side.px : side.is === 'part' ? side.of * whole + (side.and ?? 0) : whole), [w, h] = size ? [long(size.width, inside?.w ?? 0), long(size.height, inside?.h ?? 0)] : [file.w, file.h]
      // The first of them begins inside the border here, and at the edge there.
      const from = (place: number, side: number, again: boolean) => (again ? ((place % side) + side) % side : place), left = from(x - edge('left'), w, across), top = from(y - edge('top'), h, down)
      return element(use('Tiles'), [`source={${one.source}}`, giving('file', { width: file.w, height: file.h }), w !== file.w && giving('width', w), h !== file.h && giving('height', h), left !== 0 && giving('x', left), top !== 0 && giving('y', top), !across && 'across={false}', !down && 'down={false}', wears('ground', { ...COVERS, ...round }), 'aria-hidden'])
    }
    return upper.toReversed().flatMap(paint => {
      if (paint.is === 'picture') return pictured(paint.picture, paint.fit)
      if (comesAgain(paint)) {
        const { svg, left, top } = drawnAgain(paint.is === 'tiles' ? { ...paint, x: paint.x - edge('left'), y: paint.y - edge('top') } : paint, inside), isShifted = left !== 0 || top !== 0
        const again = element('SvgXml', [`xml={${drawing({ svg, called: paint.is === 'tiles' ? 'tiles' : 'stripes', means: {} })}}`, 'width="100%"', 'height="100%"'])
        return element(use('View'), [wears('shade', { ...COVERS, ...round, ...(corners.some(Boolean) || isShifted ? { overflow: 'hidden' } : {}) })], isShifted ? element('View', [wears('shifted', { ...COVERS, top, left })], again) : again)
      }
      if (paint.is === 'tiles') return paint.of.is === 'picture' ? tiled(paint.of.picture, paint) : []
      return element(use('View'), [wears('shade', { ...COVERS, ...round, ...wornBy({ ...BARE, ground: [paint] }, ink) })])
    })
  }
  return { shown, parted, layersOf }
}
