// The elements of a sheet, as its author wrote it. One is pointed at by its
// place in one version of the text: e12 is the twelfth that somebody wrote.
// Nothing is written into the sheet for this, so what its author remembers of
// it stays true. A change touches the letters it names and no others.
import { type DefaultTreeAdapterTypes as Tree, parse } from 'parse5'
import { matched } from './difference/match.ts'
import type { Answers, SheetEdit } from './protocol.ts'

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

interface Scanned {
  readonly list: Element[]
  /** Start offsets of elements that the HTML parser instantiated more than once (such as reconstructed formatting tags). */
  readonly repeated: ReadonlySet<number>
}

function scan(source: string, part?: string): Scanned {
  const found = new Map<number, Found>(), repeated = new Set<number>()
  // A list of what is left, since some pages nest deeper than a function can call itself.
  const left: { readonly node: Tree.Node; readonly parent: Found | undefined }[] = [{ node: parse(source, { sourceCodeLocationInfo: true, scriptingEnabled: false }), parent: undefined }]
  for (let next = left.pop(); next; next = left.pop()) {
    const { node } = next
    let { parent } = next
    if ('tagName' in node) {
      const { tagName: tag, sourceCodeLocation: at } = node, start = at?.startTag
      // The parser adds elements that nobody wrote, such as tbody, and can
      // set one that was closed out of order twice.
      if (at && start && !PLAIN.has(tag)) {
        if (found.has(at.startOffset)) repeated.add(at.startOffset)
        else {
          parent = { tag, parent, from: at.startOffset, to: at.endOffset, inside: at.endTag ? { from: start.endOffset, to: at.endTag.startOffset } : undefined }
          found.set(at.startOffset, parent)
        }
      }
      // A drawing is one thing. Its strokes are changed inside it.
      if (tag === 'svg') continue
    }
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push({ node: node.childNodes[i]!, parent })
  }
  const all = [...found.values()].sort((a, b) => a.from - b.from), before = part === undefined ? '' : `${part}/`, marks = new Map(all.map((one, i) => [one, `${before}e${i + 1}`]))
  const list = all.map(one => ({ tag: one.tag, from: one.from, to: one.to, inside: one.inside, mark: marks.get(one)!, holder: one.parent && marks.get(one.parent) }))
  return { list, repeated }
}

/** Every element that somebody wrote, in the order of the text. Those of a part are marked `day-row/e3` when its name is given. */
export function elements(source: string, part?: string): Element[] { return scan(source, part).list }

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

/** The markup of one element as it is written. */
export function read(source: string, mark: string): string | undefined {
  const e = elements(source).find(one => one.mark === mark)
  return e && source.slice(e.from, e.to)
}

class Refusal extends Error {}
const refuse = (why: string): never => { throw new Refusal(why) }

/** A text while it is being changed. */
interface Version {
  /** The part that it is, or undefined for the sheet. */
  readonly part: string | undefined
  readonly source: string
  /** Those that are left of the text it started from, with their first marks. */
  readonly left: readonly Element[]
  /** Start offsets already instantiated more than once before this edit. */
  readonly repeated: ReadonlySet<number>
}
const SHEET = 'the sheet'
type Texts = ReadonlyMap<string, Version>

/** What a name points at: a whole text, or an element in one, such as `e12`, `day-row/e3`, or `e14/e3` in the part that e14 asks for. */
function find(texts: Texts, name: string): { readonly text: string; readonly e: Element | undefined } {
  const steps = name.split('/')
  let text = SHEET, e: Element | undefined
  if (texts.has(steps[0]!)) text = steps.shift()!
  for (const step of steps) {
    if (e) text = texts.has(e.tag) ? e.tag : refuse(`there is no element ${name}: ${e.mark} is a ${e.tag}, which is not a part`)
    const { left } = texts.get(text)!
    e = left.find(o => o.mark === (text === SHEET ? step : `${text}/${step}`)) ?? refuse(`there is no element ${name}; ${text} has ${left.length ? `${left[0]!.mark} to ${left.at(-1)!.mark}` : 'none'}`)
  }
  return { text, e }
}

const within = (inner: Span, outer: Span) => inner.from >= outer.from && inner.to <= outer.to

/** A piece of a text that becomes another. `moved` is the element whose letters came here. */
interface Change extends Span { readonly text: string; readonly moved?: Element }

function changesOf(texts: Texts, edit: SheetEdit): { readonly text: string; readonly changes: readonly Change[] } {
  const element = (name: string) => { const { text, e } = find(texts, name); return { text, e: e ?? refuse(`${name} is a whole text; name an element of it, such as ${name}/e1`) } }
  const place = (where: 'before' | 'after' | 'first' | 'last', { e }: { readonly e: Element }): number => {
    const inside = () => e.inside ?? refuse(`nothing goes inside ${e.mark}, which is a ${e.tag}`)
    switch (where) {
      case 'before': return e.from
      case 'after': return e.to
      case 'first': return inside().from
      case 'last': return inside().to
      default: return refuse(`"${String(where)}" is not a place; use "before", "after", "first" or "last"`)
    }
  }
  if ('put' in edit) { const of = element(edit.of), at = place(edit.where, of); return { text: of.text, changes: [{ from: at, to: at, text: edit.put }] } }
  if ('remove' in edit) { const { text, e } = element(edit.remove); return { text, changes: [{ from: e.from, to: e.to, text: '' }] } }
  if ('move' in edit) {
    const { text, e } = element(edit.move), of = element(edit.of), at = place(edit.where, of)
    if (of.text !== text) refuse(`${edit.move} stands in ${text} and ${edit.of} in ${of.text}; remove it there and put it here`)
    if (at > e.from && at < e.to) refuse(`${edit.move} cannot go inside itself`)
    return { text, changes: [{ from: e.from, to: e.to, text: '' }, { from: at, to: at, text: texts.get(text)!.source.slice(e.from, e.to), moved: e }].sort((a, b) => a.from - b.from || a.to - b.to) }
  }
  const { text, e } = find(texts, edit.in ?? SHEET), { source } = texts.get(text)!, scope: Span = e ?? { from: 0, to: source.length }, where = edit.in ?? SHEET, said = `"${edit.old.slice(0, 60)}"`
  if (!edit.old) refuse('the old text is empty; use put to add something')
  const at = source.slice(scope.from, scope.to).indexOf(edit.old)
  if (at < 0) { const other = [...texts].find(([, t]) => t.source.includes(edit.old)); refuse(`${said} is not in ${where}${other ? `; it is in ${other[0]}` : ''}`) }
  if (source.slice(scope.from + at + 1, scope.to).includes(edit.old)) refuse(`${said} is in ${where} more than once; name a smaller element or give more of the text`)
  return { text, changes: [{ from: scope.from + at, to: scope.from + at + edit.old.length, text: edit.new }] }
}

const UNSEEN = /<!--[^]*?-->|<(style|script|title)\b[^>]*>[^]*?<\/\1\s*>/gi

/** What is written of each element itself, without the elements in it, by its mark. What is in none of them is the page's, under ''. */
function own(source: string, all: readonly Element[]): Map<string, string> {
  const inside = Map.groupBy(all, e => e.holder ?? '')
  return new Map([{ mark: '', from: 0, to: source.length }, ...all].map(({ mark, from, to }) => {
    const pieces: string[] = []
    for (const e of inside.get(mark) ?? []) { pieces.push(source.slice(from, e.from)); from = e.to }
    // A break of the line beside a tag says nothing.
    return [mark, [...pieces, source.slice(from, to)].map(p => p.replace(UNSEEN, '').replace(/^\s*\n\s*|\s*\n\s*$/g, '').replace(/\s+/g, ' ')).filter(p => p.trim()).join('|')]
  }))
}

const itemsOf = (source: string, all: readonly Element[]) => {
  const written = own(source, all)
  return all.map(e => { const [tag = ''] = /^<[^>]*>/.exec(source.slice(e.from, e.to)) ?? [], said = (name: string) => new RegExp(`\\s${name}=(?:"([^"]*)"|'([^']*)')`, 'i').exec(tag)?.slice(1).join('') ?? ''
    return { mark: e.mark, tag: e.tag, within: e.holder, words: `${written.get(e.mark)!.replace(/<[^>]*>|\|/g, ' ')} ${said('alt')}${said('aria-label')}`.replace(/\s+/g, ' ').trim(), kind: `${said('class')}${e.tag === 'svg' ? source.slice(e.from, e.to) : ''}` } })
}

function applied({ part, source, left, repeated: beforeRepeated }: Version, changes: readonly Change[]): Version {
  const starts = new Map<Change, number>()
  let text = '', done = 0
  for (const c of changes) { text += source.slice(done, c.from); starts.set(c, text.length); text += c.text; done = c.to }
  text += source.slice(done)

  const { list: fresh, repeated } = scan(text, part), byPlace = new Map(fresh.map(e => [e.from, e])), kept = new Map<Element, Element>()
  const astray = (why: string): never => refuse(`the new markup does not close what it opens: ${why}`)
  for (const e of left) {
    const carried = changes.find(c => c.moved && within(e, c.moved)), over = changes.find(c => c.from < c.to && e.from >= c.from && e.from < c.to)
    // What stands in a text that was written anew is matched below.
    if (over && !carried) continue
    const at = carried ? starts.get(carried)! + e.from - carried.moved!.from : e.from + changes.reduce((n, c) => (c.to <= e.from ? n + c.text.length - (c.to - c.from) : n), 0)
    const after = byPlace.get(at)
    if (after?.tag !== e.tag) return astray(`${e.mark} would be gone`)
    kept.set(e, after)
  }
  // An opening tag can be written anew around what it holds.
  for (const c of changes) {
    const start = starts.get(c)!, end = start + c.text.length
    const before = left.filter(e => e.from >= c.from && e.from < c.to && e.to > c.to), now = fresh.filter(e => e.from >= start && e.from < end && e.to > end)
    const added = now.length > before.length ? now.find((e, i) => e.tag !== before[i]?.tag) : undefined
    if (added) astray(`a new ${added.tag} would hold what follows it`)
    const reopened = fresh.find(e => e.from >= start && e.from < end && repeated.has(e.from))
    if (reopened) astray(`a new ${reopened.tag} would carry over into what follows it`)
    before.forEach((e, i) => { if (now[i]?.tag !== e.tag) astray(`${e.mark} would be gone`); kept.set(e, now[i]!) })
  }
  // Markup that closes more or less than it opens would carry its neighbours
  // along. What the change did not name must stand where it stood.
  const first = new Map([...kept].map(([e, after]) => [after.mark, e.mark])), holderOf = (after: Element) => after.holder && (first.get(after.holder) ?? 'something new')
  for (const [e, after] of kept) {
    if (repeated.has(after.from) && !beforeRepeated.has(e.from)) astray(`${e.mark} would carry over into what follows it`)
    const holder = holderOf(after)
    if (holder !== e.holder && !changes.some(c => c.moved === e)) astray(`${e.mark} would stand in ${holder ?? 'the page itself'}`)
  }
  // An element that was written out again is still that element.
  for (const c of changes) {
    const start = starts.get(c)!, ours = left.filter(e => !kept.has(e) && within(e, c)), theirs = fresh.filter(e => !first.has(e.mark) && within(e, { from: start, to: start + c.text.length }))
    const now = matched(itemsOf(source, ours), itemsOf(text, theirs)), byMark = new Map(theirs.map(e => [e.mark, e]))
    for (const e of ours) { const after = byMark.get(now.get(e.mark) ?? ''); if (after) { kept.set(e, after); first.set(after.mark, e.mark) } }
  }
  return { part, source: text, left: [...kept].map(([e, after]) => ({ ...after, mark: e.mark, holder: holderOf(after) })), repeated }
}

export type Edited = { readonly ok: true; readonly value: Answers['edit'] } | { readonly ok: false; readonly edit: number; readonly why: string }

/**
 * Makes every change or none. The marks in them are those of the texts that
 * are given, also after earlier changes have moved things.
 *
 * `edited` names what `differ` will call what was written here: an element by
 * its mark after the change, `was e12` for one that is gone, `<style>` for the
 * style sheets of the sheet, `<day-row>` for a part, and `page` for the page's
 * own markup, such as its body tag.
 */
export function edit(sheet: string, parts: readonly { readonly name: string; readonly text: string }[], edits: readonly SheetEdit[]): Edited {
  const begin = (part: string | undefined, source: string): Version => { const { list, repeated } = scan(source, part); return { part, source, left: list, repeated } }
  const begun = new Map([[SHEET, begin(undefined, sheet)], ...parts.map(({ name, text }) => [name, begin(name, text)] as const)]), texts = new Map(begun), moved = new Set<string>()
  for (const [i, one] of edits.entries()) {
    try {
      const { text, changes } = changesOf(texts, one)
      texts.set(text, applied(texts.get(text)!, changes))
      for (const c of changes) if (c.moved) moved.add(c.moved.mark)
    } catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      return { ok: false, edit: i, why: problem.message }
    }
  }
  const touched = [...texts].filter(([name, { source }]) => name === SHEET || source !== begun.get(name)!.source)
  const marks = touched.flatMap(([, { part, source, left }]) => { const now = new Map(elements(source, part).map(e => [e.from, e.mark])); return left.map(e => [e.mark, now.get(e.from)!] as const) })
  const { source } = texts.get(SHEET)!, all = elements(source), wrote = own(sheet, begun.get(SHEET)!.left), writes = own(source, all), was = new Map(marks.map(([b, a]) => [a, b])), left = new Set(marks.map(([b]) => b))
  const styles = (text: string) => [...text.matchAll(/<style\b[^>]*>[^]*?<\/style\s*>/gi)].join('\n')
  return { ok: true, value: {
    sheet: source, parts: parts.map(({ name }) => ({ name, text: texts.get(name)!.source })), marks,
    edited: [
      ...(wrote.get('') === writes.get('') ? [] : ['page']), ...(styles(sheet) === styles(source) ? [] : ['<style>']),
      ...all.map(e => e.mark).filter(mark => { const first = was.get(mark); return first === undefined || moved.has(first) || wrote.get(first) !== writes.get(mark) }),
      ...begun.get(SHEET)!.left.filter(e => !left.has(e.mark)).map(e => `was ${e.mark}`),
      ...touched.flatMap(([, { part }]) => (part === undefined ? [] : [`<${part}>`])),
    ],
  } }
}
