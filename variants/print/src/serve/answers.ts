// What this program answers, a function for each question.
import { fold, side } from '../board.ts'
import { carry } from '../carry/carry.ts'
import { print, type Printed } from '../carry/print.ts'
import { tar } from '../carry/tar.ts'
import { differ } from '../difference/differ.ts'
import { MARK, TooMuch } from '../expand.ts'
import type { Eyes } from './browser.ts'
import type { Bytes } from './bytes.ts'
import { Refusal } from '../expression.ts'
import type { Fetcher } from '../fetch.ts'
import { type FontFolder, withCustomWhole } from '../fonts.ts'
import { nameOf } from '../frames.ts'
import { lift } from '../lift/lift.ts'
import { outline } from '../outline.ts'
import type { Answers, Ask, Piece, Question, Shown } from '../protocol.ts'
import { remember, type Remembered } from '../remember.ts'
import { type Hand, openHand } from '../studio.ts'
import { lackingIn, notesOn, pageless } from '../tell.ts'
import { tellCases } from '../tell-cases.ts'
import { tellMoments, tellStill } from '../tell-moments.ts'
import { tellNothing, tellStates } from '../tell-states.ts'
import { tellStress, tellUnchanged } from '../tell-stress.ts'
import { wantedBy } from '../wanted.ts'
import { frameOf, jobOf } from './draft.ts'
import { edited } from './edits.ts'
import { elementAt } from './element.ts'
import { within } from './limits.ts'
import { readChanges, readLines } from './lines.ts'
import { inspectAt, placeAt } from './place.ts'
import { refuse, Refused } from './refused.ts'
import { sheetsOf, wishOf } from './wish.ts'

export interface Kit { readonly bytes: Bytes; readonly eyes: Eyes; readonly fonts: FontFolder; readonly fetcher: Fetcher; readonly ending: AbortSignal }

type Asked = Exclude<Ask, 'hello'>
export type Answerer = { readonly [A in Asked]: (question: Extract<Question, { readonly ask: A }>) => Promise<Answers[A]> }

const MARKED = /^e\d+(\/e\d+)*$/
const heavy = (problem: unknown): never => { throw problem instanceof TooMuch ? new Refused('too_heavy', [problem.message]) : problem }
const unread = (problem: unknown): never => { throw problem instanceof Refusal ? new Refused('unreadable', [problem.message]) : problem }

export function openAnswers({ bytes, eyes, fonts, fetcher, ending }: Kit): Answerer {
  const facts = async (name: string): Promise<Remembered> => JSON.parse((await bytes.find(name, 'the facts of a drawing')).toString('utf8')) as Remembered
  const texts = async (sheet: string, parts: readonly Piece[]) => {
    const read = async (name: string, what: string) => (await bytes.find(name, what)).toString('utf8')
    return { sheet: await read(sheet, 'the page'), parts: await Promise.all(parts.map(async p => ({ name: p.name, text: await read(p.text, `the part ${p.name}`) }))) }
  }
  // One browser draws one thing at a time: two at once take longer than one after the other.
  let before: Promise<unknown> = Promise.resolve()
  const inTurn = <T>(work: (hand: Hand) => Promise<T>): Promise<T> => {
    const done = before.then(() => within(eyes, over => {
      // Fonts are cut without the browser, so a drawing that was given up would go on with them.
      const until = AbortSignal.any([over, ending])
      return work(openHand(eyes, { wear: (used, letters, axes) => fonts.wear(used, letters, axes, until) }))
    })).catch(heavy)
    before = done.catch(() => undefined)
    return done
  }

  return {
    read: async ({ text }) => readLines(text),
    changes: async ({ text, known }) => ({ changes: readChanges(text, known) }),
    frames: async ({ frames }) => ({ frames: frames.map(f => nameOf(frameOf(f))) }),
    async element({ sheet, parts, mark }) {
      const held = await texts(sheet, parts)
      return elementAt(held.sheet, held.parts, mark)
    },
    async edit({ sheet, parts, edits }) {
      const held = await texts(sheet, parts)
      return edited(held.sheet, held.parts, edits)
    },
    async fonts({ draft }) {
      const { html, parts, foundation, fonts: customFonts = [] } = await jobOf(draft, [], bytes)
      const wanted = wantedBy([html, ...parts.map(p => p.html)], foundation?.values ?? new Map())
      const customNames = new Set(customFonts.map(f => f.family.toLowerCase()))
      const filtered = customNames.size
        ? { ...wanted, stacks: wanted.stacks.map(stack => stack.filter(name => !customNames.has(name.toLowerCase()))).filter(stack => stack.length) }
        : wanted
      return { missing: await fetcher.bring(filtered) }
    },
    draw: ({ draft, frames, brief }) => inTurn(async hand => {
      const job = await jobOf(draft, frames.map(frameOf), bytes, brief), made = await hand.make(job), values = job.foundation?.values ?? new Map()
      const keep = async (shown: (typeof made.shown)[number]): Promise<Shown> => {
        const { seen, picture, glance } = shown
        const [a, b, c, d] = await Promise.all([picture, glance, outline({ ...seen, carried: made.carried }, values), JSON.stringify(remember(shown, values, made.parts.built, made.specimen))].map(bytes.put))
        return { frame: nameOf(seen.frame), width: seen.whole.width, height: seen.whole.height, picture: a!, glance: b!, outline: c!, facts: d! }
      }
      return { page: await bytes.put(made.page), frames: await Promise.all(made.shown.map(keep)), bounds: made.bounds, lacking: lackingIn(made), notes: [...pageless(made), ...notesOn(made)], whole: !made.unfetched.length }
    }),
    differ: async ({ before, after, marks }) => differ(await Promise.all(before.map(facts)), await Promise.all(after.map(facts)), marks),
    place: async question => placeAt(await facts(question.facts), question.x, question.y),
    inspect: async question => inspectAt(await facts(question.facts), question.x, question.y),
    look: ({ draft, frame, at, scale, state, stress, moments, cases }) => inTurn(async hand => {
      if ([state, stress, moments, cases].filter(Boolean).length > 1) return refuse('bad_question', 'look at a state, at other content, at moments or at cases, one at a time')
      const odd = [at, ...(cases ?? []).map(one => one.at)].find(mark => mark !== undefined && !MARKED.test(mark))
      if (odd !== undefined) return refuse('no_place', `"${odd}" is not the mark of an element; write one such as e12`)
      const job = await jobOf(draft, [], bytes)
      if (state) {
        const came = await hand.during(job, frameOf(frame), { state, at, scale })
        if (!('tried' in came)) return refuse('no_place', tellNothing(state, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: tellStates(state, frame, came) }
      }
      if (stress) {
        const came = await hand.under(job, frameOf(frame), { stress, at, scale })
        if (!('done' in came)) return refuse('no_place', tellUnchanged(stress, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: tellStress(frame, at, came) }
      }
      if (moments) {
        const came = await hand.after(job, frameOf(frame), { moments, at, scale })
        if (!('moves' in came)) return refuse('no_place', tellStill(frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: tellMoments(frame, at, came) }
      }
      if (cases) {
        const came = await hand.cases(job, frameOf(frame), { cases, at, scale })
        if (!came) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
        const say = tellCases(frame, at, came)
        if (!came.picture) return refuse('no_place', ...say)
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say }
      }
      const seen = await hand.look(job, frameOf(frame), at === undefined ? undefined : `[${MARK}="${at}"]`, scale)
      if (!seen) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
      const { picture, width, height, columns, scale: shrunk } = await fold(eyes, seen)
      const size = `${Math.round(seen.region.width)}x${Math.round(seen.region.height)}px`, cut = columns > 1 ? `, cut into ${columns} columns` : ''
      return { picture: await bytes.put(picture), width, height, say: [`${at ?? 'the whole page'} at ${frame}, ${size}${cut}, shown at ${Math.round(shrunk * seen.scale * 100)}% of its size`] }
    }),
    beside: ({ cells }) => inTurn(async () => {
      const pictures = await Promise.all(cells.map(async c => ({ ...c, picture: await bytes.find(c.picture, `the picture "${c.label}"`) })))
      const { picture, width, height } = await side(eyes, pictures)
      return { picture: await bytes.put(picture), width, height }
    }),
    async carry({ draft, page, pictures, name, version, story, print: asked }) {
      const wish = wishOf(asked), job = await jobOf(draft, [], bytes), sheets = sheetsOf(job, pictures.map(p => frameOf(p.frame)), asked)
      const { html, specimen, lang, foundation, parts, assets, fonts: customFonts = [] } = job, drawn = (await bytes.find(page, 'the page')).toString('utf8')
      const drawings = await Promise.all(pictures.map(async p => ({ frame: nameOf(frameOf(p.frame)), picture: await bytes.find(p.picture, `the picture at ${p.frame}`) })))
      const printed = await Promise.all(sheets.map(f => inTurn(() => print(eyes, drawn, f, wish)).catch((problem: unknown): Printed => {
        // One that takes too much is no reason to go without the rest.
        if (!(problem instanceof Refused) || problem.why !== 'too_heavy') throw problem
        return { files: [], lost: [{ in: 'print/', what: nameOf(f), outcome: 'dropped', say: `There is no picture or page for print: ${problem.message}.` }], say: [] }
      })))
      const { files, lost } = await carry({ name, version, story, lang, foundation, sheet: specimen ? undefined : html, parts, assets, page: drawn, drawings, printed }, withCustomWhole(fonts, customFonts)).catch(heavy), packed = tar(files)
      return { tar: await bytes.put(packed), bytes: packed.length, files: files.map(f => ({ name: f.name, bytes: f.data.length })), lost }
    },
    lift: ({ from, bytes: name, name: called, lang }) => inTurn(async () => lift(from, await bytes.find(name, 'what is to be read'), called, lang, eyes).catch(unread)),
  }
}
