// What came out otherwise in the second of two drawings, seen on its own, and
// what each change hangs on. Whether anybody asked for it is not told here:
// that is for whoever knows what was edited.
import { apart } from '../frames.ts'
import type { Answers } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { causesOf } from './causes.ts'
import { matching, names, rules, worn } from './declared.ts'
import { dressed } from './dressed.ts'
import { type Finding, traced } from './finding.ts'
import { PAGE } from './keys.ts'
import { laid, type Marks, type Paired, paired } from './laid.ts'
import { type Framed, lines } from './lines.ts'
import { lost } from './lost.ts'
import { asBefore, asMany, still, unexplained } from './pixels.ts'
import { listed } from './say.ts'
import { shared } from './shared.ts'
import { shifted } from './shifted.ts'
import { type PageChange, twins } from './twins.ts'
import { wroteIn } from './wrote.ts'

/** In a page that was typed anew, what nothing else explains comes of that. Lost lines and other pixels are left to speak for themselves. */
function ofPage(findings: readonly Finding[]): readonly Finding[] {
  const trace = traced(findings), open = ({ kind, key }: Finding) => kind !== 'lost' && kind !== 'pixels' && !trace(key).roots.size
  return findings.map(f => (open(f) ? { ...f, hangs: [...f.hangs, PAGE] } : f))
}

/** Less than this of a page that was typed anew is another page. What came of what could only be guessed there. */
const STILL_THERE = 0.5

/** What became of a page that no edit speaks of, and whether that is another page. Of two specimens nothing is said, since nobody wrote either. */
function anew({ specimen: wasNone }: Remembered, { specimen: isNone, frame: { page }, among }: Remembered, { to, typed }: Paired): { readonly another: boolean; readonly text?: string } {
  if (wasNone && isNone) return { another: true }
  if (wasNone) return { another: true, text: `there ${among.length > 1 ? 'are pages' : 'is a page'} now; before, its foundation was drawn by itself` }
  if (isNone) return { another: true, text: 'there is no page any more, so its foundation is drawn by itself' }
  if (!typed) return { another: false }
  const [was, is] = typed, another = to.size < STILL_THERE * was
  return { another, text: `the page${page === undefined ? '' : ` ${page}`} was typed anew: ${to.size} of its ${was} elements are still there, ${is - to.size} are new${another ? ', and nothing else of it is compared' : ''}` }
}

/** What is known of all drawings of the two sheets, and told of each. */
export interface Known {
  /** Names of the foundation that were written anew or came to something else in one of them. */
  readonly names: ReadonlySet<string>
  /** The rules that something on one of the pages matches. */
  readonly rules: ReadonlySet<string>
  readonly turned: readonly PageChange[]
}

export function inFrame(before: Remembered, after: Remembered, which: Paired, { names: told, rules: met, turned }: Known): Framed {
  const typed = which.typed !== undefined, both = laid(before, after, which), wrote = wroteIn(both, which), causes = causesOf(both, typed, wrote, turned.map(({ key }) => key)), { another, text } = anew(before, after, which)
  const elsewhere = shared(both, causes, wrote)
  const seen: Finding[] = another ? [] : [...wrote.findings, ...dressed(both, causes, wrote.room, elsewhere), ...shifted(both, causes, wrote), ...lost(both, causes, wrote)]
  // The rules know what hangs on them when all else has asked for its causes. What nothing explains can have come of any of them.
  const odd = another ? [] : unexplained(both, seen, elsewhere, causes)
  const findings = [
    ...turned.map(({ key, say, or }): Finding => ({ key, kind: 'page', root: true, hangs: [], or, what: { always: say, text: '' } })),
    ...names(causes, told), ...rules(causes, typed, met, odd.length ? () => false : asBefore(both)), ...seen, ...odd,
  ]
  if (text !== undefined) findings.unshift({ key: PAGE, kind: 'page', root: true, hangs: [], what: { always: text, text: '' } })
  const all = worn(typed ? ofPage(findings) : findings)
  return { frame: after.frame, laid: both, findings: all, trace: traced(all) }
}

/** So much is told of what is the same, where every picture says something else. */
const MOST_SAME = 4

export function differ(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Answers['differ'] {
  const { pages, turned } = twins(before, after, marks), frames = pages.flat()
  // No page of the one is in the other, so nothing is there to be compared.
  if (!frames.length) return { changes: turned.map(({ key, or, say }) => ({ key, because: or, say })), same: [] }
  const known: Known = {
    names: new Set(frames.flatMap(({ was: { names: old }, is: { names: now } }) => Object.keys({ ...old, ...now }).filter(n => old[n]?.is !== now[n]?.is || old[n]?.text !== now[n]?.text))),
    rules: new Set(frames.flatMap(({ was, is }) => [...matching(was.worn), ...matching(is.worn)])), turned,
  }
  const all = pages.flatMap(page => { const which = paired(page.map(({ was }) => was), page.map(({ is }) => is), marks); return page.map(({ was, is }) => inFrame(was, is, which, known)) })
  // What a specimen has in common with a page or with another one comes of nobody's doing.
  if (frames.some(({ was, is }) => was.specimen ?? is.specimen)) return { changes: lines(all), same: [] }
  const kept = [...Map.groupBy(all, f => still(f.laid))].flatMap(([text, some]) => (text === undefined ? [] : [{ text, at: some.map(({ frame }) => frame) }]))
  const more = kept.slice(MOST_SAME).flatMap(({ at }) => at).length, same = kept.slice(0, MOST_SAME).map(({ text, at }) => { const where = apart(at, all.map(({ frame }) => frame)); return where.length ? `at ${listed(where)} ${text}` : text })
  if (more) same.push(`and ${more} more picture${more > 1 ? 's are' : ' is'} the same in part`)
  return { changes: lines(all), same: [same.join('; '), asMany(all.map(f => f.laid)) ?? ''].filter(Boolean) }
}
