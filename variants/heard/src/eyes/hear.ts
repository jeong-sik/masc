// What a screen reader gets of a page as it is laid out now. Chromium keeps
// that as a tree of its own: the role and the name of everything, in the order
// in which it is read. It is asked for that here, and each thing in it is tied
// to the mark of its element. Nothing of it is reckoned anew.
import { MARK } from '../expand.ts'
import { isStop } from './able.ts'
import type { Page } from './browser.ts'

/** One thing that is read out, with all that is read out in it. */
export interface Heard {
  /** Its role in ARIA, such as `heading`. What has none there has a word of Chromium's, such as `StaticText` for a text. */
  readonly role: string
  /** What it is called, or what the text says. */
  readonly name: string
  /** What gives it this name: an attribute such as `placeholder`, `labelfor`, `contents`. */
  readonly by: string | undefined
  /** The mark of its element, or of the nearest one around it that has one. What stands in the page itself is at `body`. */
  readonly at: string
  /** The tag of its element in small letters, where it is that of the mark. */
  readonly tag: string | undefined
  /** The role that its author wrote. */
  readonly asks: string | undefined
  /** The language that it is read in, as it is written on the page. */
  readonly lang: string
  /** Of a heading. */
  readonly level: number | undefined
  /** The keyboard comes to it, or a script can bring it there. */
  readonly reached: boolean
  /** What is said of it beside its name, such as `checked`. */
  readonly is: readonly string[]
  /** What stands in a field. */
  readonly value: string | undefined
  readonly inside: readonly Heard[]
}
/** An element that the keyboard stops at. Those with the lowest number above 0 come first, whatever their place, and those with 0 last. */
export interface Stop { readonly at: string; readonly turn: number }
export interface Hearing { readonly heard: readonly Heard[]; readonly stops: readonly Stop[] }

// -- As the browser hands it over. --

interface Said { readonly value?: unknown }
interface Source { readonly type: string; readonly value?: Said; readonly attribute?: string; readonly nativeSource?: string; readonly superseded?: boolean }
interface Node {
  readonly nodeId: string; readonly parentId?: string; readonly childIds?: readonly string[]; readonly backendDOMNodeId?: number; readonly ignored: boolean
  readonly role?: Said; readonly name?: Said & { readonly sources?: readonly Source[] }; readonly value?: Said; readonly properties?: readonly { readonly name: string; readonly value: Said }[]
}
/** The nodes of a page in the order of their markup, each with the number that it has in the tree too. Texts are numbers of `strings`, and -1 is an empty one. */
type Snapshot = {
  readonly strings: readonly string[]
  readonly documents: readonly { readonly nodes: { readonly parentIndex: readonly number[]; readonly nodeName: readonly number[]; readonly backendNodeId: readonly number[]; readonly attributes: readonly (readonly number[])[] } }[]
}

/** What stands on an element, or on what holds it. */
type Place = Pick<Heard, 'at' | 'tag' | 'asks' | 'lang'>
const NOWHERE: Place = { at: 'body', tag: undefined, asks: undefined, lang: '' }
function placesIn({ strings, documents: [page] }: Snapshot): ReadonlyMap<number, Place> {
  if (!page) return new Map()
  const all: Place[] = [], { parentIndex, nodeName, backendNodeId, attributes } = page.nodes, [marks, roles, langs] = [MARK, 'role', 'lang'].map(name => strings.indexOf(name))
  for (const [i, own] of attributes.entries()) {
    const around = all[parentIndex[i] ?? -1] ?? NOWHERE
    const read = (name: number | undefined): string | undefined => { for (let k = 0; k < own.length; k += 2) if (own[k] === name) return strings[own[k + 1]!] ?? ''; return undefined }
    const mark = read(marks)
    all.push({ at: mark ?? around.at, tag: mark === undefined ? undefined : strings[nodeName[i]!]?.toLowerCase(), asks: read(roles), lang: read(langs) ?? around.lang })
  }
  return new Map(backendNodeId.map((number, i) => [number, all[i]!]))
}

/** What a reader says beside the name, by the property that asks for it. */
const SAID: Readonly<Record<string, string>> = {
  'disabled true': 'disabled', 'checked true': 'checked', 'checked mixed': 'partly checked', 'pressed true': 'pressed', 'selected true': 'selected',
  'expanded true': 'open', 'expanded false': 'closed', 'required true': 'required', 'invalid true': 'wrong',
}
/** What is in these the browser draws itself, and their name and their value say it. */
const CLOSED = /^(input|select|textarea|video|audio|meter|progress)$/

/** Ties the tree to the page. What is not read out gives way to what is in it. */
function tied(nodes: readonly Node[], snapshot: Snapshot): Heard[] {
  const byId = new Map(nodes.map(n => [n.nodeId, n])), places = placesIn(snapshot), whole: Heard[] = [], first = nodes.find(n => n.parentId === undefined)
  // By a list, since a page can nest deeper than a function can call itself.
  const left: { readonly id: string; readonly into: Heard[]; readonly around: Place }[] = first ? [{ id: first.nodeId, into: whole, around: NOWHERE }] : []
  for (let next = left.pop(); next; next = left.pop()) {
    const n = byId.get(next.id), own = places.get(n?.backendDOMNodeId ?? -1), place = own ?? { ...next.around, tag: undefined, asks: undefined }, role = String(n?.role?.value ?? '')
    let { into } = next
    // A box that the browser puts around something, as in `details`, is no part of the page. A text that it puts there is read out.
    if (n && !n.ignored && role !== 'RootWebArea' && role !== 'InlineTextBox' && (own || role === 'StaticText')) {
      const inside: Heard[] = [], has = (name: string) => n.properties?.find(p => p.name === name)?.value.value, named = n.name?.sources?.find(s => !s.superseded && s.value?.value), level = has('level')
      into.push({
        ...place, role, name: String(n.name?.value ?? '').replace(/\s+/g, ' '), by: named && (named.nativeSource ?? named.attribute ?? named.type), level: typeof level === 'number' ? level : undefined,
        reached: has('focusable') === true, is: (n.properties ?? []).flatMap(p => SAID[`${p.name} ${String(p.value.value)}`] ?? []), value: n.value?.value === undefined ? undefined : String(n.value.value), inside,
      })
      into = inside
    }
    if (!CLOSED.test(place.tag ?? '')) for (const id of (n?.childIds ?? []).toReversed()) left.push({ id, into, around: place })
  }
  return whole
}

/** Runs inside the page. */
function stopsIn(MARK: string): Stop[] {
  // While a dialog holds the screen, the keyboard stays in it.
  const holds = [...document.querySelectorAll(':modal')].at(-1) ?? document.body
  return [...document.body.querySelectorAll<HTMLElement>(`[${MARK}]`)].filter(e => holds.contains(e) && isStop(e) && e.checkVisibility({ visibilityProperty: true }))
    .map(e => ({ at: e.getAttribute(MARK)!, turn: e.tabIndex }))
}
stopsIn.uses = [isStop]

export async function hear(page: Pick<Page, 'call' | 'run'>): Promise<Hearing> {
  const stops = await page.run(stopsIn, MARK)
  const { nodes } = await page.call('Accessibility.getFullAXTree') as { readonly nodes: readonly Node[] }
  const snapshot = await page.call('DOMSnapshot.captureSnapshot', { computedStyles: [] }) as Snapshot
  // Else the browser keeps the tree, and changes it with everything that is drawn from now on.
  await page.call('Accessibility.disable')
  return { heard: tied(nodes, snapshot), stops }
}

/** All that is read out, in the order of reading. What holds something comes before it, and what `closes` holds is left out. */
export function* throughout(all: readonly Heard[], closes: (one: Heard) => boolean = () => false): Generator<Heard> {
  const left = all.toReversed()
  for (let one = left.pop(); one; one = left.pop()) { yield one; if (!closes(one)) for (const next of one.inside.toReversed()) left.push(next) }
}
