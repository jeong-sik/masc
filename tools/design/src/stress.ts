// What becomes of a page with content that its author did not think of. What it
// holds is changed by rule, without a model, and told is what goes wrong only
// then. The draft stays as it is.
import { fold, type Sized } from './board.ts'
import type { Check, Measured } from './eyes/checks.ts'
import { type Emptied, empty, enlarge, type Grown, grow, placeAround, texts } from './eyes/content.ts'
import { allOf, type Drawing, type Seen, TALLEST } from './eyes/look.ts'
import { PHOTOGRAPH } from './eyes/photographs.ts'
import { KEPT_WHOLE } from './eyes/reading.ts'
import { MARK, OF } from './expand.ts'
import { anywhere, type Broken, brokenNow, fresh } from './fresh.ts'
import type { Stress } from './protocol.ts'
import { calendar, longer, type Rewritten, shorter } from './rewrite.ts'
import { clipped, type Stage } from './states.ts'

export interface Other {
  readonly stress: Stress
  /** The mark of the only element whose content changes, or all of the page. */
  readonly at: string | undefined
  readonly scale: number
}

/** A list with nothing in it, and the words that stand there only then. */
export interface Bare extends Emptied { readonly says: { readonly at: string; readonly words: string } | undefined }

/** What was done to the page. */
export type Done =
  | { readonly stress: 'long' | 'short'; readonly now: Rewritten }
  | { readonly stress: 'many'; readonly lists: readonly Grown[] }
  | { readonly stress: 'empty'; readonly lists: readonly Bare[]; readonly pictures: number }
  | { readonly stress: 'large' }

export interface Stressed {
  readonly done: Done
  /** What goes wrong only with it. */
  readonly flaws: readonly Measured[]
  readonly broken: Broken
  /** Whose picture it is: the mark of the element, or of what holds it where hardly anything is left of that. */
  readonly shown: string | undefined
  /** At so much of its size on the page, cut into columns where it is long. */
  readonly picture: Sized & { readonly columns: number; readonly scale: number }
}
/** There is no such element, or nothing there can be changed so. */
export interface Unchanged { readonly missing: boolean }

type Changed = Exclude<Done, { readonly stress: 'empty' }> | { readonly stress: 'empty'; readonly lists: readonly Emptied[]; readonly pictures: number }

async function change(run: Drawing['run'], stress: Stress, at: string | null, lang: string): Promise<Changed | undefined> {
  switch (stress) {
    case 'long': case 'short': {
      const now = (stress === 'long' ? longer : shorter)(await run(texts, MARK, OF, at, null), lang)
      if (!now.words && !now.amounts) return undefined
      await run(texts, MARK, OF, at, now.texts)
      return { stress, now }
    }
    case 'many': {
      const lists = await run(grow, MARK, OF, at, calendar(lang))
      return lists.length ? { stress, lists } : undefined
    }
    case 'empty': {
      const { lists, pictures } = await run(empty, MARK, OF, at, calendar(lang), PHOTOGRAPH.source)
      return lists.length || pictures ? { stress, lists, pictures } : undefined
    }
    case 'large': await run(enlarge, MARK, at); return { stress }
  }
}

/** By the marks of their places, the words that stand on the page only now, whether they are written in it or in its styles. */
function came(before: Seen, after: Seen): Map<string, string> {
  const wordsIn = ({ nodes, worn: { looks, dresses } }: Seen) => new Map(nodes.map(({ mark, words }): [string, string] => {
    const look = looks[mark], worn = look && dresses[look.dress], styled = [worn?.before, worn?.after].flatMap(part => /"([^"]*)"/.exec(part?.['content'] ?? '')?.[1] ?? [])
    return [mark, [words, ...styled].filter(text => /[\p{L}\p{N}]/u.test(text)).join(' ')]
  }))
  const was = wordsIn(before)
  return new Map([...wordsIn(after)].filter(([mark, words]) => words && words !== was.get(mark)))
}

/** Words that came in the neighbourhood of a list are its own. Others are said of all lists. */
function answered(lists: readonly Emptied[], words: ReadonlyMap<string, string>): Bare[] {
  const near = new Set(lists.flatMap(l => l.near)), shared = words.keys().find(mark => !near.has(mark))
  return lists.map(list => { const at = list.near.find(mark => words.has(mark)) ?? shared; return { ...list, says: at === undefined ? undefined : { at, words: words.get(at)! } } })
}

/** It depends on the words, and those were made by rule. */
const CHANCE: ReadonlySet<Check> = new Set(['lone', 'loose', 'uneven'])
const TAKEN: ReadonlySet<Check> = new Set(['picture', 'picture.named'])
/** A flaw that this program brought about, and not the page. */
const ours = (stress: Stress, { check, like }: Measured): boolean => CHANCE.has(check) || (stress === 'empty' && TAKEN.has(check)) ||
  // A name that is wider than its line can only be broken where it has no space.
  (stress === 'long' && check === 'cut' && like !== KEPT_WHOLE)

export async function under({ browser, drawing, seen, dress, values, promises, lang }: Stage, { stress, at, scale: wanted }: Other): Promise<Stressed | Unchanged> {
  if (at !== undefined && !await drawing.run((selector: string) => !!document.querySelector(selector), `[${MARK}="${at}"]`)) return { missing: true }
  const changed = await change(drawing.run, stress, at ?? null, lang)
  if (!changed) return { missing: false }
  await dress(seen.frame)
  await drawing.settle()
  const then = await drawing.see(seen.frame), done: Done = changed.stress === 'empty' ? { ...changed, lists: answered(changed.lists, came(seen, then)) } : changed
  const place = at === undefined ? undefined : await drawing.run(placeAround, MARK, at), all = allOf(then), region = place ? clipped(place, all) : all
  const scale = Math.min(wanted, TALLEST / Math.max(region.width, region.height)), size = { width: Math.round(region.width * scale), height: Math.round(region.height * scale) }
  const picture = await fold(browser, { ...size, picture: await drawing.picture(region, scale) })
  return { done, flaws: fresh(seen.measured, then.measured, anywhere).filter(m => !ours(stress, m)), broken: brokenNow(promises, values, seen, then, false), shown: place?.at, picture: { ...picture, scale: picture.scale * scale } }
}
