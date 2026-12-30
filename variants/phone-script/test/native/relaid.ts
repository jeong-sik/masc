// Lays a screen out again from its tree alone, for tests: where everything
// comes to lie as it did, the tree says enough for a toolkit to do the same.
import type { Across, Edge, Edges, Free, Inset, Look, Node, Paint, Part, Row, Run, Screen, Sides, Size, Stack, Track, Type } from '../../src/native/screen.ts'

export const AT = 'data-at'
type Way = 'row' | 'column' | 'grid' | 'free'
const px = (n: number) => `${Math.round(n * 1000) / 1000}px`
const ENDS: Readonly<Record<string, string>> = { start: 'flex-start', end: 'flex-end', between: 'space-between', around: 'space-around', evenly: 'space-evenly' }
const said = (word: string) => ENDS[word] ?? word
const text = (words: string) => words.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;')
const share = ({ of, and = 0 }: Part) => (and ? `calc(${of * 100}% + ${px(and)})` : `${of * 100}%`)
const sides = ({ top, right, bottom, left }: Sides) => [top, right, bottom, left].map(px).join(' ')

const long = (size: Size) => (size.is === 'fixed' ? px(size.px) : size.is === 'part' ? share(size) : '100%')
const paint = (one: Paint): string => {
  switch (one.is) {
    case 'colour': return `linear-gradient(${one.colour}, ${one.colour})`
    case 'linear': return `${one.every ? 'repeating-' : ''}linear-gradient(${one.angle}deg, ${one.stops.map(s => `${s.colour} ${one.every ? px(s.at * one.every) : `${s.at * 100}%`}`).join(', ')})`
    case 'radial': return `radial-gradient(${one.circle ? 'circle ' : ''}at ${one.x * 100}% ${one.y * 100}%, ${one.stops.map(s => `${s.colour} ${s.at * 100}%`).join(', ')})`
    case 'picture': return 'none'
    case 'tiles': return `${paint(one.of)} ${px(one.x)} ${px(one.y)}${one.size ? ` / ${long(one.size.width)} ${long(one.size.height)}` : ''} ${one.across ? 'repeat' : 'no-repeat'} ${one.down ? 'repeat' : 'no-repeat'} border-box`
  }
}
const edge = (one: Edge | undefined) => (one ? `${px(one.width)} ${one.dashed ? 'dashed' : 'solid'} ${one.colour}` : '0 none')
function looks({ ground, edges, corners, shades, opacity, cuts, turn }: Look, turns: boolean): string[] {
  return [
    ...(ground.length ? [`background:${ground.map(paint).join(', ')}`] : []), `border-top:${edge(edges.top)}`, `border-right:${edge(edges.right)}`, `border-bottom:${edge(edges.bottom)}`, `border-left:${edge(edges.left)}`,
    ...(corners.some(Boolean) ? [`border-radius:${corners.map(px).join(' ')}`] : []), ...(opacity < 1 ? [`opacity:${opacity}`] : []), ...(cuts ? ['overflow:hidden'] : []),
    ...(shades.length ? [`box-shadow:${shades.map(s => `${s.inside ? 'inset ' : ''}${px(s.x)} ${px(s.y)} ${px(s.blur)} ${px(s.spread)} ${s.colour}`).join(', ')}`] : []),
    ...(turn && turns ? [`transform:translate(${px(turn.x)}, ${px(turn.y)}) rotate(${turn.degrees}deg) scale(${turn.scale})`, `transform-origin:${turn.about.x * 100}% ${turn.about.y * 100}%`] : []),
  ]
}
const type = (t: Type) => [
  `font:${t.italic ? 'italic ' : ''}${t.weight} ${px(t.size)}/${px(t.lead)} ${t.families.map(f => (/^[a-z-]+$/i.test(f) ? f : `'${f}'`)).join(', ')}`, `color:${t.ink}`, `letter-spacing:${px(t.tracking)}`, ...(t.stretch === 1 ? [] : [`font-stretch:${t.stretch * 100}%`]),
  ...(t.lined ? [`text-decoration:${t.lined.is === 'under' ? 'underline' : 'line-through'} ${t.lined.ink ?? ''}`] : []), ...(t.even ? ['font-variant-numeric:tabular-nums'] : []),
]
const run = (r: Run) => `<span style="${text([...type(r.type), ...(r.ground ? [`background:${r.ground}`] : []), ...(r.raised ? [`vertical-align:${px(r.raised)}`, 'line-height:0'] : [])].join(';'))}">${text(r.text)}</span>`

const track = (t: Track) => (t.is === 'fill' ? (t.share ? `minmax(0, ${t.share}fr)` : 'auto') : t.is === 'fixed' ? px(t.px) : t.is === 'part' ? share(t) : 'max-content')
const row = (r: Row) => (r.is === 'fixed' ? px(r.px) : `minmax(${r.least === undefined ? 'auto' : px(r.least)}, ${r.is === 'fill' ? `${r.share}fr` : 'auto'})`)
function sized(node: Node, way: Way, across: Across): string[] {
  const { width, height, least, most, ratio, self, apart, pushes } = node, one = (side: 'width' | 'height', size: Size): string[] => {
    const along = way === (side === 'width' ? 'row' : 'column')
    switch (size.is) {
      case 'fixed': return [`${side}:${px(size.px)}`, ...(along && !size.gives ? ['flex-shrink:0'] : [])]
      case 'part': return [`${side}:${share(size)}`]
      case 'hug': return along || way === 'free' ? [] : [`${way === 'grid' && side === 'width' ? 'justify' : 'align'}-self:${said((self ?? across) === 'stretch' ? 'start' : self ?? across)}`]
      case 'fill': return along ? [`flex:${size.share} 1 ${size.from === undefined ? '0px' : size.from === 'content' ? 'auto' : typeof size.from === 'number' ? px(size.from) : share(size.from)}`]
        // A cell that fills its room is no wider than that, whatever stands in it.
        : way === 'free' ? [] : way === 'grid' ? (side === 'width' ? ['min-width:0'] : []) : side === 'width' ? [`width:calc(100% - ${px(apart.left + apart.right)})`] : ['align-self:stretch']
    }
  }
  const margin = (side: keyof Sides) => (pushes[side] ? 'auto' : px(apart[side]))
  return [
    ...one('width', width), ...one('height', height), ...(least.width === undefined ? [] : [`min-width:${px(least.width)}`]), ...(least.height === undefined ? [] : [`min-height:${px(least.height)}`]),
    ...(most.width === undefined ? [] : [`max-width:${px(most.width)}`]), ...(most.height === undefined ? [] : [`max-height:${px(most.height)}`]), ...(ratio === undefined ? [] : [`aspect-ratio:${ratio}`]),
    `margin:${margin('top')} ${margin('right')} ${margin('bottom')} ${margin('left')}`,
  ]
}

/** Told from the edge of what it stands on, which a browser counts from the inside of. */
const inset = (at: Inset, edge: Edge | undefined) => ('px' in at ? px(at.px - (edge?.width ?? 0)) : `${at.part * 100}%`)
/** `turns` is left out where only the places are read: a page tells of what is turned by the box around it. */
export function laidAgain(screen: Screen, turns: boolean): string {
  const free = ({ from, node, held }: Free, z: number, edges: Edges = {}): string => element(node, 'free', 'start', [`position:${held ? 'fixed' : 'absolute'}`, `z-index:${z}`, ...Object.entries(from).map(([side, at]) => `${side}:${inset(at, edges[side as keyof Edges])}`)])
  const inner = (node: Node): readonly [styles: string[], held: string] => {
    switch (node.is) {
      case 'row': case 'column': return [
        ['display:flex', `flex-direction:${node.is}`, `gap:${px(node.is === 'row' ? node.wraps ?? 0 : node.gap)} ${px(node.is === 'row' ? node.gap : 0)}`, `justify-content:${said(node.along)}`, `align-items:${said(node.across)}`, ...(node.wraps === undefined ? [] : ['flex-wrap:wrap']), ...(node.scrolls ? ['overflow-x:auto'] : [])],
        heldIn(node.kids.map(kid => element(kid, node.is, node.across)), node),
      ]
      case 'grid': return [
        ['display:grid', `grid-template-columns:${node.columns.map(track).join(' ')}`, ...(node.rows ? [`grid-template-rows:${node.rows.map(row).join(' ')}`] : []), `gap:${px(node.gapY)} ${px(node.gapX)}`],
        node.cells.map(({ column, row, across, down, x, y, node: kid }) => element(kid, 'grid', 'start', [`grid-area:${row + 1} / ${column + 1} / span ${down} / span ${across}`, `justify-self:${x}`, `align-self:${y}`])).join(''),
      ]
      case 'words': return [
        ['display:block', ...(node.down ? [`align-content:${node.down}`] : []), ...type(node.runs[0]!.type), `text-align:${node.align}`, `white-space:${node.straight ? 'pre' : 'pre-line'}`, `word-break:${node.byWord ? 'keep-all' : 'normal'}`, `text-wrap-style:${node.balanced ? 'balance' : 'auto'}`, 'overflow-wrap:break-word'],
        node.runs.map(run).join(''),
      ]
      case 'drawing': return [['line-height:0'], node.svg]
      case 'picture': return [[], '']
      case 'field': return [[...type(node.type)], text(node.value || node.hint || ' ')]
    }
  }
  /** What is closed takes no room, and lies as it does once it is open. */
  function heldIn([title = '', ...rest]: readonly string[], { folds, gap, across }: Stack): string {
    if (folds !== 'closed') return [title, ...rest].join('')
    return `${title}<div style="height:0;margin-top:${px(-gap)}"><div style="display:flex;flex-direction:column;align-items:${said(across)};gap:${px(gap)};padding-top:${px(gap)}">${rest.join('')}</div></div>`
  }
  function element(node: Node, way: Way, across: Across, more: readonly string[] = []): string {
    const { mark, look, pad, over, under } = node, { edges } = look, [styles, held] = inner(node), inside = (side: keyof Sides) => Math.max(0, pad[side] - (edges[side]?.width ?? 0))
    const all = ['box-sizing:border-box', ...(more.some(s => s.startsWith('position')) ? [] : ['position:relative']), ...(under.length ? ['isolation:isolate'] : []), ...sized(node, way, across), ...looks(look, turns), `padding:${sides({ top: inside('top'), right: inside('right'), bottom: inside('bottom'), left: inside('left') })}`, ...styles, ...more]
    return `<div${mark === undefined ? '' : ` ${AT}="${mark}"`} style="${text(all.join(';'))}">${under.map(one => free(one, -1, edges)).join('')}${held}${over.map((one, i) => free(one, i + 1, edges)).join('')}</div>`
  }
  const { ground, lang, body, over, under } = screen
  return `<!doctype html><html lang="${lang}"><meta charset="utf-8"><style>*{margin:0;padding:0} svg{display:block;width:100%;height:100%} html{background:${ground}} body{position:relative;min-height:100vh;display:flex;flex-direction:column;align-items:stretch}</style><body>${under.map(one => free(one, -1)).join('')}${element(body, 'column', 'stretch')}${over.map((one, i) => free(one, i + 1)).join('')}</body></html>`
}
