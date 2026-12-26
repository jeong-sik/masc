// What is told of a drawing beside its numbers, and the whole of it in the few
// lines that its author needs to read. What is wrong comes first, and each line
// says where. The add-on writes the same lines, with its own verdicts.
import { nameOf } from './frames.ts'
import type { Bound, Reading } from './protocol.ts'
import type { Stray } from './stray.ts'
import { local, type Made, swapped } from './studio.ts'
import { verdictOf } from './verdict.ts'

const MOST_OF_A_KIND = 4
/** A list with what is left out told, so that a short one is not read as all. */
const some = (lines: readonly string[]) => [...lines.slice(0, MOST_OF_A_KIND), ...(lines.length > MOST_OF_A_KIND ? [`and ${lines.length - MOST_OF_A_KIND} more`] : [])]
const group = (title: string, lines: readonly string[]) => (lines.length ? [title, ...lines.map(l => `  ${l}`)] : [])

/** What the draft refers to and is not there. */
export const lackingIn = ({ unnamed, missing, parts, refused }: Made): string[] => [
  ...some(unnamed.map(name => `var(${name}) has no value: no line of the foundation decides it`)),
  ...missing.map(name => `there is no asset named ${name}`),
  ...parts.unknown.map(name => `there is no part named ${name}`),
  ...parts.circular.map(name => `the part ${name} contains itself`),
  ...some(refused.map(address => `nothing outside the sheet is loaded: ${address.slice(0, 100)}`)),
]

const SAME_COLOUR = 0.02, SAME_NUMBER = 1e-6
function sayStray(s: Stray): string {
  const near = s.nearest, name = near && `var(--${near.name.replaceAll('.', '-')})`
  const hint = !near ? '' : s.sort === 'colour' && near.off < SAME_COLOUR ? `; it looks the same as ${name}` : s.sort !== 'colour' && near.off < SAME_NUMBER ? `; ${name} is the same` : `; nearest is ${name}`
  return `${s.property}: ${s.value} (${s.at}${s.times > 1 ? `, ${s.times}x` : ''})${hint}`
}

function unmeasuredNotes(shown: Made['shown']): string[] {
  const byKey = new Map<string, { readonly check: string; readonly lines: number; readonly why: string; readonly frames: string[] }>()
  for (const { seen: { frame, unmeasured } } of shown) {
    const at = nameOf(frame)
    for (const u of unmeasured) {
      const key = `${u.check}|${u.lines}|${u.why}`, prev = byKey.get(key)
      if (prev) { if (!prev.frames.includes(at)) prev.frames.push(at) }
      else byKey.set(key, { check: u.check, lines: u.lines, why: u.why, frames: [at] })
    }
  }
  return [...byKey.values()].map(({ check, lines, why, frames }) =>
    `${frames.length < shown.length ? `${frames.join(', ')}: ` : ''}${check}: ${lines} ${lines === 1 ? 'line was' : 'lines were'} not measured (${why})`)
}

/** What is worth knowing and breaks nothing. */
export const notesOn = ({ shown, bounds, fonts, stray, unfetched, lacking, scripts }: Made): string[] => [
  ...shown.flatMap(({ seen: { frame, facts, whole } }) => (!frame.fixed && facts.height > whole.height ? [`the page is ${facts.height}px long at ${nameOf(frame)}, and only its first ${whole.height}px were drawn`] : [])),
  ...(scripts ? ['scripts and event handlers in the sheet do not run in the drawing or in page.html'] : []),
  ...group('not measured', unmeasuredNotes(shown)),
  ...group('fonts', [
    ...fonts.filter(swapped).map(f => `"${f.asked}" is not here; ${f.drew} drew it`),
    ...fonts.filter(local).filter(f => !swapped(f)).map(f => `"${f.asked}" is only on this machine; elsewhere another font draws it`),
    ...unfetched.map(({ family, why }) => `"${family}" could not be fetched: ${why}`),
    ...lacking.map(({ family, letters }) => `"${family}" has no ${[...letters].join(', ')}; another font draws ${[...letters].length > 1 ? 'them' : 'it'}`),
  ]),
  ...(bounds.some(b => b.sort !== 'house') || stray.some(s => s.nearest) ? group('written out instead of named', (['colour', 'size', 'face', 'time'] as const).flatMap(sort => some(stray.filter(s => s.sort === sort).map(sayStray)))) : []),
]

/** The readings that break a promise, and those that would if its author did not want them so. */
function judged(bound: Bound): { readonly kind: 'kept' | 'broken' | 'unmeasured'; readonly by: readonly Reading[]; readonly meant: readonly Reading[] } {
  const plain = bound.readings.filter(r => r.meant === undefined), meant = verdictOf(bound, bound.readings.filter(r => r.meant !== undefined)), verdict = verdictOf(bound, plain)
  // A promise whose readings are all meant has nothing left to break it.
  const kind = verdict.kind === 'unmeasured' && bound.readings.length ? 'kept' : verdict.kind
  return { kind, by: verdict.kind === 'broken' ? verdict.by : [], meant: meant.kind === 'broken' ? meant.by : [] }
}

export function tell(made: Made): string {
  const all = made.bounds.map(bound => ({ bound, ...judged(bound) })), own = all.filter(b => b.bound.sort !== 'house'), house = all.filter(b => b.bound.sort === 'house')
  const broken = own.filter(b => b.kind === 'broken'), kept = own.filter(b => b.kind === 'kept'), unmeasured = own.filter(b => b.kind === 'unmeasured')
  return [
    `drawn at ${made.shown.map(({ seen }) => `${nameOf(seen.frame)} (${seen.whole.width}x${seen.whole.height}px)`).join(', ')}`,
    ...(broken.length ? group(`promises: ${broken.length} of ${own.length} broken`, broken.map(({ bound, by }) => `keep ${bound.text}: ${by[0]!.say}`)) : []),
    ...(kept.length ? [`promises: ${kept.length === own.length ? `all ${kept.length}` : kept.length} kept`] : []),
    ...group('nothing in the drawing to hold these against', unmeasured.map(({ bound }) => `keep ${bound.text}`)),
    ...group('to fix', [...house.flatMap(({ by }) => some(by.map(r => r.say))), ...lackingIn(made)]),
    ...group('meant by its author', all.flatMap(({ meant }) => some(meant.map(r => `${r.say} (${r.meant})`)))),
    ...notesOn(made),
  ].join('\n')
}
