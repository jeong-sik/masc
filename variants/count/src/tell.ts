// What is told of a drawing beside its numbers, and the whole of it in the few
// lines that its author needs to read. What is wrong comes first, and each line
// says where. The add-on writes the same lines, with its own verdicts.
import eyes from '../data/eyes.json' with { type: 'json' }
import { cssName } from './css.ts'
import type { Frame, Seen } from './eyes/look.ts'
import { sayUnread } from './eyes/unread.ts'
import { lengthOf, nameOf } from './frames.ts'
import { sayUsual } from './habits.ts'
import type { Bound, Reading } from './protocol.ts'
import { partOf, type Stray } from './stray.ts'
import { local, type Made, swapped } from './studio.ts'
import { verdictOf } from './verdict.ts'

const MOST_OF_A_KIND = 4, MOST_KEPT = 12
/** A list with what is left out told, so that a short one is not read as all. */
const some = (lines: readonly string[], most = MOST_OF_A_KIND) => [...lines.slice(0, most), ...(lines.length > most ? [`and ${lines.length - most} more`] : [])]
const group = (title: string, lines: readonly string[]) => (lines.length ? [title, ...lines.map(l => `  ${l}`)] : [])

/** What the draft refers to and is not there. */
export const lackingIn = ({ unnamed, missing, parts, misplaced, refused }: Made): string[] => [
  ...some(unnamed.map(name => `var(${name}) has no value: no line of the foundation decides it`)),
  ...missing.map(name => `there is no asset named ${name}`),
  ...parts.unknown.map(name => `there is no part named ${name}`),
  ...parts.circular.map(name => `the part ${name} contains itself`),
  ...parts.inDrawing.map(name => `the part ${name} is not drawn inside an svg; repeat a shape there with symbol and use`),
  ...some(parts.unplaced.map(({ at, part, slot }) => `what is written in ${at} is not drawn: the part ${part} has no slot${slot && ` named ${slot}`}`)),
  ...some(misplaced.map(({ at, tag, holder }) => `${at}, a ${tag}, cannot stand in ${holder ? `${holder.at}, a ${holder.tag}` : 'the page itself'}; a browser takes it out`)),
  ...some(refused.map(address => `nothing outside the sheet is loaded: ${address.slice(0, 100)}`)),
]

function sayStray({ property, value, at, times, nearest }: Stray): string {
  const hint = nearest ? `; ${partOf(`var(${cssName(nearest.name)})`, nearest.share)} ${nearest.same ? 'looks the same' : 'is the nearest'}` : ''
  return `${property}: ${value} (${at}${times > 1 ? `, ${times}x` : ''})${hint}`
}

const byWidth = (frames: readonly Frame[]) => frames.toSorted((a, b) => a.width - b.width).map(nameOf).join(', ')

/** What was planted into pages that look right and was not found, so that nobody takes silence for praise. */
const UNSEEN = eyes.counted.kinds.flatMap(kind => ('unseen' in kind ? [kind.unseen] : []))

/** A place that is a third of the screen wide and two thirds high, with nothing on it. */
export const emptyIn = ({ frame, room }: Pick<Seen, 'frame' | 'room'>): string[] => (room && !frame.fixed && room.width * 3 >= frame.width && room.height * 3 >= frame.height * 2
  ? [`nothing stands in ${room.width}x${room.height}px from ${room.x},${room.y} at ${nameOf(frame)}`] : [])

/** What is worth knowing and breaks nothing. */
export const notesOn = ({ shown, between, bounds, fonts, stray, unfetched, lacking, stilled }: Made): string[] => [
  ...(between.measured.length ? [`measured without a picture too: ${byWidth(between.measured)}`] : []),
  ...(between.left.length ? [`not looked at, though the page can break there: ${byWidth(between.left)}`] : []),
  ...shown.flatMap(({ seen }) => emptyIn(seen)),
  ...(stilled.length ? [`nothing runs in a drawing, so this was left out: ${some(stilled).join(', ')}`] : []),
  ...shown.map(({ seen: { frame, facts, whole } }) => ({ frame, long: lengthOf(frame, facts.height), drawn: whole.height })).filter(({ long, drawn }) => long > drawn)
    .map(({ frame, long, drawn }) => `the page is ${long}px long at ${nameOf(frame)}, and only its first ${drawn}px were drawn`),
  ...group('fonts', [
    ...fonts.filter(f => !f.named).map(f => `no style gives some words a font; this browser sets them in "${f.drew}", and another can take a different one`),
    ...fonts.filter(f => f.named && swapped(f)).map(f => `"${f.asked}" is not here; ${f.drew} drew it`),
    ...fonts.filter(f => f.named && local(f) && !swapped(f)).map(f => `"${f.asked}" is only on this machine; elsewhere another font draws it`),
    ...unfetched.map(({ family, why }) => `"${family}" could not be fetched: ${why}`),
    ...lacking.map(({ family, letters }) => `"${family}" has no ${[...letters].join(', ')}; another font draws ${[...letters].length > 1 ? 'them' : 'it'}`),
  ]),
  ...(bounds.some(b => b.sort !== 'house') || stray.some(s => s.nearest) ? group('written out instead of named', (['colour', 'size', 'face', 'time'] as const).flatMap(sort => some(stray.filter(s => s.sort === sort).map(sayStray)))) : []),
  ...sayUnread(shown.map(s => s.seen.unread)),
  ...(UNSEEN.length ? [`not looked at: ${UNSEEN.join(', ')}`] : []),
]

/** The readings that break a promise, and those that would if its author did not want them so. */
function judged(bound: Bound): { readonly kind: 'kept' | 'broken' | 'unmeasured'; readonly by: readonly Reading[]; readonly meant: readonly Reading[] } {
  const plain = bound.readings.filter(r => r.meant === undefined), meant = verdictOf(bound, bound.readings.filter(r => r.meant !== undefined)), verdict = verdictOf(bound, plain)
  // A promise whose readings are all meant has nothing left to break it.
  const kind = verdict.kind === 'unmeasured' && bound.readings.length ? 'kept' : verdict.kind
  return { kind, by: verdict.kind === 'broken' ? verdict.by : [], meant: meant.kind === 'broken' ? meant.by : [] }
}

/** With what was measured nearest to its bound, so that one that only just holds is seen. */
function withItsMeasure({ text, readings }: Bound): string {
  const nearest = readings.find(r => r.meant === undefined)
  return nearest ? `${text} (${nearest.say})` : text
}

export function tell(made: Made): string {
  const all = made.bounds.map(bound => ({ bound, ...judged(bound) })), own = all.filter(b => b.bound.sort !== 'house'), house = all.filter(b => b.bound.sort === 'house')
  const broken = own.filter(b => b.kind === 'broken'), kept = own.filter(b => b.kind === 'kept'), unmeasured = own.filter(b => b.kind === 'unmeasured')
  return [
    `drawn at ${made.shown.map(({ seen }) => `${nameOf(seen.frame)} (${seen.whole.width}x${seen.whole.height}px)`).join(', ')}`,
    ...(broken.length ? group(`promises: ${broken.length} of ${own.length} broken`, broken.map(({ bound, by }) => `keep ${bound.text}: ${by[0]!.say}`)) : []),
    ...(kept.length ? [`promises kept: ${some(kept.map(({ bound }) => withItsMeasure(bound)), MOST_KEPT).join(' · ')}`] : []),
    ...group('nothing in the drawing to hold these against', unmeasured.map(({ bound }) => `keep ${bound.text}`)),
    ...group('to fix', [...house.flatMap(({ by }) => some(by.map(r => r.say))), ...lackingIn(made)]),
    ...group('meant by its author', all.flatMap(({ meant }) => some(meant.map(r => `${r.say} (${r.meant})`)))),
    ...notesOn(made),
    ...(made.usual ? [sayUsual(made.usual)] : []),
  ].join('\n')
}
