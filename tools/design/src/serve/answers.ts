// What this program answers, a function for each question.
import { AT_TWICE, fold, side } from '../board.ts'
import { carry } from '../carry/carry.ts'
import { tar } from '../carry/tar.ts'
import { differ } from '../difference/differ.ts'
import { MARK, TooMuch } from '../expand.ts'
import type { Eyes } from './browser.ts'
import type { Bytes } from './bytes.ts'
import { Refusal } from '../expression.ts'
import { few } from '../few.ts'
import type { Fetcher } from '../fetch.ts'
import { besides, type FontFolder, withCustomWhole } from '../fonts.ts'
import { nameOf } from '../frames.ts'
import { lift } from '../lift/lift.ts'
import { outline } from '../outline.ts'
import { atRest, readMark } from '../parts/sheet.ts'
import type { Answers, Ask, Piece, Question, Shown } from '../protocol.ts'
import { remember, type Remembered } from '../remember.ts'
import { type Hand, type Job, openHand } from '../studio.ts'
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

export interface Kit { readonly bytes: Bytes; readonly eyes: Eyes; readonly fonts: FontFolder; readonly fetcher: Fetcher; readonly ending: AbortSignal }

type Asked = Exclude<Ask, 'hello'>
export type Answerer = { readonly [A in Asked]: (question: Extract<Question, { readonly ask: A }>) => Promise<Answers[A]> }

const MARKED = /^e\d+(\/e\d+)*$/
/** The sheet of the parts has marks of its own. */
const isMark = (text: string, frame: string): boolean => (frameOf(frame).parts ? readMark(text) !== undefined : MARKED.test(text))
/** Why a mark is no place at this frame, where it is one at another. */
function elsewhere(text: string, frame: string): string | undefined {
  if (frameOf(frame).parts) return MARKED.test(text) ? `"${text}" is an element of the page; at ${frame} name a part, such as act-button or act-button:hover` : undefined
  return readMark(text) && `"${text}" is in a part that stands by itself, as at the frame parts; at ${frame} name the place where the page has it, such as e12/e3`
}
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
  /** The first element that a selector finds stands for it, and has a mark to call it by from then on. */
  const firstOf = async (hand: Hand, job: Job, frame: string, selector: string): Promise<{ readonly at: string; readonly told: readonly string[] }> => {
    const on = frameOf(frame), found = await hand.find(job, on, selector)
    if (!found) return refuse('no_place', `"${selector}" is neither the mark of ${on.parts ? 'a part, such as act-button or act-button:hover' : 'an element, such as e12'}, nor a selector, such as .price`)
    // On the sheet of the parts each of them stands once more in every state.
    const [at, ...more] = new Set(found.marks.map(atRest))
    if (at === undefined) return refuse('no_place', found.all ? `what "${selector}" finds is not drawn at ${frame}` : `"${selector}" finds nothing on the ${on.parts ? 'sheet of the parts' : 'page'}`)
    return { at, told: [more.length ? `"${selector}" finds ${few([at, ...more])}, and this is the first` : `"${selector}" is ${at}`] }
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
        ? { ...wanted, stacks: wanted.stacks.map(stack => besides(stack, customNames)).filter(stack => stack.length) }
        : wanted
      return { missing: await fetcher.bring(filtered) }
    },
    draw: ({ draft, frames, brief }) => inTurn(async hand => {
      const job = await jobOf(draft, frames.map(frameOf), bytes, brief), made = await hand.make(job), values = job.foundation?.values ?? new Map()
      const keep = async (shown: (typeof made.shown)[number]): Promise<Shown> => {
        const { seen, picture, glance, built, parts } = shown
        const kept: Remembered = { ...remember(shown, values, built, made.specimen && !parts), borrowed: made.borrowed }
        const [a, b, c, d] = await Promise.all([picture, glance, outline({ ...seen, carried: made.carried }, values), JSON.stringify(kept)].map(bytes.put))
        return { frame: nameOf(seen.frame), width: seen.whole.width, height: seen.whole.height, picture: a!, glance: b!, outline: c!, facts: d! }
      }
      return { page: await bytes.put(made.page), frames: await Promise.all(made.shown.map(keep)), bounds: made.bounds, lacking: lackingIn(made), notes: [...pageless(made), ...notesOn(made)], whole: !made.unfetched.length }
    }),
    differ: async ({ before, after, marks }) => differ(await Promise.all(before.map(facts)), await Promise.all(after.map(facts)), marks),
    place: async question => placeAt(await facts(question.facts), question.x, question.y),
    inspect: async question => inspectAt(await facts(question.facts), question.x, question.y),
    look: ({ draft, frame, at: place, scale, state, stress, moments, cases }) => inTurn(async hand => {
      const ways = [state, stress, moments, cases].filter(Boolean).length, { parts: isOfParts } = frameOf(frame)
      if (ways > 1) return refuse('bad_question', 'look at a state, at other content, at moments or at cases, one at a time')
      if (isOfParts && ways) return refuse('no_place', `at ${frame} each part stands in every state that it has; name one in at, such as act-button:hover, or look at a page`)
      const odd = (cases ?? []).flatMap(one => one.at ?? []).find(text => !isMark(text, frame))
      const why = odd === undefined ? place && elsewhere(place, frame) : elsewhere(odd, frame) ?? `"${odd}" is not the mark of an element; write one such as e12`
      if (why) return refuse('no_place', why)
      const job = await jobOf(draft, [], bytes), { at, told } = place === undefined || isMark(place, frame) ? { at: place, told: [] } : await firstOf(hand, job, frame, place)
      if (state) {
        const came = await hand.during(job, frameOf(frame), { state, at, scale })
        if (!('tried' in came)) return refuse('no_place', ...told, tellNothing(state, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellStates(state, frame, came)] }
      }
      if (stress) {
        const came = await hand.under(job, frameOf(frame), { stress, at, scale })
        if (!('done' in came)) return refuse('no_place', ...told, tellUnchanged(stress, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellStress(frame, at, came)] }
      }
      if (moments) {
        const came = await hand.after(job, frameOf(frame), { moments, at, scale })
        if (!('moves' in came)) return refuse('no_place', ...told, tellStill(frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellMoments(frame, at, came)] }
      }
      if (cases) {
        const came = await hand.cases(job, frameOf(frame), { cases, at, scale })
        if (!came) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
        const say = [...told, ...tellCases(frame, at, came)]
        if (!came.picture) return refuse('no_place', ...say)
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say }
      }
      const seen = await hand.look(job, frameOf(frame), at === undefined ? undefined : `[${MARK}="${at}"]`, scale)
      if (!seen) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
      const { picture, width, height, columns, scale: shrunk } = await fold(eyes, seen), shown = shrunk * seen.scale
      const size = `${Math.round(seen.region.width)}x${Math.round(seen.region.height)}px`, cut = columns > 1 ? `, cut into ${columns} columns` : ''
      // Nearer to its own size than to twice that, it shows hardly more than the picture that came with the drawing.
      const HALFWAY = 1.5, instead = scale === 2 && shown < HALFWAY ? [`a picture has no room for all of it at twice its size; name ${isOfParts ? 'a part' : 'an element'} of up to ${AT_TWICE} with at, and that one is shown so`] : []
      return { picture: await bytes.put(picture), width, height, say: [...told, `${at ?? (isOfParts ? 'the whole sheet' : 'the whole page')} at ${frame}, ${size}${cut}, shown at ${Math.round(shown * 100)}% of its size`, ...instead] }
    }),
    beside: ({ cells }) => inTurn(async () => {
      const pictures = await Promise.all(cells.map(async c => ({ ...c, picture: await bytes.find(c.picture, `the picture "${c.label}"`) })))
      const { picture, width, height } = await side(eyes, pictures)
      return { picture: await bytes.put(picture), width, height }
    }),
    async carry({ draft, page, pictures, name, version, story }) {
      const { html, specimen, lang, foundation, parts, assets, fonts: customFonts = [] } = await jobOf(draft, [], bytes), drawn = (await bytes.find(page, 'the page')).toString('utf8')
      const drawings = await Promise.all(pictures.map(async p => ({ frame: nameOf(frameOf(p.frame)), picture: await bytes.find(p.picture, `the picture at ${p.frame}`) })))
      // Every drawing knows what the parts borrow, and that of the parts alone how they stand beside each other.
      const one = pictures.find(p => frameOf(p.frame).parts) ?? pictures[0], known = one && await facts(one.facts)
      const release = { name, version, story, lang, foundation, sheet: specimen ? undefined : html, parts, assets, page: drawn, drawings, borrowed: known?.borrowed ?? {}, spots: known?.spots }
      const { files, lost } = await carry(release, withCustomWhole(fonts, customFonts)).catch(heavy), packed = tar(files)
      return { tar: await bytes.put(packed), bytes: packed.length, files: files.map(f => ({ name: f.name, bytes: f.data.length })), lost }
    },
    lift: ({ from, bytes: name, name: called, lang }) => inTurn(async () => lift(from, await bytes.find(name, 'what is to be read'), called, lang, eyes).catch(unread)),
  }
}
