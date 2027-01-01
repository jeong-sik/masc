// The whole fonts of a release. A drawn page carries only the letters that it
// shows, and words change in the place that a design goes to.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { families } from '../faces.ts'
import type { WholeFonts } from '../fonts.ts'
import type { Loss } from '../loss.ts'
import { attributeOf, isElement, nodesOf, pageOf } from '../tree.ts'
import type { Values } from '../values.ts'
import { textIn } from './components/part.ts'
import { inPath } from './tar.ts'

const CARRIED = /^(@font-face \{ font-family: "([^"]+)"; font-weight: ([\d ]+); font-style: (normal|italic);.* src: )url\([^)]*\)( format\("woff2"\); \})$/gm
/** A font that a drawn page carries, and its rule for a file that lies elsewhere. One that is levelled is not drawn by its own measures. */
export interface Face { readonly family: string; readonly weight: string; readonly italic: boolean; readonly isLevelled: boolean; rule(address: string): string }
export interface Fonts {
  readonly files: readonly (readonly [string, Buffer])[]
  /** The rules that find these files, for a style sheet from where a file of the release is `${way}${file}`. */
  readonly rules: (way: string) => readonly string[]
  /** The families that have a rule, each with whether that levels it. */
  readonly levelled: ReadonlyMap<string, boolean>
  readonly lost: readonly Loss[]
}

export function facesIn(page: string): readonly Face[] {
  // What the engine wrote comes before anything that the author could have written like it.
  const styles = nodesOf(pageOf(page)).find((n): n is Tree.Element => isElement(n) && n.tagName === 'style' && attributeOf(n, 'data-from') === 'fonts')
  return [...(styles ? textIn(styles) : '').matchAll(CARRIED)].map(([, before = '', family = '', weight = '', style, after]) => ({ family, weight, italic: style === 'italic', isLevelled: before.includes(' size-adjust: '), rule: address => `${before}url("${address}")${after}` }))
}

const NOTE = '/* These fonts have only the letters of this page and are not for use outside of it: do not take them out. The whole ones that come along are in fonts/, each with its licence. */\n'
/** The page as it is handed on. SIL counts a font as embedded in a document where taking it out is difficult or clearly discouraged: openfontlicense.org/ofl-faq, 1.11. */
export const handedOn = (page: string): string => page.replace(/<style data-from="fonts">(?=@font-face )/, style => style + NOTE)

/** One text for all files of a family, whatever a page calls it. */
export const licenceFile = (family: string): string => `fonts/${inPath(family)}.licence.txt`

/** The fonts of a page as files, and the rules that find them there. `called` is the file of the page itself. */
export async function fontsOf(page: string, called: string, values: Values | undefined, fonts: WholeFonts): Promise<Fonts> {
  const files: [string, Buffer][] = [], rules: ((way: string) => string)[] = [], levelled = new Map<string, boolean>(), lost: Loss[] = [], faces = facesIn(page)
  for (const { family, weight, italic, isLevelled, rule } of faces) {
    const whole = await fonts.whole(family, { weight, italic }), file = `fonts/${inPath(family)}-${inPath(weight)}${italic ? '-italic' : ''}.woff2`
    if (!whole) { lost.push({ in: 'fonts/', what: `${family} ${weight}`, outcome: 'dropped', say: `The font or its licence is not in the font folder. ${called} has its letters inside; everything else is set in the next font of the list.` }); continue }
    files.push([file, whole.data], [licenceFile(whole.family), whole.licence])
    rules.push(way => rule(`${way}${file}`))
    levelled.set(family, isLevelled)
  }
  // One family can stand in a list by two names, and the first of them is worn.
  const worn = new Set(faces.map(f => families.get(f.family.toLowerCase())))
  const named = [...values?.values() ?? []].flatMap(({ light, dark }) => [light, dark]).flatMap(v => (v?.kind === 'face' ? v.families : []))
  for (const name of new Set(named)) {
    const family = families.get(name.toLowerCase())
    if (family && !worn.has(family)) lost.push({ in: 'fonts/', what: name, outcome: 'dropped', say: 'No words of the drawing are set in it, so it is not here.' })
  }
  return { files, rules: way => rules.map(one => one(way)), levelled, lost }
}
