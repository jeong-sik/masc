// A foundation read off a file of design tokens.
import { OURS } from '../carry/tokens.ts'
import { cssName } from '../css.ts'
import type { Browser } from '../eyes/browser.ts'
import { refuse } from '../expression.ts'
import { isFacet } from '../foundation.ts'
import type { Lifted } from './account.ts'
import { promising } from './draft.ts'
import { documentOf, tokensOf, wordsUnder } from './dtcg.ts'
import { nameFrom, type Naming } from './lines-of-tokens.ts'
import { byNight, type Ours, oursOf, UNKEPT } from './ours.ts'
import type { Part } from './parts.ts'
import { isResolver, resolvedIn } from './resolver.ts'
import { listed, tell, tellAll } from './told.ts'
import { fromTree } from './tree.ts'

const NOTHING = 'this file holds no token: no object in it has a $value. The Design Tokens Format writes { "ink": { "$type": "color", "$value": "#222222" } }; where a file says type and value instead, put a $ before both'
const TOGETHER = 'Put what stands in them into this file, each under a name in "$defs", and let its "$ref" say "#/$defs/name"'
const RENAMED = 'They have other names here: a name of a foundation has small letters, digits, hyphens and full stops, and begins with a letter.'

/** Our own files put each name under its facet. */
const wordsOf = ({ token: { path }, end }: Part, ours: Ours | undefined): string[] => {
  const [facet = '', ...rest] = path
  return [...(ours && isFacet(facet) && rest.length ? rest : path.filter(name => name !== '$root')), ...(end === undefined ? [] : [end])]
}
/** Their heads say which names have full stops. */
const naming = (ours: Ours | undefined): Naming => (part, come) => { const own = nameFrom(wordsOf(part, ours), come); return ours?.names.get(cssName(own)) ?? own }

export async function fromTokens(source: string, name: string, browser: Browser): Promise<Lifted> {
  const document = documentOf(source), { light, dark, left, files } = isResolver(document) ? resolvedIn(document) : { light: document, dark: undefined, left: [], files: [] }
  const day = tokensOf(light), night = dark ? tokensOf(dark) : byNight(day), ours = oursOf(light)
  if (!day.all.size) return refuse(files.length ? `this file only says in which order others are read: ${listed(files)}. ${TOGETHER}` : NOTHING)
  const about = ours ? ours.about : wordsUnder(light, '$description') ?? wordsUnder(document, 'description'), { read, told } = await fromTree({ day, night, ours, nameOf: naming(ours), ruled: part => wordsOf(part, ours).join('.'), renamed: RENAMED, about }, name, browser), kept = promising(read, ours?.promises ?? [])
  return {
    from: 'tokens', read: kept.read, sheet: undefined,
    told: [
      ...told, ...kept.told, ...(ours && !ours.promises ? [tell('promises', 'dropped', UNKEPT)] : []),
      ...tellAll(files, 'dropped', `Tokens stand in them, and only what is in this file was read. ${TOGETHER}.`),
      ...tellAll(left, 'dropped', 'These contexts were not read. A foundation has one value for the light and one for the dark.'),
      ...tellAll(day.strays, 'dropped', 'They are neither groups nor tokens, or stand inside of a token, and the format has no place for them.'),
      ...tellAll(day.described.map(group => `$description of ${group}`), 'dropped', 'A foundation has words for its lines, and none for a group of them.'),
      ...tellAll([...day.all.values()].flatMap(({ beside }) => Object.keys(beside).filter(key => key !== OURS)), 'dropped', 'What tools have written beside tokens under these names was not read.'),
    ],
  }
}
