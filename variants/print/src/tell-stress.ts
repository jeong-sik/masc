// Tells what becomes of a page with other content: what was changed, where a
// list says nothing when nothing is in it, and what goes wrong only then.
import { CHECKS } from './eyes/checks.ts'
import { TALLEST } from './eyes/look.ts'
import { quoted } from './difference/say.ts'
import { fitting } from './fitting.ts'
import { sayBroken } from './fresh.ts'
import type { Stress } from './protocol.ts'
import type { Done, Stressed, Unchanged } from './stress.ts'
import { MEASURED_TO } from './tell.ts'

const WITH: Readonly<Record<Stress, string>> = {
  long: 'with longer texts', short: 'with short texts', empty: 'with them gone', many: 'with more in the lists', large: 'with letters twice as large',
}
const FEW_WORDS = 48, FEW_OF_A_KIND = 4, FEW_PLACES = 12
const kinds = new Map(CHECKS.map(c => [c.check, c.kind]))

const several = (n: number, one: string): string => `${n} ${one}${n === 1 ? '' : 's'}`
/** A list with what is left out told, so that a short one is not read as all. */
const some = (all: readonly string[]): string => [...all.slice(0, FEW_PLACES), ...(all.length > FEW_PLACES ? [`${all.length - FEW_PLACES} more`] : [])].join(', ')

export function changed(done: Done): string {
  switch (done.stress) {
    case 'long': {
      const { words, names, amounts, such } = done.now
      return [
        ...(words ? [`${several(words, 'text')} longer, as in a translation, such as ${quoted(such ?? '', FEW_WORDS)}`] : []),
        ...(names ? [`${several(names, 'name')} in lists with 39 letters or more${names > 1 ? ', one in three without a space' : ''}`] : []), ...(amounts ? [`${several(amounts, 'amount')} with 3 more digits`] : []),
      ].join('; ')
    }
    case 'short': {
      const { words, amounts, such } = done.now
      return [...(words ? [`${several(words, 'text')} with two letters, such as ${quoted(such ?? '', FEW_WORDS)}`] : []), ...(amounts ? [`${several(amounts, 'amount')} of 0`] : [])].join('; ')
    }
    case 'many': return some(done.lists.map(({ at, what, was, is }) => `${at} with ${is} ${what} for ${was}`))
    case 'empty': return `without ${some([...done.lists.map(({ at, what, was }) => `the ${was} ${what} of ${at}`), ...(done.pictures ? [several(done.pictures, 'photograph')] : [])])}`
    case 'large': return 'all letters twice as large (WCAG 1.4.4), but for those in drawings'
  }
}

/** Where somebody who finds nothing does not hear that nothing is there. */
export function tellMute(done: Done): string[] {
  const mute = done.stress === 'empty' ? done.lists.filter(l => !l.says) : []
  return mute.length ? [`no words say so when nothing is in ${some(mute.map(l => l.at))}, where that can happen; a rule with :empty or :has() can bring some`] : []
}
/** And where they do, in which words. */
const tellSaid = (done: Done): string[] =>
  done.stress === 'empty' ? done.lists.flatMap(({ at, says }) => (says ? [`with nothing in ${at}, ${says.at} says ${quoted(says.words, FEW_WORDS)}`] : [])).slice(0, FEW_PLACES) : []

export function tellStress(frame: string, at: string | undefined, { done, flaws, broken, long, shown, picture: { columns, scale } }: Stressed): string[] {
  const { stress } = done, whose = shown === undefined ? 'the whole page' : shown === at ? shown : `${shown}, which holds ${at}`
  const first = [
    `${stress} at ${frame}${at === undefined ? '' : `, only in ${at}`}: ${changed(done)}`, ...tellMute(done), ...tellSaid(done),
    ...sayBroken(broken).map(say => `${WITH[stress]}: ${say}`),
    ...(flaws.length || broken.size ? [] : [`nothing goes wrong ${WITH[stress]} that was well before`]),
    ...(long > TALLEST ? [`the page is ${long}px long then; ${MEASURED_TO}`] : []),
  ]
  const last = `the picture: ${whose}${columns > 1 ? `, cut into ${columns} columns` : ''}, at ${Math.round(scale * 100)}% of its size`
  const told = [...Map.groupBy(flaws, f => kinds.get(f.check)).values()].flatMap(all => {
    const more = all.slice(FEW_OF_A_KIND), places = [...new Set(more.flatMap(f => f.at ?? []))]
    return [...all.slice(0, FEW_OF_A_KIND).map(f => `${WITH[stress]}: ${f.say}`), ...(more.length ? [`and ${more.length} more of the kind${places.length ? `, at ${some(places)}` : ''}`] : [])]
  })
  const fit = fitting(told, [...first, last]), left = told.length - fit.length
  return [...first, ...fit, ...(left ? [`there is no room here for ${several(left, 'more line')}; look at one element alone`] : []), last]
}

/** Why there is nothing to show. */
export function tellUnchanged(stress: Stress, frame: string, at: string | undefined, { missing }: Unchanged): string {
  if (missing) return `there is no ${at} in the drawing at ${frame}`
  const where = at === undefined ? 'on the page' : `in ${at}`
  return stress === 'many' || stress === 'empty' ? `there is no list ${where}, other than of a menu, a form or a calendar: no li, no row, and no boxes of one class beside each other that hold the same` : `there are no words ${where} that could be ${stress === 'long' ? 'longer' : 'shorter'}`
}
