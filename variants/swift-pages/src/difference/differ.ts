// What came out otherwise in the second of two drawings, seen on its own, and
// what each change hangs on. Whether anybody asked for it is not told here:
// that is for whoever knows what was edited.
import type { Answers } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { causesOf } from './causes.ts'
import { names, rules, worn } from './declared.ts'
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
import { wroteIn } from './wrote.ts'

/** In a page that was typed anew, what nothing else explains comes of that. Lost lines and other pixels are left to speak for themselves. */
function ofPage(findings: readonly Finding[]): readonly Finding[] {
  const trace = traced(findings), open = ({ kind, key }: Finding) => kind !== 'lost' && kind !== 'pixels' && !trace(key).roots.size
  return findings.map(f => (open(f) ? { ...f, hangs: [...f.hangs, PAGE] } : f))
}

/** Less than this of a page that was typed anew is another page. What came of what could only be guessed there. */
const STILL_THERE = 0.5

/** What became of a page that no edit speaks of, and whether that is another page. Of two specimens nothing is said, since nobody wrote either. */
function anew({ specimen: wasNone }: Remembered, { specimen: isNone }: Remembered, { to, typed }: Paired): { readonly another: boolean; readonly text?: string } {
  if (wasNone && isNone) return { another: true }
  if (wasNone) return { another: true, text: 'there is a page now; before, its foundation was drawn by itself' }
  if (isNone) return { another: true, text: 'there is no page any more, so its foundation is drawn by itself' }
  if (!typed) return { another: false }
  const [was, is] = typed, another = to.size < STILL_THERE * was
  return { another, text: `the page was typed anew: ${to.size} of its ${was} elements are still there, ${is - to.size} are new${another ? ', and nothing else of it is compared' : ''}` }
}

export function inFrame(before: Remembered, after: Remembered, which: Paired, told: ReadonlySet<string>): Framed {
  const typed = which.typed !== undefined, both = laid(before, after, which), wrote = wroteIn(both, which), causes = causesOf(both, typed, wrote), { another, text } = anew(before, after, which)
  const elsewhere = shared(both, causes, wrote)
  const seen: Finding[] = another ? [] : [...wrote.findings, ...dressed(both, causes, wrote.room, elsewhere), ...shifted(both, causes, wrote), ...lost(both, causes, wrote)]
  // The rules know what hangs on them when all else has asked for its causes. What nothing explains can have come of any of them.
  const odd = another ? [] : unexplained(both, seen, elsewhere)
  const findings = [...names(causes, told), ...rules(causes, typed, odd.length ? () => false : asBefore(both)), ...seen, ...odd]
  if (text !== undefined) findings.unshift({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text } })
  const all = worn(typed ? ofPage(findings) : findings)
  return { frame: after.frame, laid: both, findings: all, trace: traced(all) }
}

export function differ(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Answers['differ'] {
  const which = paired(before, after, marks), frames = before.flatMap((was, i) => { const is = after[i]; return is ? [{ was, is }] : [] })
  const told = new Set(frames.flatMap(({ was: { names: old }, is: { names: now } }) =>
    Object.keys({ ...old, ...now }).filter(n => old[n]?.is !== now[n]?.is || old[n]?.text !== now[n]?.text)))
  const all = frames.map(({ was, is }) => inFrame(was, is, which, told))
  // What a specimen has in common with a page or with another one comes of nobody's doing.
  if ([...before, ...after].some(one => one.specimen)) return { changes: lines(all), same: [] }
  const kept = [...Map.groupBy(all, f => still(f.laid))].flatMap(([text, at]) => {
    if (text === undefined) return []
    return [at.length === all.length ? text : `at ${listed(at.map(f => f.frame))} ${text}`]
  })
  return { changes: lines(all), same: [kept.join('; '), asMany(all.map(f => f.laid)) ?? ''].filter(Boolean) }
}
