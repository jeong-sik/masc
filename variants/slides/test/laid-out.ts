// Pages as a browser tells of them once they are laid out, made by hand, so that what is read from them needs no browser.
import type { Beside, Turned } from '../src/carry/slides/beside.ts'
import { fontOf, type Laid, PROPERTIES, type Property, type Read, type Snapshot, treeOf } from '../src/carry/slides/read.ts'

type Four = readonly [x: number, y: number, width: number, height: number]
export interface Made {
  readonly name: string
  /** What is not said has its usual value. */
  readonly style?: Partial<Readonly<Record<Property, string>>>
  readonly box?: Four
  /** Whether it holds all that is in it together. */
  readonly context?: boolean
  readonly attributes?: Readonly<Record<string, string>>
  /** Words by themselves are one line. */
  readonly inside?: readonly (Made | Run | string)[]
}
/** `shown` is what a browser makes of the source, and each piece begins and is as long as a snapshot has it. */
interface Run { readonly source: string; readonly shown?: string; readonly pieces: readonly (readonly [from: number, length: number, box: Four])[] }

const USUAL: Readonly<Record<Property, string>> = {
  display: 'block', position: 'static', float: 'none', order: '0', 'z-index': 'auto', visibility: 'visible', opacity: '1', content: 'normal', 'overflow-x': 'visible', 'overflow-y': 'visible', contain: 'none', 'will-change': 'auto', filter: 'none', 'backdrop-filter': 'none',
  'background-color': 'rgba(0, 0, 0, 0)', 'background-image': 'none', 'background-size': 'auto', 'background-position-x': '0%', 'background-position-y': '0%', 'background-repeat': 'repeat', 'background-origin': 'padding-box', 'background-clip': 'border-box', 'background-attachment': 'scroll', 'background-blend-mode': 'normal',
  'padding-top': '0px', 'padding-right': '0px', 'padding-bottom': '0px', 'padding-left': '0px', 'border-top-width': '0px', 'border-right-width': '0px', 'border-bottom-width': '0px', 'border-left-width': '0px', 'border-top-style': 'none', 'border-right-style': 'none', 'border-bottom-style': 'none', 'border-left-style': 'none',
  'border-top-color': 'rgb(17, 17, 17)', 'border-right-color': 'rgb(17, 17, 17)', 'border-bottom-color': 'rgb(17, 17, 17)', 'border-left-color': 'rgb(17, 17, 17)', 'border-top-left-radius': '0px', 'border-top-right-radius': '0px', 'border-bottom-right-radius': '0px', 'border-bottom-left-radius': '0px',
  'border-image-source': 'none', 'border-collapse': 'separate', 'box-decoration-break': 'slice', 'box-shadow': 'none', 'outline-style': 'none', 'outline-width': '0px', 'outline-color': 'rgb(17, 17, 17)', 'outline-offset': '0px',
  color: 'rgb(17, 17, 17)',
  'font-family': 'Plain', 'font-size': '20px', 'font-weight': '400', 'font-style': 'normal', 'font-stretch': '100%', 'font-variant-caps': 'normal', 'font-variant-numeric': 'normal', 'font-feature-settings': 'normal', 'font-variation-settings': 'normal',
  'letter-spacing': 'normal', 'word-spacing': '0px', 'text-transform': 'none', 'text-align': 'start', direction: 'ltr', 'writing-mode': 'horizontal-tb', 'text-overflow': 'clip', '-webkit-line-clamp': 'none', '-webkit-text-fill-color': 'rgb(17, 17, 17)', 'text-emphasis-style': 'none',
  '-webkit-text-stroke-width': '0px', '-webkit-text-stroke-color': 'rgb(17, 17, 17)', 'text-shadow': 'none', stroke: 'none', 'stroke-width': '1px', 'stroke-opacity': '1',
  'text-decoration-line': 'none', 'text-decoration-style': 'solid', 'text-decoration-color': 'rgb(17, 17, 17)', 'text-decoration-thickness': 'auto', 'text-underline-offset': 'auto', 'text-anchor': 'start', fill: 'rgb(0, 0, 0)', 'fill-opacity': '1',
}
const NOWHERE: Four = [0, 0, 0, 0]

/** The number of each element is its place among them, as on a page. */
function snapshotOf(root: Made): Snapshot {
  const strings: string[] = [], word = (text: string) => { const at = strings.indexOf(text); return at < 0 ? strings.push(text) - 1 : at }, NONE = -1
  const parentIndex: number[] = [], nodeName: number[] = [], nodeValue: number[] = [], attributes: number[][] = [], beside: { index: number[]; value: number[] } = { index: [], value: [] }
  const nodeIndex: number[] = [], styles: number[][] = [], bounds: number[][] = [], text: number[] = [], contexts: number[] = [], layoutIndex: number[] = [], places: number[][] = [], start: number[] = [], length: number[] = []
  let count = 0
  const node = (name: string, up: number, value = '', says: Readonly<Record<string, string>> = {}) => { parentIndex.push(up); nodeName.push(word(name)); nodeValue.push(word(value)); attributes.push(Object.entries(says).flat().map(word)); return nodeName.length - 1 }
  const box = (at: number, style: Made['style'], place: Four, shown?: string) => { nodeIndex.push(at); styles.push(PROPERTIES.map(name => word(style?.[name] ?? USUAL[name]))); bounds.push([...place]); text.push(shown === undefined ? NONE : word(shown)); return nodeIndex.length - 1 }
  const add = (one: Made, up: number) => {
    const isBeside = one.name.startsWith('::'), { style, box: place = NOWHERE, inside = [] } = one, at = node(one.name, up, '', isBeside ? {} : { 'data-nth': String(count++), ...one.attributes }), laid = box(at, style, place)
    if (isBeside) { beside.index.push(at); beside.value.push(word(one.name.slice(2))) }
    if (one.context) contexts.push(laid)
    const made = inside.filter(e => typeof e !== 'string' && 'name' in e), isLate = (e: Made) => !e.name.startsWith('::')
    // A browser tells first of what stands beside an element.
    for (const e of made) if (!isLate(e)) add(e, at)
    for (const e of inside) {
      if (typeof e !== 'string' && 'name' in e) { if (isLate(e)) add(e, at); continue }
      const run: Run = typeof e === 'string' ? { source: e, pieces: [[0, e.length, place]] } : e, words = box(isBeside ? at : node('#text', at, run.source), style, place, run.shown ?? run.source)
      for (const [from, long, where] of run.pieces) { layoutIndex.push(words); places.push([...where]); start.push(from); length.push(long) }
    }
  }
  add(root, NONE)
  return { strings, documents: [{ nodes: { parentIndex, nodeName, nodeValue, attributes, pseudoType: beside }, layout: { nodeIndex, styles, bounds, text, stackingContexts: { index: contexts } }, textBoxes: { layoutIndex, bounds: places, start, length } }] }
}

/** Letters stand as far above their baseline as three quarters of their size. */
export const ABOVE = 0.75
const listed = (one: Laid): readonly Laid[] => [one, ...one.inside.flatMap(listed)]
export function laidOut(root: Made, turned: readonly Turned[] = [], beside: Partial<Beside> = {}): Read {
  const tree = treeOf(snapshotOf(root), turned, { broken: [], zoomed: [], drawn: [], carved: [], canvas: '', lent: true, ...beside }), all = listed(tree.root)
  const paints = all.flatMap(one => PROPERTIES.flatMap(property => [...one.style(property).matchAll(/rgba?\((\d+), (\d+), (\d+)(?:, ([\d.]+))?\)/g)])).map(([colour, r, g, b, alpha = '1']) => [colour, { colour: Buffer.from([r, g, b].map(Number)).toString('hex').toUpperCase(), alpha: Number(alpha) }] as const)
  return { ...tree, above: new Map(all.map(one => [fontOf(one), ABOVE * Number.parseFloat(one.style('font-size')) * one.zoom])), paintOf: colour => new Map(paints).get(colour)!, canvas: { colour: 'FFFFFF', alpha: 1 }, draws: () => false }
}
