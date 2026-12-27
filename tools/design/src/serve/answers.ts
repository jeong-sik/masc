// What this program answers, a function for each question.
import { AT_TWICE, fold, side } from '../board.ts'
import { carry } from '../carry/carry.ts'
import { tar } from '../carry/tar.ts'
import { differ } from '../difference/differ.ts'
import { MARK, TooMuch } from '../expand.ts'
import type { Eyes } from './browser.ts'
import type { Bytes } from './bytes.ts'
import { Refusal } from '../expression.ts'
import type { Frame } from '../eyes/look.ts'
import { few } from '../few.ts'
import type { Fetcher } from '../fetch.ts'
import { besides, type FontFolder, withCustomWhole } from '../fonts.ts'
import { nameOf, sizeOf } from '../frames.ts'
import { lift } from '../lift/lift.ts'
import { outline } from '../outline.ts'
import { fileOf } from '../page-name.ts'
import { pagesIn, Unclear } from '../pages.ts'
import { onePage } from '../plan.ts'
import type { Answers, Ask, DrawnPage, Piece, Question, Shown } from '../protocol.ts'
import { type Gathered, remember, type Remembered } from '../remember.ts'
import { type Hand, type Job, openHand, pagesOf } from '../studio.ts'
import { lackingIn, notesOn, pageless, tellTogether } from '../tell.ts'
import { tellCases } from '../tell-cases.ts'
import { tellMoments, tellStill } from '../tell-moments.ts'
import { tellNothing, tellStates } from '../tell-states.ts'
import { tellStress, tellUnchanged } from '../tell-stress.ts'
import { isBlank } from '../tree.ts'
import { wantedBy } from '../wanted.ts'
import { frameOf, jobOf } from './draft.ts'
import { edited } from './edits.ts'
import { elementAt } from './element.ts'
import { within } from './limits.ts'
import { readChanges, readLines } from './lines.ts'
import { GROUND, inspectAt, placeAt } from './place.ts'
import { refuse, Refused } from './refused.ts'

export interface Kit { readonly bytes: Bytes; readonly eyes: Eyes; readonly fonts: FontFolder; readonly fetcher: Fetcher; readonly ending: AbortSignal }

type Asked = Exclude<Ask, 'hello'>
export type Answerer = { readonly [A in Asked]: (question: Extract<Question, { readonly ask: A }>) => Promise<Answers[A]> }

const MARKED = /^(?:[a-z][a-z\d-]*:)?e\d+(\/e\d+)*$/
/** What whoever wrote the text can mend is told to them. */
const mendable = (problem: unknown): never => {
  throw problem instanceof TooMuch ? new Refused('too_heavy', [problem.message]) : problem instanceof Unclear ? new Refused('unreadable', problem.message.split('\n')) : problem
}
const unread = (problem: unknown): never => { throw problem instanceof Refusal ? new Refused('unreadable', [problem.message]) : problem }

export function openAnswers({ bytes, eyes, fonts, fetcher, ending }: Kit): Answerer {
  const remembered = async (name: string): Promise<unknown> => JSON.parse((await bytes.find(name, 'the facts of a drawing')).toString('utf8'))
  const ofOne = async (name: string) => await remembered(name) as Remembered
  const facts = async (name: string) => await remembered(name) as Remembered | Gathered
  /** Those of every page on a picture. */
  const ofAll = async (name: string): Promise<readonly Remembered[]> => { const one = await facts(name); return 'lying' in one ? Promise.all(one.lying.map(on => ofOne(on.facts))) : [one] }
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
    })).catch(mendable)
    before = done.catch(() => undefined)
    return done
  }
  /** The first element that a selector finds stands for it, and has a mark to call it by from then on. */
  const firstOf = async (hand: Hand, job: Job, frame: Frame, selector: string): Promise<{ readonly at: string; readonly told: readonly string[] }> => {
    const found = await hand.find(job, frame, selector)
    if (!found) return refuse('no_place', `"${selector}" is neither the mark of an element, such as e12, nor a selector, such as .price`)
    const { marks: [at, ...more], all } = found
    if (at === undefined) return refuse('no_place', all ? `what "${selector}" finds is not drawn at ${nameOf(frame)}` : `"${selector}" finds nothing on the page${frame.page === undefined ? '' : ` ${frame.page}`}`)
    return { at, told: [more.length ? `"${selector}" finds ${few([at, ...more])}, and this is the first` : `"${selector}" is ${at}`] }
  }

  return {
    read: async ({ text }) => readLines(text),
    changes: async ({ text, known }) => ({ changes: readChanges(text, known) }),
    frames: async ({ frames }) => ({ frames: frames.map(frameOf).map(frame => ({ name: nameOf(frame), size: sizeOf(frame) })) }),
    pages: ({ sheet, parts }) => bytes.find(sheet, 'the page').then(found => {
      const text = found.toString('utf8'), { names } = pagesIn(text, parts.map(({ name }) => name))
      return { files: isBlank(text) ? [] : names.length ? names.map(name => fileOf(name)) : [fileOf()] }
    }).catch(mendable),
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
      const job = await jobOf(draft, frames.map(frameOf), bytes, brief), made = await hand.make(job), values = job.foundation?.values ?? new Map(), names = made.pages.flatMap(({ name }) => name ?? [])
      const kept = new Map(await Promise.all(made.shown.map(async (shown): Promise<readonly [typeof shown, Shown]> => {
        const { seen, picture, glance } = shown
        const [a, b, c, d] = await Promise.all([picture, glance, outline({ ...seen, carried: made.carried }, values), JSON.stringify(remember(shown, values, names, made.specimen))].map(bytes.put))
        return [shown, { frame: nameOf(seen.frame), ...(seen.frame.page === undefined ? {} : { page: seen.frame.page }), width: seen.whole.width, height: seen.whole.height, picture: a!, glance: b!, outline: c!, facts: d! }]
      })))
      const together = await Promise.all(made.together.map(async (one): Promise<Shown> => {
        const frame = nameOf(one.frame)
        if ('only' in one) { const { page: _, ...same } = kept.get(one.only)!; return { ...same, frame } }
        const { scale, width, height } = one, gathered: Gathered = { frame: one.frame, scale, lying: one.pages.map(({ page, at }) => ({ ...at, facts: kept.get(page)!.facts })) }
        const [picture, outline, facts] = await Promise.all([one.picture, tellTogether(one, made), JSON.stringify(gathered)].map(bytes.put))
        return { frame, width, height, picture: picture!, glance: picture!, outline: outline!, facts: facts! }
      }))
      const pages = await Promise.all(made.pages.map(async ({ name, html }): Promise<DrawnPage> => ({ ...(name === undefined ? {} : { name }), page: await bytes.put(html) })))
      return { pages, frames: [...together, ...kept.values()], bounds: made.bounds, lacking: lackingIn(made), notes: [...pageless(made), ...notesOn(made)], whole: !made.unfetched.length }
    }),
    differ: async ({ before, after, marks }) => { const [was, is] = await Promise.all([before, after].map(async all => (await Promise.all(all.map(ofAll))).flat())); return differ(was!, is!, marks) },
    async place({ facts: name, x, y }) {
      const one = await facts(name)
      if (!('lying' in one)) return placeAt(one, x, y)
      const on = one.lying.find(at => x >= at.x && x <= at.x + at.width && y >= at.y && y <= at.y + at.height)
      return on ? placeAt(await ofOne(on.facts), (x - on.x) / one.scale, (y - on.y) / one.scale) : GROUND
    },
    async inspect({ facts: name, x, y }) { const one = await facts(name); return 'lying' in one ? { path: [] } : inspectAt(one, x, y) },
    look: ({ draft, frame: asked, at: place, scale, state, stress, moments, cases }) => inTurn(async hand => {
      if ([state, stress, moments, cases].filter(Boolean).length > 1) return refuse('bad_question', 'look at a state, at other content, at moments or at cases, one at a time')
      const odd = (cases ?? []).find(one => one.at !== undefined && !MARKED.test(one.at))?.at
      if (odd !== undefined) return refuse('no_place', `"${odd}" is not the mark of an element; write one such as e12, or menu:e12 on the page menu`)
      const job = await jobOf(draft, [], bytes), marks = [place, ...(cases ?? []).map(one => one.at)].flatMap(one => (one !== undefined && MARKED.test(one) ? [one] : [])), on = onePage(pagesOf(job).names, frameOf(asked), marks)
      if (typeof on === 'string') return refuse('no_place', on)
      const frame = nameOf(on), { at, told } = place === undefined || MARKED.test(place) ? { at: place, told: [] } : await firstOf(hand, job, on, place)
      if (state) {
        const came = await hand.during(job, on, { state, at, scale })
        if (!('tried' in came)) return refuse('no_place', ...told, tellNothing(state, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellStates(state, frame, came)] }
      }
      if (stress) {
        const came = await hand.under(job, on, { stress, at, scale })
        if (!('done' in came)) return refuse('no_place', ...told, tellUnchanged(stress, frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellStress(frame, at, came)] }
      }
      if (moments) {
        const came = await hand.after(job, on, { moments, at, scale })
        if (!('moves' in came)) return refuse('no_place', ...told, tellStill(frame, at, came))
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say: [...told, ...tellMoments(frame, at, came)] }
      }
      if (cases) {
        const came = await hand.cases(job, on, { cases, at, scale })
        if (!came) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
        const say = [...told, ...tellCases(frame, at, came)]
        if (!came.picture) return refuse('no_place', ...say)
        const { picture, width, height } = came.picture
        return { picture: await bytes.put(picture), width, height, say }
      }
      const seen = await hand.look(job, on, at === undefined ? undefined : `[${MARK}="${at}"]`, scale)
      if (!seen) return refuse('no_place', `there is no ${at} in the drawing at ${frame}`)
      const { picture, width, height, columns, scale: shrunk } = await fold(eyes, seen), shown = shrunk * seen.scale
      const size = `${Math.round(seen.region.width)}x${Math.round(seen.region.height)}px`, cut = columns > 1 ? `, cut into ${columns} columns` : ''
      // Nearer to its own size than to twice that, it shows hardly more than the picture that came with the drawing.
      const HALFWAY = 1.5, instead = scale === 2 && shown < HALFWAY ? [`a picture has no room for all of it at twice its size; name an element of up to ${AT_TWICE} with at, and that one is shown so`] : []
      return { picture: await bytes.put(picture), width, height, say: [...told, `${at ?? 'the whole page'} at ${frame}, ${size}${cut}, shown at ${Math.round(shown * 100)}% of its size`, ...instead] }
    }),
    beside: ({ cells }) => inTurn(async () => {
      const pictures = await Promise.all(cells.map(async c => ({ ...c, picture: await bytes.find(c.picture, `the picture "${c.label}"`) })))
      const { picture, width, height } = await side(eyes, pictures)
      return { picture: await bytes.put(picture), width, height }
    }),
    async carry({ draft, pages, pictures, name, version, story }) {
      const { html, specimen, lang, foundation, parts, assets, fonts: customFonts = [] } = await jobOf(draft, [], bytes)
      const drawn = await Promise.all(pages.map(async ({ name: of, page }) => ({ name: of, html: (await bytes.find(page, 'the page')).toString('utf8') })))
      const drawings = await Promise.all(pictures.map(async p => ({ frame: nameOf(frameOf(p.frame)), picture: await bytes.find(p.picture, `the picture at ${p.frame}`) })))
      const { files, lost } = await carry({ name, version, story, lang, foundation, sheet: specimen ? undefined : html, parts, assets, pages: drawn, drawings }, withCustomWhole(fonts, customFonts)).catch(mendable), packed = tar(files)
      return { tar: await bytes.put(packed), bytes: packed.length, files: files.map(f => ({ name: f.name, bytes: f.data.length })), lost }
    },
    lift: ({ from, bytes: name, name: called, lang }) => inTurn(async () => lift(from, await bytes.find(name, 'what is to be read'), called, lang, eyes).catch(unread)),
  }
}
