// Classes that an element was given or lost, and what they do to it.
import { applied, type Such, whole } from './causes.ts'
import type { Laid, One, Thing } from './laid.ts'

const classesOf = ({ look }: One) => (look.attributes['class'] ?? '').split(/\s+/)
/** The classes that a selector names, as the markup has them. */
const classesIn = (selector: string) => [...selector.matchAll(/\.((?:\\.|[\w\u0080-\uffff-])+)/g)].map(([, name = '']) => name.replace(/\\(.)/g, '$1'))

/**
 * Whether such a declaration reaches an element by a class that it has in one
 * of the texts only. However many elements the rule can reach, whoever gave this
 * one the class meant this one.
 */
export function dubbed({ before, after }: Laid, { was, is }: Thing, such: Such): boolean {
  if (!was || !is) return false
  const [had, has] = [classesOf(was), classesOf(is)], other = new Set([...had.filter(c => !has.includes(c)), ...has.filter(c => !had.includes(c))])
  return other.size > 0 && [...applied(was, before.worn.rules), ...applied(is, after.worn.rules)]
    .some(r => classesIn(r.selector).some(c => other.has(c)) && Object.keys(whole(r.sets)).some(such))
}
