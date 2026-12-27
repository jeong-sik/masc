// What is told of a drawing beside its numbers, and the whole of it in the few
// lines that its author needs to read. What is wrong comes first, and each line
// says where. The add-on writes the same lines, with its own verdicts.
import eyes from '../data/eyes.json' with { type: 'json' }
import { isA11yPass } from './a11y.ts'
import type { Below } from './between.ts'
import { cssName } from './css.ts'
import { quoted } from './difference/say.ts'
import type { Frame, Seen } from './eyes/look.ts'
import { sayUnread } from './eyes/unread.ts'
import { few } from './few.ts'
import type { Unheld } from './fonts.ts'
import { lengthOf, nameOf } from './frames.ts'
import { sayBorrowed } from './parts/borrowed.ts'
import { atRest } from './parts/sheet.ts'
import { tellKit } from './parts/tell.ts'
import type { Bound, Reading } from './protocol.ts'
import { partOf, type Stray } from './stray.ts'
import { local, type Made, swapped } from './studio.ts'
import { sayUsual } from './usual.ts'
import { verdictOf } from './verdict.ts'

const MOST_OF_A_KIND = 4, MOST_IN_A_LINE = 12, MOST_OF_AN_ADDRESS = 100
/** A list with what is left out told, so that a short one is not read as all. */
const some = (lines: readonly string[], most = MOST_OF_A_KIND) => [...lines.slice(0, most), ...(lines.length > most ? [`and ${lines.length - most} more`] : [])]
const group = (title: string, lines: readonly string[]) => (lines.length ? [title, ...lines.map(l => `  ${l}`)] : [])

/** Stands before all else that is told of a draft without a page, where a page would be shown. */
export const pageless = ({ specimen, shown }: Pick<Made, 'specimen' | 'shown'>): string[] =>
  (specimen && shown.some(s => !s.parts) ? ['there is no page yet, so this is a specimen of what is decided; promises about a page are measured once there is one'] : [])

/** What the draft refers to and is not there. A picture that stands empty tells of its file itself. */
export function lackingIn({ shown, unnamed, missing, parts, misplaced, vain, refused }: Pick<Made, 'shown' | 'unnamed' | 'missing' | 'parts' | 'misplaced' | 'vain' | 'refused'>): string[] {
  const told = new Set(shown.flatMap(({ seen }) => seen.facts.pictures.map(p => p.lost))), files = new Map(missing.map(name => [`asset:${name}`, name]))
  const unmoved = new Map(shown.flatMap(({ seen }) => seen.facts.unmoved.map(({ name, at }) => [name, at] as const)))
  /** What is wrong in the text of a part is told by its place there, as `day-row/e2`, and once, however often the part is used. */
  const where = (mark: string) => mark.replace(/^(.*)\//, (_, place: string) => `${parts.built.places[place]?.part ?? place}/`), once = (lines: readonly string[]) => some([...new Set(lines)])
  /** One line for all places with the same fault. */
  const wherever = <T extends { readonly at: string }>(all: readonly T[], say: (places: string, one: T) => string) =>
    some([...Map.groupBy(all, one => say('', one)).values()].map(same => say(few([...new Set(same.map(({ at }) => where(at)))]), same[0]!)))
  return [
    ...some(unnamed.map(name => `var(${name}) has no value: no line of the foundation decides it`)),
    ...some([...unmoved].map(([name, at]) => `there is no @keyframes named ${name}, so nothing moves by it (${at})`)),
    ...[...files].filter(([address]) => !told.has(address)).map(([, name]) => `there is no picture named ${name}: send its file in pictures`),
    ...parts.unknown.map(name => `there is no part named ${name}: send it in parts`),
    ...parts.circular.map(name => `the part ${name} contains itself`),
    ...parts.inDrawing.map(name => `the part ${name} is not drawn inside an svg; repeat a shape there with symbol and use`),
    ...wherever(parts.unplaced, (places, { part, slot }) => `what is written in ${places} is not drawn: the part ${part} has no slot${slot && ` named ${slot}`}`),
    ...wherever(parts.untaken, (places, { part, names, takes }) => `${few(names)} on ${places} ${names.length > 1 ? 'go' : 'goes'} nowhere: the part ${part} takes ${takes.length ? few(takes) : 'no attribute'}`),
    ...wherever(parts.unclosed, (places, { tag, by }) => `${by ? `a ${by}` : 'the end of the text'} closes ${places} before any </${tag}> does`),
    ...once(misplaced.map(({ at, tag, holder }) => {
      // The outermost element of a part has the mark of its place, which is another one each time that the part is used.
      const around = !holder ? 'the page itself' : at.startsWith(`${holder.at}/`) ? `the ${holder.tag} around it` : `${where(holder.at)}, a ${holder.tag}`
      return `${where(at)}, a ${tag}, cannot stand in ${around}; a browser takes it out`
    })),
    ...some(vain.map(({ asks, name, of }) => (asks === 'element'
      ? `the style${of ? ` of ${of}` : ''} speaks of ${name}, which is no element on the page: write the rule for what the part draws`
      : `{${name}} in the style of ${of} is not filled, since that style stands once for all its places: put style="--${name}: {${name}}" on an element, and write var(--${name}) in the style`))),
    ...some(refused.filter(address => !told.has(address) && !files.has(address)).map(address => `nothing outside the page is loaded: ${quoted(address, MOST_OF_AN_ADDRESS)}`)),
  ]
}

function sayStray({ property, value, at, times, nearest }: Stray): string {
  const isOne = nearest?.names.length === 1, looks = nearest?.same ? `${isOne ? 'looks' : 'look'} the same` : `${isOne ? 'is' : 'are'} the nearest`
  const hint = nearest ? `; ${partOf(few(nearest.names.map(name => `var(${cssName(name)})`)), nearest.share)} ${looks}` : ''
  return `${property}: ${value} (${at}${times > 1 ? `, ${times}x` : ''})${hint}`
}

/** The name of a poster says how large it is, unless it has more rows than a picture can have. */
const drawnAt = ({ frame, whole }: Seen) => (frame.fixed && whole.height === frame.height ? nameOf(frame) : `${nameOf(frame)} (${whole.width}x${whole.height}px)`)
const byWidth = (frames: readonly Frame[]) => frames.toSorted((a, b) => a.width - b.width).map(nameOf).join(', ')

/** What was planted into pages that look right and was not found, so that nobody takes silence for praise. */
const UNSEEN = eyes.counted.kinds.flatMap(kind => ('unseen' in kind ? [kind.unseen] : []))

/** Places where nothing stands. Held against 60 pages that people made, none of them is told to end too early, at 1280 or at 390. */
export function emptyIn(shown: readonly Pick<Seen, 'frame' | 'ends' | 'room'>[]): string[] {
  const early = shown.flatMap(({ frame, ends }) => (ends ? [`${ends} of ${frame.height}px at ${nameOf(frame)}`] : []))
  return [
    ...(early.length ? [`nothing stands below ${few(early)}; each of 60 pages that people made goes on to the end of its screen, or stands in the middle`] : []),
    ...shown.flatMap(({ frame, room }) => (room ? [`nothing stands in ${room.width}x${room.height}px from ${room.x},${room.y} at ${nameOf(frame)}`] : [])),
  ]
}

/** A picture says little about these: they can be missing from it, and stand on another machine in any font. */
function sayUnheld({ first, last, letters }: Unheld, shown: Made['shown']): string {
  const all = [...letters], them = all.length > 1 ? 'them' : 'it'
  const at = [...new Set(shown.flatMap(({ seen }) => seen.nodes.filter(n => n.family === first && all.some(letter => n.words.includes(letter))).map(n => atRest(n.mark))))]
  return `no font that comes with the page has ${few(all)}${at.length ? ` at ${few(at)}` : ''}: each machine draws ${them} in a font of its own, or not at all; name one that has ${them} after "${last}"`
}

/** Somebody who draws a page for a desk alone can have good reasons, and says them in the foundation. */
const sayBelow = ({ narrowest, turns }: Below): string =>
  `not looked at here: how it stands on a phone${turns.length ? `, and what its rules change at ${few(turns.map(turn => `${turn}px`))}` : ''}, since ${narrowest}px is the narrowest that it was drawn or measured at; ` +
  'draw it at 390, or say on the line screen, after because, why nobody opens it on one'

/** What is told of the parts. By day and by night most of it is the same, and that is told once. */
function kitIn(shown: Made['shown']): string[] {
  const all = shown.flatMap(({ seen, parts }) => (parts ? [{ frame: nameOf(seen.frame), lines: tellKit(parts.kit, parts.came) }] : []))
  return [...Map.groupBy(all.flatMap(({ frame, lines }) => lines.map(say => ({ frame, say }))), one => one.say)].map(([say, here]) => (here.length < all.length ? `${here.map(one => one.frame).join(', ')}: ${say}` : say))
}

/** What is worth knowing and breaks nothing. */
export const notesOn = ({ specimen, crowded, shown, borrowed, between, fonts, stray, unused, unfetched, lacking, unheld, stilled, a11y, briefFindings, usual }: Made, today = new Date()): string[] => [
  ...kitIn(shown),
  // On the page itself they have it.
  ...(shown.some(s => s.parts) ? sayBorrowed(borrowed) : []),
  ...crowded,
  ...(between.measured.length ? [`measured without a picture too: ${byWidth(between.measured)}`] : []),
  ...(between.left.length ? [`not looked at, though the page can break there: ${byWidth(between.left)}`] : []),
  ...(specimen ? [] : emptyIn(shown.map(({ seen }) => seen))),
  ...(stilled.length ? [`nothing runs in a drawing, so this was left out: ${some(stilled).join(', ')}`] : []),
  ...shown.map(({ seen: { frame, facts, whole } }) => ({ frame, long: lengthOf(frame, facts.height), drawn: whole.height })).filter(({ long, drawn }) => long > drawn)
    .map(({ frame, long, drawn }) => `the page is ${long}px long at ${nameOf(frame)}, and only its first ${drawn}px were drawn`),
  ...group('fonts', [
    ...fonts.filter(f => !f.named).map(f => `no style gives some words a font; this browser sets them in "${f.drew}", and another can take a different one`),
    ...fonts.filter(f => f.status !== undefined).map(f => {
      const usedBy = (f.used?.length ? f.used : f.drew ? [f.drew] : []).join(', ') || 'none'
      const tail = f.detail ? `: ${f.detail}` : ''
      return `"${f.asked}" ${f.status} (browser used: ${usedBy})${tail}`
    }),
    ...fonts.filter(f => f.named && f.status === undefined && swapped(f)).map(f => `"${f.asked}" is not here; ${f.drew} drew it`),
    ...fonts.filter(f => f.named && f.status === undefined && local(f) && !swapped(f)).map(f => `"${f.asked}" is only on this machine; elsewhere another font draws it`),
    ...unfetched.map(({ family, why }) => `"${family}" could not be fetched: ${why}`),
    ...unheld.map(u => sayUnheld(u, shown)),
    ...lacking.map(l => ({ ...l, letters: [...l.letters].filter(letter => !unheld.some(u => u.letters.includes(letter))) })).filter(l => l.letters.length)
      .map(({ family, letters }) => `"${family}" has no ${letters.join(', ')}; another font draws ${letters.length > 1 ? 'them' : 'it'}`),
  ]),
  ...group('a11y', specimen ? [] : some([...new Set(a11y.filter(c => !isA11yPass(c)).map(c => c.say))])),
  ...group('not in the brief', specimen ? [] : some(briefFindings.map(f => f.say))),
  ...group('written out instead of named', (['colour', 'size', 'face', 'time'] as const).flatMap(sort => some(stray.filter(s => s.sort === sort).map(sayStray)))),
  ...(unused.length ? [`decided and used nowhere: ${some(unused, MOST_IN_A_LINE).join(', ')}`] : []),
  ...(between.below ? [sayBelow(between.below)] : []),
  ...sayUnread(shown.map(s => s.seen.unread)),
  ...(UNSEEN.length ? [`not looked at: ${UNSEEN.join(', ')}`] : []),
  ...(usual ? [sayUsual(usual, today)] : []),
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
    `drawn at ${made.shown.map(({ seen }) => drawnAt(seen)).join(', ')}`,
    ...pageless(made),
    ...(broken.length ? group(`promises: ${broken.length} of ${own.length} broken`, broken.map(({ bound, by }) => `keep ${bound.text}: ${by[0]!.say}`)) : []),
    ...(kept.length ? [`promises kept: ${some(kept.map(({ bound }) => withItsMeasure(bound)), MOST_IN_A_LINE).join(' · ')}`] : []),
    ...group('nothing in the drawing to hold these against', unmeasured.map(({ bound }) => `keep ${bound.text}`)),
    // What is not there can be why something else looks wrong.
    ...group('to fix', [...lackingIn(made), ...house.flatMap(({ by }) => some(by.map(r => r.say)))]),
    ...group('meant by its author', all.flatMap(({ meant }) => some(meant.map(r => `${r.say} (${r.meant})`)))),
    ...notesOn(made),
  ].join('\n')
}
