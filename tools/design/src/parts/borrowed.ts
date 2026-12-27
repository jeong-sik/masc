// What a page gives its parts by its own style sheets. A part goes out with the
// one that is written in it, so where it is used next all of this is gone.
import type { Built } from '../built.ts'
import type { Drawing } from '../eyes/look.ts'
import { BEGINS, readWorn, type Worn } from '../eyes/worn.ts'
import { MARK, OF, OURS } from '../expand.ts'
import { few } from '../few.ts'

/** By the name of a part, the properties that it has only so. */
export type Borrowed = Readonly<Record<string, readonly string[]>>

/** Where a part stands, and how much room it has there, is for the page to say. */
const OF_ITS_PLACE = new RegExp(`^(${[
  'margin.*', 'inset.*', 'top', 'right', 'bottom', 'left', 'float', 'position.*', 'z-index', 'transform.*', 'translate', 'rotate', 'scale',
  '((min|max)-)?(width|height|inline-size|block-size)', 'flex(-(grow|shrink|basis))?', 'order', 'grid-(area|row|column).*', '(align|justify|place)-self',
].join('|')})$`)
/** An element has these from what is around it, where no style says them of itself. */
const HANDED_ON = ['color', 'font-family', 'font-size', 'font-weight', 'line-height', 'letter-spacing']

/** Those of these properties, by the marks of elements, that are otherwise without the style sheets of the page itself. Runs inside the page. */
function givenBy(asked: Readonly<Record<string, readonly string[]>>, MARK: string): Record<string, string[]> {
  // What goes over to another value has the old one at first.
  const still = new CSSStyleSheet()
  still.replaceSync('* { transition: none !important }')
  document.adoptedStyleSheets.push(still)
  const own = [...document.styleSheets].filter(({ ownerNode: by }) => by instanceof Element && !by.hasAttribute('data-from') && !by.hasAttribute('data-part-style'))
  const all = Object.entries(asked).flatMap(([mark, names]) => { const e = document.querySelector(`[${MARK}="${mark}"]`); return e ? [{ mark, names, style: getComputedStyle(e) }] : [] })
  const read = () => all.map(({ names, style }) => names.map(name => style.getPropertyValue(name))), worn = read()
  for (const sheet of own) sheet.disabled = true
  const bare = read()
  for (const sheet of own) sheet.disabled = false
  return Object.fromEntries(all.map(({ mark, names }, i) => [mark, names.filter((_, n) => worn[i]![n] !== bare[i]![n])]))
}

/** For a page as it is laid out now. `worn` is what it wears, where that was read already. */
export async function borrowedIn({ run }: Pick<Drawing, 'run'>, { places }: Built, worn?: Worn): Promise<Borrowed> {
  if (!Object.keys(places).length) return {}
  const { rules, looks, dresses } = worn ?? await run(readWorn, MARK, OF, OURS, BEGINS), asked: Record<string, readonly string[]> = {}
  /** The part that writes the element: the one that it is the outermost of, or the one that it is inside of. */
  const partAt = (mark: string) => (places[mark] ?? places[mark.replace(/\/[^/]*$/, '')])?.part
  for (const [mark, { dress }] of Object.entries(looks)) {
    if (partAt(mark) === undefined) continue
    const sets = dresses[dress]!.rules.map(i => rules[i]!).filter(({ of, on, idle }) => of === 'sheet' && on && !idle).flatMap(rule => Object.keys(rule.sets))
    asked[mark] = [...new Set(places[mark] ? [...sets.filter(name => !OF_ITS_PLACE.test(name)), ...HANDED_ON] : sets)]
  }
  const given = new Map<string, Set<string>>()
  for (const [mark, names] of Object.entries(await run(givenBy, asked, MARK))) {
    const part = partAt(mark)!, known = given.get(part) ?? new Set<string>()
    for (const name of names) known.add(name)
    if (known.size) given.set(part, known)
  }
  return Object.fromEntries([...given].map(([part, names]) => [part, [...names]]))
}

export const sayBorrowed = (borrowed: Borrowed): string[] => [...Map.groupBy(Object.entries(borrowed), ([, names]) => few(names))]
  .map(([names, those]) => `the page's own <style> dresses ${those.map(([part]) => part).join(', ')} (${names}); a part goes out with the one in it alone, and stands here so`)
