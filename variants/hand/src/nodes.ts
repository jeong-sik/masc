// The elements of a sheet, as its author wrote it. One is pointed at by its
// place in one version of the text: e12 is the twelfth that somebody wrote.
// Nothing is written into the sheet for this, so what its author remembers of
// it stays true. A change touches the letters it names and no others.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { given } from './by-hand/hook.ts'
import { type Drawn, saidOf } from './by-hand/said.ts'
import { PAGE, partKey, STYLES } from './difference/keys.ts'
import { matched } from './difference/match.ts'
import { listed } from './difference/say.ts'
import { readFrame } from './frames.ts'
import { nearest, places, said } from './near.ts'
import type { Answers, SheetEdit } from './protocol.ts'
import { nodesOf, pageOf, partOf } from './tree.ts'
import type { Values } from './values.ts'

interface Span { readonly from: number; readonly to: number }
export interface Element extends Span {
  readonly mark: string
  readonly tag: string
  /** What lies between its two tags; an element such as img has none. */
  readonly inside: Span | undefined
  /** The mark of the element that holds it. */
  readonly holder: string | undefined
  /** It is still open where its holder ends, such as a b in a paragraph, and a browser opens it again in what follows. */
  readonly goesOn: boolean
}

/** They hold no words or pictures of their own, or are not drawn at all. */
const PLAIN = new Set(['html', 'head', 'body', 'title', 'meta', 'link', 'base', 'style', 'script', 'noscript', 'template', 'br', 'wbr', 'source', 'track', 'col', 'colgroup', 'option'])

type Found = Omit<Element, 'mark' | 'holder' | 'goesOn'> & { readonly parent: Found | undefined; goesOn: boolean }

/** Every element that somebody wrote, in the order of the text. A text is read as a part when the name of one is given, and marked `day-row/e3`. */
export const elements = (source: string, part?: string): Element[] => elementsIn(part === undefined ? pageOf(source) : partOf(source), part)

export function elementsIn(root: Tree.Document | Tree.DocumentFragment, part?: string): Element[] {
  const found = new Map<number, Found>()
  // A list of what is left, since some pages nest deeper than a function can call itself.
  const left: { readonly node: Tree.Node; readonly parent: Found | undefined }[] = [{ node: root, parent: undefined }]
  for (let next = left.pop(); next; next = left.pop()) {
    const { node } = next
    let { parent } = next
    if ('tagName' in node) {
      // The parser adds elements that nobody wrote, such as tbody.
      const { tagName: tag, sourceCodeLocation: at } = node, start = at?.startTag, before = at && found.get(at.startOffset)
      if (before) before.goesOn = true
      else if (at && start && !PLAIN.has(tag)) {
        // One that is not closed goes on in what follows, and the tree can have that first. What holds it was written before it.
        while (parent && parent.from > at.startOffset) parent = parent.parent
        parent = { tag, parent, from: at.startOffset, to: at.endOffset, inside: at.endTag ? { from: start.endOffset, to: at.endTag.startOffset } : undefined, goesOn: false }
        found.set(at.startOffset, parent)
      }
      // A drawing is one thing. Its strokes are changed inside it.
      if (tag === 'svg') continue
    }
    if ('childNodes' in node) for (let i = node.childNodes.length; i--;) left.push({ node: node.childNodes[i]!, parent })
  }
  const all = [...found.values()].sort((a, b) => a.from - b.from), before = part === undefined ? '' : `${part}/`, marks = new Map(all.map((one, i) => [one, `${before}e${i + 1}`]))
  return all.map(({ parent, ...one }, i) => ({ ...one, mark: marks.get(all[i]!)!, holder: parent && marks.get(parent) }))
}

/** The markup of one element as it is written. */
export function read(source: string, mark: string): string | undefined {
  const e = elements(source).find(one => one.mark === mark)
  return e && source.slice(e.from, e.to)
}

class Refusal extends Error {}
const refuse = (why: string): never => { throw new Refusal(why) }

interface Text { readonly source: string; readonly tree: Tree.Document | Tree.DocumentFragment }
const textOf = (source: string, part: string | undefined): Text => ({ source, tree: part === undefined ? pageOf(source) : partOf(source) })

/** A text while it is being changed. */
interface Version extends Text {
  /** The part that it is, or undefined for the sheet. */
  readonly part: string | undefined
  /** Those that are left of the text it started from, with their first marks. */
  readonly left: readonly Element[]
}
const SHEET = 'the page'
type Texts = ReadonlyMap<string, Version>
const called = (text: string) => (text === SHEET ? SHEET : `the part ${text}`)

/** That something is not there, and what there is in its place. */
function noSuch(texts: Texts, text: string, name: string, step: string): string {
  const { left } = texts.get(text)!, has = `${called(text)} has ${left.length ? `${left[0]!.mark} to ${left.at(-1)!.mark}` : 'no elements'}`
  if (text !== SHEET || /^e\d+$/.test(step)) return `there is no element ${name}; ${has}`
  const parts = [...texts.keys()].filter(t => t !== SHEET)
  return `there is no element or part ${step}; ${has} and ${parts.length ? `the part${parts.length > 1 ? 's' : ''} ${listed(parts)}` : 'no parts'}`
}

/** What a name points at: a whole text, or an element in one, such as `e12`, `day-row/e3`, or `e14/e3` in the part that e14 asks for. */
function find(texts: Texts, name: string): { readonly text: string; readonly e: Element | undefined } {
  const steps = name.split('/')
  let text = SHEET, e: Element | undefined
  if (texts.has(steps[0]!)) text = steps.shift()!
  for (const step of steps) {
    if (e) text = texts.has(e.tag) ? e.tag : refuse(`there is no element ${name}: ${e.mark} is a ${e.tag}, which is not a part`)
    e = texts.get(text)!.left.find(o => o.mark === (text === SHEET ? step : `${text}/${step}`)) ?? refuse(noSuch(texts, text, name, step))
  }
  return { text, e }
}

const within = (inner: Span, outer: Span) => inner.from >= outer.from && inner.to <= outer.to

/** A piece of a text that becomes another. `moved` is the element whose letters came here. */
interface Change extends Span { readonly text: string; readonly moved?: Element }

/** Drawings by the name of their facts. */
export type Drawings = ReadonlyMap<string, Drawn>
/** Who says how the texts look, for those who have it. */
interface Seen { readonly values: Values | undefined; readonly drawings: Drawings }

function changesOf(texts: Texts, edit: SheetEdit, { values, drawings }: Seen): readonly { readonly text: string; readonly changes: readonly Change[] }[] {
  const element = (name: string) => {
    const { text, e = refuse(`${name} is a whole text; name an element of it, such as ${name}/e1`) } = find(texts, name)
    // The parser closes a form in a table where it opens, so there is no telling what a change of it would touch.
    return e.to > e.from ? { text, e } : refuse(`${name} is a ${e.tag} that the table around it closes where it opens; change its two tags with old and new`)
  }
  const place = (where: 'before' | 'after' | 'first' | 'last', { e }: { readonly e: Element }): number => {
    const inside = () => e.inside ?? refuse(`nothing goes inside ${e.mark}, a ${e.tag} without an end tag; where it holds words, change them with old and new`)
    switch (where) {
      case 'before': return e.from
      case 'after': return e.to
      case 'first': return inside().from
      case 'last': return inside().to
      // Whoever calls without the types gets an answer too. A place that is no number would put the whole text in once more.
      default: return refuse(`"${String(where satisfies never)}" is not a place; write before, after, first or last`)
    }
  }
  if ('put' in edit) { const of = element(edit.of), at = place(edit.where, of); return [{ text: of.text, changes: [{ from: at, to: at, text: edit.put }] }] }
  if ('remove' in edit) { const { text, e } = element(edit.remove); return [{ text, changes: [{ from: e.from, to: e.to, text: '' }] }] }
  if ('move' in edit) {
    const { text, e } = element(edit.move), of = element(edit.of), at = place(edit.where, of)
    if (of.text !== text) refuse(`${edit.move} stands in ${called(text)} and ${edit.of} in ${called(of.text)}; remove it there and put it here`)
    if (at > e.from && at < e.to) refuse(`${edit.move} cannot go inside itself`)
    return [{ text, changes: [{ from: e.from, to: e.to, text: '' }, { from: at, to: at, text: texts.get(text)!.source.slice(e.from, e.to), moved: e }].sort((a, b) => a.from - b.from || a.to - b.to) }]
  }
  if ('give' in edit) {
    const { text, e } = element(edit.of), drawn = drawings.get(edit.facts)!, how = saidOf(edit.give, edit.of, drawn)
    if (edit.every && !texts.has(e.tag)) refuse(`${edit.of} is a ${e.tag}, which is not a part; leave "every" out`)
    const pieces = 'why' in how ? refuse(how.why) : given(texts, text, e, { edit, said: how.said, width: readFrame(drawn.frame)!.width })
    if ('why' in pieces) return refuse(pieces.why)
    return [...pieces].map(([text, all]) => ({ text, changes: all.toSorted((a, b) => a.from - b.from) }))
  }
  const { in: name = SHEET } = edit, { text, e } = find(texts, name), version = texts.get(text)!, from = e?.from ?? 0, scope = version.source.slice(from, e?.to), where = e ? name : called(text)
  if (!edit.old) refuse('the old text is empty; use put to add something')
  const at = scope.indexOf(edit.old)
  if (at < 0) {
    const [other] = [...texts].find(([, t]) => t.source.includes(edit.old)) ?? []
    if (other !== undefined) refuse(`${said(edit.old)} is not in ${where}; it is in ${called(other)}${other === SHEET ? `${places(texts.get(SHEET)!, edit.old)}: leave "in" out` : `: send "in":"${other}" with it`}`)
    const near = nearest(scope, edit.old, values)
    refuse(near ? `${near.asks} is not in ${where}; nearest is ${near.has}${places(version, near.text, e)}` : `${said(edit.old)} is not in ${where}`)
  }
  if (scope.includes(edit.old, at + 1)) refuse(`${said(edit.old)} is in ${where} more than once${places(version, edit.old, e)}; name a smaller element or give more of the text`)
  return [{ text, changes: [{ from: from + at, to: from + at + edit.old.length, text: edit.new }] }]
}

/** Everything that somebody wrote, with the mark of the element that holds it. What is in none of them is the page's, under ''. */
export function* heldIn({ tree }: Text, all: readonly Element[]): Generator<Span & { readonly node: Tree.Node; readonly holder: string }> {
  const marks = new Map(all.map(e => [e.from, e.mark])), holders = new Map<Tree.Node, string>()
  for (const node of nodesOf(tree)) {
    const at = 'sourceCodeLocation' in node ? node.sourceCodeLocation : undefined, holder = holders.get('parentNode' in node && node.parentNode ? node.parentNode : node) ?? ''
    const inside = (at && 'tagName' in node && marks.get(at.startOffset)) || holder
    holders.set(node, inside)
    if ('content' in node) holders.set(node.content, inside)
    if (at) yield { node, holder, from: at.startOffset, to: at.endOffset }
  }
}

/** Where each letter of the words stands: the element that holds it, and the tag that it is in. A letter of a tag or a comment stands nowhere. */
function standing(text: Text, all: readonly Element[]): (string | undefined)[] {
  const places = new Array<string | undefined>(text.source.length)
  for (const { node, holder, from, to } of heldIn(text, all)) {
    if (!('value' in node)) continue
    places.fill(`${holder} ${node.parentNode?.nodeName}`, from, to)
    // The parser joins the words around a tag that it passes over.
    if (to - from > node.value.length) for (const { index, 0: tag } of text.source.slice(from, to).matchAll(/<[a-z/!?][^>]*>/gi)) places.fill(undefined, from + index, from + index + tag.length)
  }
  return places
}

/** Nobody reads them on the page. */
const UNSEEN = new Set(['#comment', 'style', 'script', 'noscript', 'title'])

/** A break of the line beside a tag says nothing, and any other space is one space. */
function told(piece: string): string {
  const words = piece.trim(), at = piece.indexOf(words), edge = (space: string) => (space && !space.includes('\n') ? ' ' : '')
  return words && edge(piece.slice(0, at)) + words.replace(/\s+/g, ' ') + edge(piece.slice(at + words.length))
}

/** What is written of each element itself, without the elements in it, by its mark. What no element holds goes by none. */
export function own(text: Text, all: readonly Element[]): Map<string, string> {
  const { source } = text, unseen = [...heldIn(text, all)].filter(({ node }) => UNSEEN.has(node.nodeName)).map(({ from, to, holder }) => ({ from, to, holder, ends: false }))
  const holes = Map.groupBy([...all.map(({ from, to, holder = '' }) => ({ from, to, holder, ends: true })), ...unseen].sort((a, b) => a.from - b.from), hole => hole.holder)
  return new Map([{ mark: '', from: 0, to: source.length }, ...all].map(({ mark, from, to }) => {
    const pieces: string[] = []
    let piece = ''
    for (const hole of holes.get(mark) ?? []) {
      piece += source.slice(from, Math.max(from, hole.from))
      from = Math.max(from, hole.to)
      // An element parts the words before it from those after it. A comment does not.
      if (hole.ends) { pieces.push(piece); piece = '' }
    }
    return [mark, [...pieces, piece + source.slice(from, to)].map(told).filter(Boolean).join('|')]
  }))
}

const itemsOf = (text: Text, all: readonly Element[]) => {
  const { source } = text, written = own(text, all)
  return all.map(e => { const [tag = ''] = /^<[^>]*>/.exec(source.slice(e.from, e.to)) ?? [], said = (name: string) => new RegExp(`\\s${name}=(?:"([^"]*)"|'([^']*)')`, 'i').exec(tag)?.slice(1).join('') ?? ''
    return { mark: e.mark, tag: e.tag, within: e.holder, words: `${written.get(e.mark)!.replace(/<[^<>]*>|\|/g, ' ')} ${said('alt')}${said('aria-label')}`.replace(/\s+/g, ' ').trim(), kind: `${said('class')}${e.tag === 'svg' ? source.slice(e.from, e.to) : ''}` } })
}

function applied(version: Version, changes: readonly Change[]): Version {
  const { part, source, left } = version
  const starts = new Map<Change, number>()
  let text = '', done = 0
  for (const c of changes) { text += source.slice(done, c.from); starts.set(c, text.length); text += c.text; done = c.to }
  text += source.slice(done)

  const next = textOf(text, part), fresh = elementsIn(next.tree, part), byPlace = new Map(fresh.map(e => [e.from, e])), kept = new Map<Element, Element>()
  const astray = (why: string): never => refuse(`the new markup closes too little or too much: ${why}`)
  const moves = (at: number) => changes.reduce((n, c) => (c.to <= at ? n + c.text.length - (c.to - c.from) : n), 0)
  for (const e of left) {
    const carried = changes.find(c => c.moved && within(e, c.moved)), over = changes.find(c => c.from < c.to && e.from >= c.from && e.from < c.to)
    // What stands in a text that was written anew is matched below.
    if (over && !carried) continue
    const at = carried ? starts.get(carried)! + e.from - carried.moved!.from : e.from + moves(e.from), after = byPlace.get(at)
    if (after?.tag !== e.tag) return astray(`${e.mark} would be gone`)
    kept.set(e, after)
  }
  // An opening tag can be written anew around what it holds.
  for (const c of changes) {
    const start = starts.get(c)!, end = start + c.text.length
    const before = left.filter(e => e.from >= c.from && e.from < c.to && e.to > c.to), now = fresh.filter(e => e.from >= start && e.from < end && e.to > end)
    const added = now.length > before.length ? now.find((e, i) => e.tag !== before[i]?.tag) : undefined
    if (added) astray(`a new ${added.tag} would hold what follows it`)
    before.forEach((e, i) => { if (now[i]?.tag !== e.tag) astray(`${e.mark} would be gone`); kept.set(e, now[i]!) })
  }
  // Markup that closes more or less than it opens would carry its neighbours
  // along. What the change did not name must end where it ended, and stand
  // where it stood.
  for (const [e, after] of kept) {
    const { inside } = e
    if (!inside || changes.some(c => c.moved && within(e, c.moved))) continue
    const over = changes.find(c => c.from < e.to && c.to > inside.to)
    // One whose end tag was written over ends in the new text, or has nothing but space after it.
    if (over ? text.slice(starts.get(over)! + over.text.length + Math.max(0, e.to - over.to), after.to).trim() : after.inside?.to !== inside.to + moves(inside.to)) astray(`${e.mark}, a ${e.tag}, would end somewhere else`)
  }
  const first = new Map([...kept].map(([e, after]) => [after.mark, e.mark])), holderOf = (after: Element) => after.holder && (first.get(after.holder) ?? 'something new')
  for (const [e, after] of kept) {
    const holder = holderOf(after)
    if (holder !== e.holder && !changes.some(c => c.moved === e)) astray(`${e.mark} would stand in ${holder ?? 'the page itself'}`)
  }
  // An element that was written out again is still that element.
  for (const c of changes) {
    const start = starts.get(c)!, ours = left.filter(e => !kept.has(e) && within(e, c)), theirs = fresh.filter(e => !first.has(e.mark) && within(e, { from: start, to: start + c.text.length }))
    const now = matched(itemsOf(version, ours), itemsOf(next, theirs)), byMark = new Map(theirs.map(e => [e.mark, e]))
    for (const e of ours) { const after = byMark.get(now.get(e.mark) ?? ''); if (after) { kept.set(e, after); first.set(after.mark, e.mark) } }
  }
  const was = new Map([...kept].map(([e, after]) => [after.mark, e])), on = fresh.find(e => e.goesOn && !was.get(e.mark)?.goesOn)
  if (on) astray(`${was.get(on.mark)?.mark ?? `a new ${on.tag}`} would go on in what follows it`)
  // So do words. A comment that is left open would swallow them, and a stray end tag would put them out of their paragraph.
  const stood = standing(version, left), stand = standing(next, [...kept].map(([e, after]) => ({ ...after, mark: e.mark })))
  let from = 0, by = 0
  for (const c of [...changes, { from: source.length, to: source.length, text: '' }]) {
    for (let at = from; at < c.from; at++) {
      if (stood[at] === undefined || stood[at] === stand[at + by] || !source[at]!.trim()) continue
      const words = /^.[^<]*/s.exec(source.slice(at))![0].trim()
      astray(`${said(words)} would ${stand[at + by] === undefined ? 'be gone' : 'stand somewhere else'}`)
    }
    from = c.to; by += c.text.length - (c.to - c.from)
  }
  return { ...next, part, left: [...kept].map(([e, after]) => ({ ...after, mark: e.mark, holder: holderOf(after) })) }
}

/** What holds each element of a text, past all that the other text does not have. What holds one was written before it. */
function holdersOf(all: readonly Element[], isInBoth: (mark: string) => boolean): ReadonlyMap<string, string | undefined> {
  const held = new Map<string, string | undefined>()
  for (const { mark, holder } of all) held.set(mark, holder === undefined || isInBoth(holder) ? holder : held.get(holder))
  return held
}

export type Edited = { readonly ok: true; readonly value: Answers['edit'] } | { readonly ok: false; readonly edit: number; readonly why: string }

/**
 * Makes every change or none. The marks in them are those of the texts that
 * are given, also after earlier changes have moved things.
 *
 * `edited` names what `differ` will call what was written here: an element by
 * its mark after the change, `was e12` for one that is gone, `<style>` for the
 * style sheets of the sheet, `<day-row>` for a part, and `<page>` for the page's
 * own markup, such as its body tag.
 *
 * `values` are those of the names in these texts, for what a refusal tells, and
 * `drawings` has every one that a change names.
 */
export function edit(sheet: string, parts: readonly { readonly name: string; readonly text: string }[], edits: readonly SheetEdit[], values?: Values, drawings: Drawings = new Map()): Edited {
  const begin = (part: string | undefined, source: string): Version => { const text = textOf(source, part); return { ...text, part, left: elementsIn(text.tree, part) } }
  const begun = new Map([[SHEET, begin(undefined, sheet)], ...parts.map(({ name, text }) => [name, begin(name, text)] as const)]), texts = new Map(begun), moved = new Set<string>()
  for (const [i, one] of edits.entries()) {
    try {
      for (const { text, changes } of changesOf(texts, one, { values, drawings })) {
        texts.set(text, applied(texts.get(text)!, changes))
        for (const c of changes) if (c.moved) moved.add(c.moved.mark)
      }
    } catch (problem) {
      if (!(problem instanceof Refusal)) throw problem
      return { ok: false, edit: i, why: problem.message }
    }
  }
  const touched = [...texts].filter(([name, { source }]) => name === SHEET || source !== begun.get(name)!.source)
  const marks = touched.flatMap(([, { part, tree, left }]) => { const now = new Map(elementsIn(tree, part).map(e => [e.from, e.mark])); return left.map(e => [e.mark, now.get(e.from)!] as const) })
  const first = begun.get(SHEET)!, last = texts.get(SHEET)!, all = elementsIn(last.tree), wrote = own(first, first.left), writes = own(last, all), was = new Map(marks.map(([b, a]) => [a, b])), left = new Set(marks.map(([b]) => b))
  // A tag that was written at another place puts what it passed into something else, as a move does. What was only put around an element did not move it.
  const held = holdersOf(first.left, mark => left.has(mark)), holds = holdersOf(all, mark => was.has(mark)), stays = (before: string, mark: string) => held.get(before) === was.get(holds.get(mark) ?? '')
  const styles = (text: Text) => [...heldIn(text, [])].filter(({ node }) => node.nodeName === 'style').map(({ from, to }) => text.source.slice(from, to)).join('\n')
  return { ok: true, value: {
    sheet: last.source, parts: parts.map(({ name }) => ({ name, text: texts.get(name)!.source })), marks,
    edited: [
      ...(wrote.get('') === writes.get('') ? [] : [PAGE]), ...(styles(first) === styles(last) ? [] : [STYLES]),
      ...all.map(e => e.mark).filter(mark => { const before = was.get(mark); return before === undefined || moved.has(before) || wrote.get(before) !== writes.get(mark) || !stays(before, mark) }),
      ...first.left.filter(e => !left.has(e.mark)).map(e => `was ${e.mark}`),
      ...touched.flatMap(([, { part }]) => (part === undefined ? [] : [partKey(part)])),
    ],
  } }
}
