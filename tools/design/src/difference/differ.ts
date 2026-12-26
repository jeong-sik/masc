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
import { asMany, still, unexplained } from './pixels.ts'
import { listed } from './say.ts'
import { shifted } from './shifted.ts'
import { wroteIn } from './wrote.ts'

/** In a page that was typed anew, what nothing else explains comes of that. Lost lines and other pixels are left to speak for themselves. */
function ofPage(findings: readonly Finding[]): readonly Finding[] {
  const trace = traced(findings), open = ({ kind, key }: Finding) => kind !== 'lost' && kind !== 'pixels' && !trace(key).roots.size
  return findings.map(f => (open(f) ? { ...f, hangs: [...f.hangs, PAGE] } : f))
}

/** Less than this of a page that was typed anew is another page. What came of what could only be guessed there. */
const STILL_THERE = 0.5

export function inFrame(before: Remembered, after: Remembered, which: Paired, told: ReadonlySet<string>): Framed {
  const { to, typed: drawn } = which, typed = drawn !== undefined, both = laid(before, after, which), wrote = wroteIn(both, typed), causes = causesOf(both, typed, wrote)
  const another = drawn !== undefined && to.size < STILL_THERE * drawn[0]
  const seen: Finding[] = another ? [] : [...wrote.findings, ...dressed(both, causes, wrote.room), ...shifted(both, causes, wrote), ...lost(both, causes, wrote)]
  // The rules know what hangs on them when all else has asked for its causes.
  const findings = [...names(causes, told), ...rules(causes, typed), ...seen]
  if (!another) findings.push(...unexplained(both, findings))
  if (drawn) {
    const [was, is] = drawn, text = `the page was typed anew: ${to.size} of its ${was} elements are still there, ${is - to.size} are new${another ? ', and nothing else of it is compared' : ''}`
    findings.unshift({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text } })
  }
  const all = worn(typed ? ofPage(findings) : findings)
  return { frame: after.frame, laid: both, findings: all, trace: traced(all) }
}

export function differ(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Answers['differ'] {
  const which = paired(before, after, marks), frames = before.flatMap((was, i) => { const is = after[i]; return is ? [{ was, is }] : [] })
  const told = new Set(frames.flatMap(({ was: { names: old }, is: { names: now } }) =>
    Object.keys({ ...old, ...now }).filter(n => old[n]?.is !== now[n]?.is || old[n]?.text !== now[n]?.text)))
  const all = frames.map(({ was, is }) => inFrame(was, is, which, told))
  const kept = [...Map.groupBy(all, f => still(f.laid))].flatMap(([text, at]) => {
    if (text === undefined) return []
    return [at.length === all.length ? text : `at ${listed(at.map(f => f.frame))} ${text}`]
  })
  return { changes: lines(all), same: [kept.join('; '), asMany(all.map(f => f.laid)) ?? ''].filter(Boolean) }
}
