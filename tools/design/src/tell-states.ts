// Tells what came of putting elements into a state: first where nothing shows
// it, then what goes wrong in it, and then what changes.
import { lines } from './difference/lines.ts'
import { marks, quoted } from './difference/say.ts'
import type { Able } from './eyes/able.ts'
import { MEASURED_TO, TALLEST } from './eyes/look.ts'
import { fitting } from './fitting.ts'
import { sayBroken } from './fresh.ts'
import type { State } from './protocol.ts'
import { MOST, type Nothing, type States, type Tried } from './states.ts'

const WHEN: Readonly<Record<State, string>> = {
  hover: 'under the pointer', focus: 'with the focus', pressed: 'while it is pressed', open: 'once it is open', checked: 'when it is checked', disabled: 'when it is disabled', wrong: 'with a wrong value',
}
/** What can be so. */
const KINDS: Readonly<Record<State, string>> = {
  hover: 'link, button or rule with :hover', pressed: 'link, button or rule with :active', focus: 'link, button, field or tabindex',
  open: 'details, dialog, popover or aria-expanded (the list of a select is drawn by the system)', checked: 'checkbox, radio, switch or tab', disabled: 'button or field', wrong: 'field',
}
const FEW_WORDS = 20, FEW_CHANGES = 4, FEW_FLAWS = 8
// WCAG 2.2: 2.4.11/2.4.13, between the same points with the focus and without it.
const CLEAR = 3
const BUBBLE = ', but for a bubble of the browser when the form is sent'

/** What it means that nothing which is drawn shows the state. */
export function silent(state: State, { typed, hand, bubble }: Pick<Able, 'typed' | 'hand' | 'bubble'>): string {
  switch (state) {
    case 'hover': return `nothing changes under the pointer${hand ? ', which becomes a hand' : ''}`
    case 'focus': return typed ? 'only the blinking line in it shows the focus' : 'nothing shows the focus, so whoever uses a keyboard does not see where they are (WCAG 2.4.7)'
    case 'pressed': return 'nothing shows that it is pressed'
    case 'open': return 'nothing opens; on the page a script can do it, and a drawing runs none'
    case 'checked': return 'it looks the same checked and unchecked'
    case 'disabled': return 'it looks as if it could still be used'
    case 'wrong': return `nothing shows that its value is wrong (WCAG 3.3.1)${bubble ? BUBBLE : ''}`
  }
}
/** What is to be said where nothing shows the state. Elements of which the same is said are told together. */
function unshown(state: State, one: Tried): string | undefined {
  const { noticed: { points }, changes: { findings }, moves, around } = one
  if (moves.length) return undefined
  if (points) return !findings.length && around !== undefined ? `nothing changes ${WHEN[state]} but what ${around} around it does` : undefined
  return silent(state, one)
}

/** Words came with it, written in the page or added by the styles. */
const speaks = ({ changes: { laid } }: Tried): boolean => laid.things.some(({ was, is }) => {
  if (!is?.node) return false
  return (!!is.node.words && !was?.node) || [[was?.dress.before, is.dress.before], [was?.dress.after, is.dress.after]].some(([wore, wears]) => /[^"'\s]/.test(wears?.['content'] ?? '') && JSON.stringify(wore) !== JSON.stringify(wears))
})

/** What it means that so little contrast shows the state. Of the others a little can be enough. */
export function faint(state: State, contrast: number): string | undefined {
  if (contrast >= CLEAR) return undefined
  const by = `${Math.floor(contrast * 10) / 10}:1`
  if (state === 'focus') return `the focus is hard to see: it changes what is there by ${by}, and ${CLEAR}:1 is clear (WCAG 2.4.11/2.4.13)`
  return state === 'checked' ? `checked and unchecked are hard to tell apart: they differ by ${by}, and ${CLEAR}:1 is clear` : undefined
}
/** What is seen of the state, and is not enough. */
function lacking(state: State, one: Tried): string | undefined {
  const { noticed: { contrast }, moves, bubble } = one, pale = moves.length ? undefined : faint(state, contrast)
  if (pale !== undefined) return pale
  return state === 'wrong' && !speaks(one) ? `no words say what is wrong, unless a script writes them (WCAG 3.3.1)${bubble ? BUBBLE : ''}` : undefined
}

export function tellStates(state: State, frame: string, { tried, flaws, broken, left, unseen, picture }: States): string[] {
  const order = new Map(tried[0]?.changes.laid.things.map((t, i) => [t.mark, i]))
  const name = ({ mark, tag, words, was, alike }: Able) => `${mark} ${tag}${words ? ` ${quoted(words, FEW_WORDS)}` : ''}${was ? ', written so' : ''}${alike.length ? ` (and ${marks(alike, order)})` : ''}`
  const changes = ({ changes, mark }: Tried): string => {
    const all = lines([changes], mark).map(c => c.say)
    return [...all.slice(0, FEW_CHANGES), ...(all.length > FEW_CHANGES ? [`and ${all.length - FEW_CHANGES} more changes`] : [])].join('; ')
  }
  /** Those of which the same is said, in one line. */
  const together = (say: (one: Tried) => string | undefined, more: (one: Tried) => string): string[] =>
    [...Map.groupBy(tried, say)].flatMap(([text, all]) => (text === undefined ? [] : [`${text}: ${all.map(one => name(one) + more(one)).join(', ')}`]))
  const many = tried.reduce((sum, t) => sum + 1 + t.alike.length, 0), seen = tried.filter(t => unshown(state, t) === undefined)
  const below = tried.filter(({ box }) => box.y + box.height > TALLEST).map(t => t.mark)
  const sizes = [...new Set(picture.shown.map(share => Math.round(share * 100)))], wrong = [...sayBroken(broken), ...flaws.map(f => f.say)]
  const first = [
    `${state} at ${frame}, tried on ${tried.length === 1 ? name(tried[0]!) : `${tried.length} elements`}${many > tried.length ? `, for ${many} in all; those in brackets are written alike` : ''}`,
    `the picture shows each twice, on the left without it and on the right ${WHEN[state]}, at ${sizes.join(' to ')}% of its size`,
    ...together(t => unshown(state, t), t => { const wears = t.noticed.points ? '' : changes(t); return wears ? ` (what changes is not seen: ${wears})` : '' }),
    ...together(t => (seen.includes(t) ? lacking(state, t) : undefined), () => ''),
    ...wrong.slice(0, FEW_FLAWS).map(say => `only ${WHEN[state]}: ${say}`),
    ...(wrong.length > FEW_FLAWS ? [`and ${wrong.length - FEW_FLAWS} more such flaws`] : []),
    ...(below.length ? [`${MEASURED_TO}, and not in ${marks(below, order)}`] : []),
  ]
  const last = [
    ...(left.length ? [`not tried, being more than ${MOST} kinds: ${marks(left, order)}`] : []),
    ...(unseen.length ? [`not drawn at rest, so not tried: ${marks(unseen, order)}`] : []),
  ]
  const each = seen.map(t => `${name(t)}: ${[...t.moves.map(m => `moves by the animation "${m}"`), changes(t) || (t.moves.length ? '' : 'only what the browser itself draws of it changes')].filter(Boolean).join('; ')}`)
  const fit = fitting(each, [...first, ...last]), untold = seen.slice(fit.length).map(t => t.mark)
  return [...first, ...fit, ...(untold.length ? [`there is no room here for what changes in ${marks(untold, order)}; look at one of them alone`] : []), ...last]
}

/** Why there is nothing to show. */
export function tellNothing(state: State, frame: string, at: string | undefined, { missing, unseen }: Nothing): string {
  if (missing) return `there is no ${at} in the drawing at ${frame}`
  if (unseen.length) return `what could be tried there is not drawn at ${frame}: ${unseen.slice(0, MOST).join(', ')}`
  return `there is no ${KINDS[state]} ${at === undefined ? 'on the page' : `at ${at}`}`
}
