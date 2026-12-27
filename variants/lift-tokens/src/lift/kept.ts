// What a value is for by its name, where nothing else tells it.
import type { Sort } from './decides.ts'
import { sharedAs } from './shared.ts'

/** A custom property in small letters, with a dash between its words. */
export const spaced = (property: string): string => property.replace(/^--/, '').replace(/([a-z\d])([A-Z])/g, '$1-$2').toLowerCase()
const AFTER: readonly (readonly [RegExp, Sort])[] = [
  [/line-?height|leading/, 'lead'], [/letter-?spacing|tracking/, 'track'], [/(?:^|-)(?:font|text)-(?:.*-)?size|^(?:text|title|heading|h[1-6]|fs|step)(?:-|$)/, 'size'], [/weight/, 'weight'], [/font-family/, 'face'],
  [/radius|(?:^|-)rounded(?:-|$)/, 'radius'], [/(?:border|outline|stroke)-width/, 'line'], [/(?:^|-)(?:max-)?width/, 'measure'],
]
/** What a value is for by its name, where nothing uses it. */
export function namedAfter(name: string): Sort[] {
  const called = spaced(name)
  return [sharedAs(called)?.sort ?? [], AFTER.flatMap(([word, sort]) => (word.test(called) ? [sort] : []))].flat()
}
