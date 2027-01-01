// Lays a screen out again from its tree alone, for tests: where everything
// comes to lie as it did, the tree says enough for a toolkit to do the same.
import type { Area, LayoutBox } from '../../src/eyes/layout.ts'
import { around } from '../../src/native/areas.ts'
import { type Across, type Edge, type Edges, type Free, type Gift, type Inset, isStack, type Look, type Made, type Node, type Paint, type Part, type Row, type Run, type Screen, type Share, type Sides, type Size, type Stack, type Track, turned, type Type, withEach } from '../../src/native/screen.ts'
import { chosenIn, isChoice } from '../../src/native/seen.ts'
import { isWords } from '../../src/native/words.ts'

export const AT = 'data-at'

/** Nobody can ask a browser for the place of words that the styles write, or that a list shows. */
type Known = Area | undefined
const wordsIn = (box: LayoutBox): readonly Known[] => box.offers ? [undefined] : box.kids.flatMap(kid => (!isWords(kid) ? wordsIn(kid) : kid.at || kid.text.trim() ? [kid.at] : []))
/** Where every element lies, and the words in it, by the name that `named` reads off it. */
export function areas(box: LayoutBox, named: (box: LayoutBox) => string | undefined, all = new Map<string, Known>()): ReadonlyMap<string, Known> {
  const name = named(box), words = wordsIn(box), known = words.filter(one => one !== undefined)
  if (name !== undefined && box.at) { all.set(name, box.at); if (words.length) all.set(`the words of ${name}`, known.length === words.length ? around(known) : undefined) }
  for (const kid of box.kids) if (!isWords(kid)) areas(kid, named, all)
  return all
}
/** What came to lie elsewhere than on the page. */
export const awayFrom = (was: ReadonlyMap<string, Known>, is: ReadonlyMap<string, Known>): readonly string[] => [...is].flatMap(([mark, at]) => {
  const page = was.get(mark)
  if (!at || (!page && was.has(mark))) return []
  return page && (['x', 'y', 'w', 'h'] as const).every(side => Math.abs(at[side] - page[side]) <= 1) ? [] : [`${mark} ${JSON.stringify(page)} came to ${JSON.stringify(at)}`]
})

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
      case 'part': return [`${side}:${share(size)}`, ...(along && !size.gives ? ['flex-shrink:0'] : [])]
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
const inset = (at: Inset, edge: Edge | undefined) => ('px' in at ? px(at.px - (edge?.width ?? 0)) : share({ is: 'part', of: at.part, ...(at.and ? { and: at.and } : {}) }))
/** `turns` is left out where only the places are read: a page tells of what is turned by the box around it. A touch finds the same here as in an app, where nothing takes one in what lets it through with all that it holds. */
export function laidAgain(screen: Screen, turns: boolean): string {
  const free = ({ from, node, held }: Free, z: number, edges: Edges = {}): string => {
    const { width, height } = node, whole = [...(width.is === 'fill' && !(from.left && from.right) ? ['width:100%'] : []), ...(height.is === 'fill' && !(from.top && from.bottom) ? ['height:100%'] : [])]
    return element(node, 'free', 'start', [`position:${held ? 'fixed' : 'absolute'}`, `z-index:${z}`, ...whole, ...Object.entries(from).map(([side, at]) => `${side}:${inset(at, edges[side as keyof Edges])}`)])
  }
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
      // A control of the browser, as the page has it: what is in it is no word of the page.
      case 'field': return [[...type(node.type)], node.kind === 'check' || node.kind === 'one of' ? `<input type="${node.kind === 'check' ? 'checkbox' : 'radio'}" style="display:block">` : '<input style="display:block;width:100%;border:0;font:inherit">']
      // Only the body of a component has one, and no page.
      case 'slot': return [[], '']
    }
  }
  /** What is closed takes no room, and lies as it does once it is open. */
  function heldIn([title = '', ...rest]: readonly string[], { folds, gap, across }: Stack): string {
    if (folds !== 'closed') return [title, ...rest].join('')
    return `${title}<div style="height:0;margin-top:${px(-gap)}"><div style="display:flex;flex-direction:column;align-items:${said(across)};gap:${px(gap)};padding-top:${px(gap)}">${rest.join('')}</div></div>`
  }
  /** A list as the code for it says it: the words that are chosen, and as wide as a browser made it for all that it offers. */
  const closed = (node: Node): Node => (isChoice(node) ? { ...chosenIn(node, ''), ...(node.width.is === 'hug' && node.at ? { width: { is: 'fixed', px: node.at.w } } : {}) } : node)
  function element(given: Node, way: Way, across: Across, more: readonly string[] = []): string {
    const node = closed(given)
    const { mark, look, pad, over, under } = node, { edges } = look, [styles, held] = inner(node), inside = (side: keyof Sides) => Math.max(0, pad[side] - (edges[side]?.width ?? 0))
    const all = ['box-sizing:border-box', ...(more.some(s => s.startsWith('position')) ? [] : ['position:relative']), `pointer-events:${node.through === 'itself' ? 'none' : 'auto'}`, ...(under.length ? ['isolation:isolate'] : []), ...sized(node, way, across), ...looks(look, turns), `padding:${sides({ top: inside('top'), right: inside('right'), bottom: inside('bottom'), left: inside('left') })}`, ...styles, ...more]
    return `<div${mark === undefined ? '' : ` ${AT}="${mark}"`}${node.through === 'all' ? ' inert' : ''} style="${text(all.join(';'))}">${under.map(one => free(one, -1, edges)).join('')}${held}${over.map((one, i) => free(one, i + 1, edges)).join('')}</div>`
  }
  const { ground, lang, body, over, under } = screen
  return `<!doctype html><html lang="${lang}"><meta charset="utf-8"><style>*{margin:0;padding:0} svg{display:block;width:100%;height:100%} html{background:${ground}} body{position:relative;min-height:100vh;display:flex;flex-direction:column;align-items:stretch}</style><body>${under.map(one => free(one, -1)).join('')}${element(body, 'column', 'stretch')}${over.map((one, i) => free(one, i + 1)).join('')}</body></html>`
}

/** The screen as its components draw it: where a part is one of them, that one's body with what the place gives it. */
export function fromComponents(screen: Screen): Screen {
  const components = new Map(screen.components.map(one => [one.name, one]))
  const standing = (node: Node): Node => { const all = withEach(node, standing); return all.use?.is === undefined ? all : drawnAt(all, all.use.is, all.use.gives ?? {}, all.use.at) }
  /** The place says how it lies there, and the component all else. */
  function drawnAt({ width, height, apart, pushes, self }: Node, name: string, gives: Readonly<Record<string, Gift>>, at: string): Node {
    const { body, takes } = components.get(name)!
    const saidBy = (made: Made): string => made.map(piece => {
      if (typeof piece === 'string') return piece
      const gift = gives[piece.takes], taken = takes.find(one => one.name === piece.takes)
      return gift?.is === 'words' ? gift.text : gift?.is === 'number' ? String(gift.number) : taken && 'otherwise' in taken ? String(taken.otherwise) : ''
    }).join('')
    const shareOf = ({ takes: name, of }: Share): number => { const gift = gives[name]; return gift?.is === 'number' ? gift.number / of : 0 }
    const stateOf = (keeps: string | undefined) => { const gift = keeps === undefined ? undefined : gives[keeps]; return gift?.is === 'state' ? { text: gift.text, on: gift.on } : undefined }
    const passed = (gift: Gift): Gift => {
      switch (gift.is) {
        case 'words': return gift.made ? { is: 'words', text: saidBy(gift.made) } : gift
        case 'number': return gift.by ? { is: 'number', number: shareOf(gift.by) } : gift
        case 'state': return { ...gift, ...stateOf(gift.keeps) }
        case 'nodes': case 'action': return gift
      }
    }
    const put = (one: Node): Node => {
      const { use, mark, means: { made, by, does, ...means }, ...rest } = withEach(one, put), inside = mark === undefined ? {} : { mark: mark ? `${at}/${mark}` : at }
      const all = { ...rest, means: { ...means, ...(made ? { label: saidBy(made) } : {}), ...(by ? { done: shareOf(by) } : {}) } }
      if (use?.is !== undefined) return drawnAt({ ...all, ...inside } as Node, use.is, Object.fromEntries(Object.entries(use.gives ?? {}).map(([name, gift]) => [name, passed(gift)])), `${at}/${use.at}`)
      const node = { ...all, ...inside, ...(all.width.is === 'part' && all.width.by ? { width: { is: 'part', of: shareOf(all.width.by) } } : {}) } as Node
      if (node.is === 'words') return { ...node, runs: node.runs.map(run => (run.made ? { ...run, text: saidBy(run.made) } : run)) }
      if (node.is === 'field') { const has = stateOf(node.keeps); return { ...node, ...(node.made ? { hint: saidBy(node.made) } : {}), ...(node.offers ? { offers: node.offers.map(one => (one.made ? { ...one, text: saidBy(one.made) } : one)) } : {}), ...(has ? { value: has.text, on: has.on } : {}) } }
      return isStack(node) ? { ...node, kids: node.kids.flatMap(kid => { if (kid.is !== 'slot') return [kid]; const gift = gives[kid.takes]; return gift?.is === 'nodes' ? gift.nodes : [] }) } : node
    }
    const { self: own, ...drawn } = put(body)
    return { ...drawn, width, height, apart, pushes, ...(self === undefined ? {} : { self }) } as Node
  }
  return turned({ ...screen, components: [] }, standing)
}
