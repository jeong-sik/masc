// The sheet as its author wrote it. Every element of the body carries a short
// mark that stays with it from one version to the next, so that a person, a
// judge and a Keeper point at the same thing. A change touches the letters it
// names and no others.
import { type DefaultTreeAdapterTypes as Tree, parse } from 'parse5'

export const MARK = 'data-n'
const FITS = /^[a-z][\w-]*$/i
const GIVEN = /^e(\d+)$/

interface Span { readonly from: number; readonly to: number }
export interface Element extends Span {
  readonly tag: string
  readonly mark: string | undefined
  /** The attribute that holds its mark, or the place for one. */
  readonly label: Span
  /** What lies between its two tags; an element such as img has none. */
  readonly inside: Span | undefined
  readonly parent: Element | undefined
}

/** They hold no words or pictures of their own, or are not drawn at all. */
const PLAIN = new Set(['html', 'head', 'body', 'title', 'meta', 'link', 'base', 'style', 'script', 'template', 'br', 'wbr', 'source', 'track', 'col', 'colgroup', 'option'])

/** Every element that somebody wrote, in the order of the text. */
export function elements(source: string): Element[] {
  const found = new Map<number, Element>()
  const visit = (node: Tree.ParentNode, parent: Element | undefined) => {
    for (const child of node.childNodes) {
      if (!('tagName' in child)) continue
      const at = child.sourceCodeLocation, start = at?.startTag, label = at?.attrs?.[MARK]
      let here = parent
      // The parser adds elements that nobody wrote, such as tbody, and can
      // set one that was closed out of order twice.
      if (at && start && !found.has(at.startOffset)) {
        const named = start.startOffset + 1 + child.tagName.length
        here = {
          tag: child.tagName, parent, from: at.startOffset, to: at.endOffset,
          mark: child.attrs.find(a => a.name === MARK)?.value,
          label: label ? { from: label.startOffset, to: label.endOffset } : { from: named, to: named },
          inside: at.endTag ? { from: start.endOffset, to: at.endTag.startOffset } : undefined,
        }
        found.set(at.startOffset, here)
      }
      // A drawing is one thing. Its strokes are changed inside it.
      if (child.tagName !== 'svg') visit(child, here)
    }
  }
  visit(parse(source, { sourceCodeLocationInfo: true, scriptingEnabled: false }), undefined)
  return [...found.values()].filter(e => !PLAIN.has(e.tag)).sort((a, b) => a.from - b.from)
}

export interface Stamped { readonly source: string; readonly highest: number }

/**
 * Gives a mark to every element that has none. Numbers go on from the highest
 * that was ever given, so that the mark of a removed element is not reused.
 */
export function stamp(source: string, above = 0): Stamped {
  const all = elements(source), taken = new Set<string>()
  let highest = all.reduce((most, { mark }) => Math.max(most, Number(GIVEN.exec(mark ?? '')?.[1] ?? 0)), above)
  let text = '', done = 0
  for (const { mark, label } of all) {
    if (mark !== undefined && FITS.test(mark) && !taken.has(mark)) { taken.add(mark); continue }
    const fresh = `e${++highest}`
    taken.add(fresh)
    text += `${source.slice(done, label.from)}${label.from === label.to ? ' ' : ''}${MARK}="${fresh}"`
    done = label.to
  }
  return { source: text + source.slice(done), highest }
}

export type Where = 'before' | 'after' | 'first' | 'last'
export type Edit =
  /** Exact text that stands once in the element, or in the whole sheet. */
  | { readonly kind: 'swap'; readonly in: string | undefined; readonly old: string; readonly new: string }
  | { readonly kind: 'put'; readonly html: string; readonly where: Where; readonly of: string }
  | { readonly kind: 'move'; readonly mark: string; readonly where: Where; readonly of: string }
  | { readonly kind: 'remove'; readonly mark: string }

export type Edited = { readonly ok: true; readonly value: Stamped } | { readonly ok: false; readonly edit: number; readonly why: string }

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

/** Copied markup brings the marks of what it was copied from; those stay with the original. */
const unmarked = (html: string, taken: ReadonlySet<string>) =>
  html.replace(new RegExp(`\\s${MARK}="([^"]*)"`, 'g'), (whole, mark: string) => (taken.has(mark) ? '' : whole))

interface Change extends Span { readonly text: string }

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
      const scope: Span = edit.in === undefined ? { from: 0, to: source.length } : named(all, edit.in)
      const where = edit.in ?? 'the sheet'
      if (!edit.old) refuse('the old text is empty; use put to add something')
      const at = source.slice(scope.from, scope.to).indexOf(edit.old)
      if (at < 0) refuse(`"${edit.old.slice(0, 60)}" is not in ${where}`)
      if (source.slice(scope.from + at + 1, scope.to).includes(edit.old)) refuse(`"${edit.old.slice(0, 60)}" is in ${where} more than once; name a smaller element or give more of the text`)
      const from = scope.from + at, span = { from, to: from + edit.old.length }
      const others = new Set(all.flatMap(e => (e.mark !== undefined && !within(e, span) && !within(e.label, span) ? [e.mark] : [])))
      return [{ ...span, text: unmarked(edit.new, others) }]
    }
    case 'put': {
      const at = place(edit.where, edit.of)
      return [{ from: at, to: at, text: unmarked(edit.html, new Set(all.flatMap(e => e.mark ?? []))) }]
    }
    case 'move': {
      const e = named(all, edit.mark), at = place(edit.where, edit.of)
      if (at > e.from && at < e.to) refuse(`${edit.mark} cannot go inside itself`)
      return [{ from: e.from, to: e.to, text: '' }, { from: at, to: at, text: source.slice(e.from, e.to) }].sort((a, b) => a.from - b.from || a.to - b.to)
    }
    case 'remove': { const e = named(all, edit.mark); return [{ from: e.from, to: e.to, text: '' }] }
  }
}

function applied(source: string, edit: Edit): string {
  const all = elements(source), changes = changesOf(source, all, edit)
  let text = '', done = 0
  for (const c of changes) { text += source.slice(done, c.from) + c.text; done = c.to }
  text += source.slice(done)
  // Markup that closes more or less than it opens would carry its neighbours
  // along. What the change did not name must stand where it stood.
  const now = new Map(elements(text).flatMap(e => (e.mark === undefined ? [] : [[e.mark, e] as const])))
  for (const e of all) {
    if (e.mark === undefined || changes.some(c => c.from < c.to && within(e, c))) continue
    const after = now.get(e.mark)
    if (!after || after.parent?.mark !== e.parent?.mark) refuse(`the new markup does not close what it opens: ${e.mark} would ${after ? `stand in ${after.parent?.mark ?? 'the page itself'}` : 'be gone'}`)
  }
  return text
}

/** Makes every change, one after the other, or none of them. */
export function edit(source: string, edits: readonly Edit[], above = 0): Edited {
  let text = source
  for (const [i, one] of edits.entries()) {
    try { text = applied(text, one) }
    catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      return { ok: false, edit: i, why: problem.message }
    }
  }
  return { ok: true, value: stamp(text, above) }
}
