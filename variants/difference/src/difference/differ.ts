// What came out otherwise in the second of two drawings, seen on its own, and
// what each change hangs on. Whether anybody asked for it is not told here:
// that is for whoever knows what was edited.
import type { Answers } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { causesOf, PAGE } from './causes.ts'
import { names, rules } from './declared.ts'
import { dressed } from './dressed.ts'
import { type Finding, traced } from './finding.ts'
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

export function inFrame(before: Remembered, after: Remembered, { to, typed }: Paired, told: ReadonlySet<string>): Framed {
  const both = laid(before, after, to), wrote = wroteIn(both, typed), causes = causesOf(both, typed, wrote)
  const seen: Finding[] = [...dressed(both, causes, wrote.room), ...shifted(both, causes, wrote), ...lost(both, causes, wrote)]
  // The rules know what hangs on them when all else has asked for its causes.
  const findings = [...names(causes, told), ...rules(causes, typed), ...wrote.findings, ...seen]
  findings.push(...unexplained(both, findings))
  if (typed) {
    const count = (r: Remembered) => Object.keys(r.worn.looks).length, still = to.size
    findings.unshift({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text: `the page was typed anew: ${[`${still} elements are still there`, `${count(before) - still} are gone`, `${count(after) - still} are new`].join(', ')}` } })
  }
  const all = typed ? ofPage(findings) : findings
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
