// Which of several names with one value the styles of an element use. A picture
// shows the value alone, but another foundation can give each of them its own.
import { cssName } from './css.ts'
import type { Worn } from './eyes/worn.ts'
import { usedIn } from './names.ts'

/** What of an element a name can stand for, with the properties that say it. All but its ground is handed down to what is inside it. */
const SAID_BY = {
  ground: /^background(-color)?$/, letters: /^(color|-webkit-text-fill-color)$/, edge: /^-webkit-text-stroke(-color)?$/,
  face: /^font(-family)?$/, size: /^font(-size)?$/,
} as const
export type Place = keyof typeof SAID_BY

/** A value that is what it is around the element, too. */
const AS_AROUND = /^(inherit|unset|revert|revert-layer|currentcolor)$/i
/** One declaration of a style attribute, whose property is read from its beginning alone, as in `names.ts`. */
const DECLARED = /(?<![\w\u0080-\uffff-])([\w\u0080-\uffff-]+)\s*:\s*([^;]*)/g

/** Asks elements one after the other, by their marks, until the styles of one say something of the place. All names are left where they use none of them. */
export type Uses = (names: readonly string[], place: Place, marks: Iterable<string>) => readonly string[]

export function usesIn({ rules, dresses, looks }: Worn): Uses {
  const styled = (style = '') => [...style.matchAll(DECLARED)].map(([, property, value]) => [property!, value!.trim()] as const)
  const ruled = (places: readonly number[]) => places.flatMap(i => (rules[i]!.on ? Object.entries(rules[i]!.sets) : []))
  // A page can set a property of its own to one of the names, and use that.
  const own = Map.groupBy([...ruled([...rules.keys()]), ...Object.values(looks).flatMap(l => styled(l.attributes['style']))].filter(([property]) => property.startsWith('--')), ([property]) => property)
  const reach = (value: string, found: Set<string>) => {
    for (const name of usedIn(value)) if (!found.has(name)) { found.add(name); for (const [, stands] of own.get(name) ?? []) reach(stands, found) }
  }
  return (names, place, marks) => {
    if (names.length > 1) for (const mark of marks) {
      const look = looks[mark], all = look ? [...ruled(dresses[look.dress]!.rules), ...styled(look.attributes['style'])] : []
      const said = all.filter(([property, value]) => SAID_BY[place].test(property) && !AS_AROUND.test(value)), used = new Set<string>()
      if (!said.length) continue
      for (const [, value] of said) reach(value, used)
      const some = names.filter(name => used.has(cssName(name)))
      return some.length ? some : names
    }
    return names
  }
}
