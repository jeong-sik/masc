// The elements of a sheet, as its author wrote it. One is pointed at by its
// place in one version of the text: e12 is the twelfth that somebody wrote.
// Nothing is written into the sheet for this, so what its author remembers of
// it stays true. A change touches the letters it names and no others.
import { type DefaultTreeAdapterTypes as Tree, parse } from 'parse5'

/** Holds the mark of an element in the copy that is drawn. */
export const MARK = 'data-n'

interface Span { readonly from: number; readonly to: number }
export interface Element extends Span {
  readonly mark: string
  readonly tag: string
  /** What lies between its two tags; an element such as img has none. */
  readonly inside: Span | undefined
  /** The mark of the element that holds it. */
  readonly holder: string | undefined
}

/** They hold no words or pictures of their own, or are not drawn at all. */
const PLAIN = new Set(['html', 'head', 'body', 'title', 'meta', 'link', 'base', 'style', 'script', 'template', 'br', 'wbr', 'source', 'track', 'col', 'colgroup', 'option'])

type Found = Omit<Element, 'mark' | 'holder'> & { readonly parent: Found | undefined }

/** Every element that somebody wrote, in the order of the text. */
export function elements(source: string): Element[] {
  const found = new Map<number, Found>()
  const visit = (node: Tree.ParentNode, parent: Found | undefined) => {
    for (const child of node.childNodes) {
      if (!('tagName' in child)) continue
      const at = child.sourceCodeLocation, start = at?.startTag
      let here = parent
      // The parser adds elements that nobody wrote, such as tbody, and can
      // set one that was closed out of order twice.
      if (at && start && !found.has(at.startOffset)) {
        here = { tag: child.tagName, parent, from: at.startOffset, to: at.endOffset, inside: at.endTag ? { from: start.endOffset, to: at.endTag.startOffset } : undefined }
        if (!PLAIN.has(child.tagName)) found.set(at.startOffset, here)
        else here = parent
      }
      // A drawing is one thing. Its strokes are changed inside it.
      if (child.tagName !== 'svg') visit(child, here)
    }
  }
  visit(parse(source, { sourceCodeLocationInfo: true, scriptingEnabled: false }), undefined)
  const all = [...found.values()].sort((a, b) => a.from - b.from), marks = new Map(all.map((one, i) => [one, `e${i + 1}`]))
  return all.map(one => ({ tag: one.tag, from: one.from, to: one.to, inside: one.inside, mark: marks.get(one)!, holder: one.parent && marks.get(one.parent) }))
}

/** The copy that is drawn, in which every element carries its mark. */
export function marked(source: string): string {
  let text = '', done = 0
  for (const { mark, tag, from } of elements(source)) {
    const named = from + 1 + tag.length
    text += `${source.slice(done, named)} ${MARK}="${mark}"`
    done = named
  }
  return text + source.slice(done)
}

export type Where = 'before' | 'after' | 'first' | 'last'
export type Edit =
  /** Exact text that stands once in the element, or in the whole sheet. */
  | { readonly kind: 'swap'; readonly in: string | undefined; readonly old: string; readonly new: string }
  | { readonly kind: 'put'; readonly html: string; readonly where: Where; readonly of: string }
  | { readonly kind: 'move'; readonly mark: string; readonly where: Where; readonly of: string }
  | { readonly kind: 'remove'; readonly mark: string }

export type Edited =
  | {
    readonly ok: true
    readonly source: string
    /** The elements that are in both texts, by their marks before and after. */
    readonly marks: readonly (readonly [string, string])[]
    /** What was put, moved or written anew, by its mark after the change. What was removed has none, and a change of a style sheet is in no element. */
    readonly edited: readonly string[]
  }
  | { readonly ok: false; readonly edit: number; readonly why: string }

class Refusal extends Error {}
const refuse = (why: string): never => { throw new Refusal(why) }

const named = (all: readonly Element[], mark: string): Element =>
  all.find(e => e.mark === mark) ?? refuse(`there is no element ${mark}`)

/** The markup of one element as it is written. */
export function read(source: string, mark: string): string | undefined {
  const e = elements(source).find(one => one.mark === mark)
  return e && source.slice(e.from, e.to)
}

const within = (inner: Span, outer: Span) => inner.from >= outer.from && inner.to <= outer.to

/** A piece of the text that becomes another. `moved` is where its letters came from. */
interface Change extends Span { readonly text: string; readonly moved: Span | undefined }

function changesOf(source: string, all: readonly Element[], edit: Edit): Change[] {
  const place = (where: Where, of: string): number => {
    const e = named(all, of)
    switch (where) {
      case 'before': return e.from
      case 'after': return e.to
      case 'first': return (e.inside ?? refuse(`nothing goes inside ${of}, which is a ${e.tag}`)).from
      case 'last': return (e.inside ?? refuse(`nothing goes inside ${of}, which is a ${e.tag}`)).to
    }
  }
  switch (edit.kind) {
    case 'swap': {
      const scope: Span = edit.in === undefined ? { from: 0, to: source.length } : named(all, edit.in), where = edit.in ?? 'the sheet'
      if (!edit.old) refuse('the old text is empty; use put to add something')
      const at = source.slice(scope.from, scope.to).indexOf(edit.old)
      if (at < 0) refuse(`"${edit.old.slice(0, 60)}" is not in ${where}`)
      if (source.slice(scope.from + at + 1, scope.to).includes(edit.old)) refuse(`"${edit.old.slice(0, 60)}" is in ${where} more than once; name a smaller element or give more of the text`)
      const from = scope.from + at
      return [{ from, to: from + edit.old.length, text: edit.new, moved: undefined }]
    }
    case 'put': { const at = place(edit.where, edit.of); return [{ from: at, to: at, text: edit.html, moved: undefined }] }
    case 'move': {
      const e = named(all, edit.mark), at = place(edit.where, edit.of)
      if (at > e.from && at < e.to) refuse(`${edit.mark} cannot go inside itself`)
      return [{ from: e.from, to: e.to, text: '', moved: undefined }, { from: at, to: at, text: source.slice(e.from, e.to), moved: e }].sort((a, b) => a.from - b.from || a.to - b.to)
    }
    case 'remove': { const e = named(all, edit.mark); return [{ from: e.from, to: e.to, text: '', moved: undefined }] }
  }
}

interface Version {
  readonly source: string
  /** Those that are left of the version it started from, with their first marks. */
  readonly left: readonly Element[]
  /** Where the changes so far have written. */
  readonly written: readonly Span[]
}

/** The part of a change that is not the same before and after. */
function core({ from, to, text }: Change, source: string): Span & { readonly text: string } {
  const old = source.slice(from, to), most = Math.min(old.length, text.length)
  let start = 0, end = 0
  while (start < most && old[start] === text[start]) start++
  while (end < most - start && old.at(-1 - end) === text.at(-1 - end)) end++
  return { from: from + start, to: to - end, text: text.slice(start, text.length - end) }
}

function applied({ source, left, written }: Version, edit: Edit): Version {
  const changes = changesOf(source, left, edit), starts = new Map<Change, number>()
  let text = '', done = 0
  for (const c of changes) { text += source.slice(done, c.from); starts.set(c, text.length); text += c.text; done = c.to }
  text += source.slice(done)

  const fresh = elements(text), byPlace = new Map(fresh.map(e => [e.from, e])), kept = new Map<Element, Element>()
  const astray = (why: string): never => refuse(`the new markup does not close what it opens: ${why}`)
  for (const e of left) {
    const carried = changes.find(c => c.moved && within(e, c.moved)), over = changes.find(c => c.from < c.to && e.from >= c.from && e.from < c.to)
    // What the change names whole is gone. What only begins in it, such as an
    // opening tag that was written anew, is matched below.
    if (over && !carried) continue
    const at = carried ? starts.get(carried)! + e.from - carried.moved!.from : e.from + changes.reduce((n, c) => (c.to <= e.from ? n + c.text.length - (c.to - c.from) : n), 0)
    const after = byPlace.get(at)
    if (after?.tag !== e.tag) return astray(`${e.mark} would be gone`)
    kept.set(e, after)
  }
  for (const c of changes) {
    if (c.from === c.to || edit.kind !== 'swap') continue
    const start = starts.get(c)!, end = start + c.text.length
    const before = left.filter(e => e.from >= c.from && e.from < c.to && e.to > c.to), now = fresh.filter(e => e.from >= start && e.from < end && e.to > end)
    const added = now.length > before.length ? now.find((e, i) => e.tag !== before[i]?.tag) : undefined
    if (added) astray(`a new ${added.tag} would hold what follows it`)
    before.forEach((e, i) => { if (now[i]?.tag !== e.tag) astray(`${e.mark} would be gone`); kept.set(e, now[i]!) })
  }
  // Markup that closes more or less than it opens would carry its neighbours
  // along. What the change did not name must stand where it stood.
  const first = new Map([...kept].map(([e, after]) => [after.mark, e.mark])), holderOf = (after: Element) => after.holder && (first.get(after.holder) ?? 'something new')
  for (const [e, after] of kept) {
    const holder = holderOf(after)
    if (holder !== e.holder && !(edit.kind === 'move' && e.mark === edit.mark)) astray(`${e.mark} would stand in ${holder ?? 'the page itself'}`)
  }
  // An element that was written out again with something else in it is still that element.
  const cores = changes.map(c => ({ change: c, core: core(c, source) }))
  if (edit.kind === 'swap') for (const e of left) for (const { change, core } of cores) {
    if (kept.has(e) || e.from < change.from || e.from >= change.to) continue
    const start = starts.get(change)!, at = e.from < core.from ? start + e.from - change.from : e.from >= core.to ? start + change.text.length - (change.to - e.from) : -1, after = byPlace.get(at)
    if (after?.tag === e.tag) { kept.set(e, after); first.set(after.mark, e.mark) }
  }
  /** Where the writing of an earlier change is now. */
  const follow = (place: Span): Span => {
    const carried = changes.find(c => c.moved && within(place, c.moved)), by = carried && starts.get(carried)! - carried.moved!.from
    if (by !== undefined) return { from: place.from + by, to: place.to + by }
    const now = (at: number, end: boolean): number => {
      const over = changes.find(c => c.from < at && at < c.to)
      if (over) return starts.get(over)! + (end ? over.text.length : 0)
      return at + changes.reduce((n, c) => (c.to < at || (c.to === at && (c.from < c.to || !end)) ? n + c.text.length - (c.to - c.from) : n), 0)
    }
    const from = now(place.from, false)
    return { from, to: Math.max(from, now(place.to, true)) }
  }
  return {
    source: text,
    left: [...kept].map(([e, after]) => ({ ...after, mark: e.mark, holder: holderOf(after) })),
    written: [...written.map(follow), ...cores.flatMap(({ change, core }) => {
      const from = starts.get(change)! + core.from - change.from
      return core.text || edit.kind === 'swap' ? [{ from, to: from + core.text.length }] : []
    })],
  }
}

const STYLES = /<style\b[^>]*>[^]*?<\/style\s*>/gi

/** The elements that lie whole in one of these places, or else the one that holds the place. */
function markedIn(source: string, all: readonly Element[], places: readonly Span[]): string[] {
  const styles = [...source.matchAll(STYLES)].map(m => ({ from: m.index, to: m.index + m[0].length }))
  const found = places.flatMap(place => {
    if (styles.some(s => within(place, s))) return []
    const inside = all.filter(e => within(e, place)), top = inside.filter(e => !inside.some(o => o.mark === e.holder))
    let beside = '', at = place.from
    for (const e of top) { beside += source.slice(at, e.from); at = e.to }
    if (top.length && !(beside + source.slice(at, place.to)).trim()) return top.map(e => e.mark)
    const around = all.findLast(e => within(place, e))
    return around ? [around.mark] : top.map(e => e.mark)
  })
  return all.map(e => e.mark).filter(mark => found.includes(mark))
}

/**
 * Makes every change or none. The marks in them are those of the text that is
 * given, also after earlier changes have moved things.
 */
export function edit(source: string, edits: readonly Edit[]): Edited {
  let version: Version = { source, left: elements(source), written: [] }
  for (const [i, one] of edits.entries()) {
    try { version = applied(version, one) }
    catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      return { ok: false, edit: i, why: problem.message }
    }
  }
  const after = elements(version.source), byPlace = new Map(after.map(e => [e.from, e.mark]))
  return {
    ok: true, source: version.source,
    marks: version.left.flatMap(e => { const now = byPlace.get(e.from); return now ? [[e.mark, now] as const] : [] }),
    edited: markedIn(version.source, after, version.written),
  }
}
