// What a page has where html or body takes back what was said of it, as `inherit`
// does and a ground of `none`. A drawing shows there what is around: html around
// body, and nothing around html. In a site others stand around the page, so what
// a drawing shows is written out in that place.
import { declarations, parted, type Term, termsOf } from '../syntax.ts'
import { elementsOf, pieceIn, selectorsOf } from './scope.ts'

/** One thing that is said of the page, and where it holds. */
interface Word { readonly property: string; readonly value: string; readonly selectors: readonly string[]; readonly within: readonly string[] }
const isItself = (selector: string): boolean => { const [first = [], second] = elementsOf(selector); return selector.startsWith('&') && !second && pieceIn(first) < 0 }
/** What these rules say of the element in whose rule they stand, which is `&` for them. */
export const wordsIn = (css: string): readonly Word[] => declarations(css, 'sheet').flatMap(({ property, value, selectors, within }) => {
  const its = selectors.map(list => selectorsOf(list).filter(isItself).join(', '))
  return its.every(Boolean) ? [{ property, value: css.slice(value.from, value.to), selectors: its, within }] : []
})
/** Whether what stands in an element takes it over. */
export const isInherited = ({ property }: Word): boolean => /^(?:color|cursor|font|hyphens|letter-spacing|line-height|list-style|overflow-wrap|pointer-events|quotes|tab-size|text-(?!box|decoration|overflow)|visibility|white-space|word-|-webkit-(?:font|text))/.test(property)
const isAlways = ({ selectors, within }: Word): boolean => !within.length && selectors.every(one => one === '&')

/** Whether one says the other as well, as `font` says how high a line is. */
export const isPart = (part: string, whole: string): boolean => (whole === 'all' ? part !== whole && !part.startsWith('--')
  : /^(?:background|border|font|list-style|margin|outline|padding|text-decoration)$/.test(whole) && (part.startsWith(`${whole}-`) || (whole === 'font' && part === 'line-height')))

/** What the ground of an element can say beside a colour. */
const NO_COLOUR = /^(?:none|(?:no-)?repeat(?:-[xy])?|space|round|scroll|fixed|local|center|top|right|bottom|left|cover|contain|auto|(?:border|padding|content)-box|text)$/i
const isPicture = (term: Term): boolean => term.kind === 'url' || (term.kind === 'call' && /^(?:url|(?:-webkit-)?(?:image-set|cross-fade)|image|element|(?:repeating-)?(?:linear|radial|conic)-gradient)$/.test(term.name))
const isColour = (term: Term): boolean => term.kind === 'hash' || (term.kind === 'word' && !NO_COLOUR.test(term.text)) || (term.kind === 'call' && !isPicture(term) && !/^(?:calc|min|max|clamp)$/.test(term.name))
export const hasPicture = (value: string): boolean => termsOf(value).some(isPicture)
/** The colour in what `background` says. It stands with the last picture. */
export const colourIn = (value: string): string | undefined => { const colour = parted(termsOf(value), ',').at(-1)!.find(isColour); return colour && value.slice(colour.from, colour.to) }

/** What stands there instead: a value, and what else is said with it, right behind it in the same rule. */
export interface Instead { readonly value: string; readonly more: string }
/** `said` is all that holds there otherwise, the last of those that win. Gives nothing where that says more at once, as `font` does for whoever asks how large it is. */
export function insteadOf(property: string, said: readonly Word[], mark = ''): Instead | undefined {
  const its = said.flatMap((one): readonly Word[] => {
    if (one.property === property || isPart(one.property, property)) return [one]
    if (!isPart(property, one.property)) return []
    const value = one.property === 'all' ? one.value : property === 'background-color' ? colourIn(one.value) : undefined
    return [value === undefined ? one : { ...one, property, value }]
  })
  // Where another one always holds and says as much, nobody sees what comes before it.
  const left = its.filter((one, i) => !its.slice(i + 1).some(next => isAlways(next) && [property, one.property].includes(next.property)))
  if (left.some(one => isPart(property, one.property))) return undefined
  const [first] = left, own = first?.property === property && isAlways(first) ? first : undefined, rest = left.slice(own ? 1 : 0), text = ({ property, value }: Word) => `${property}: ${value}${mark};`
  // Those that hold somewhere are rules of their own, and then the others have to be as well, to come after them.
  const more = rest.map(one => (rest.every(isAlways) ? text(one) : [...one.within, ...one.selectors].reduceRight((inside, at) => `${at} { ${inside} }`, text(one))))
  return { value: own?.value ?? 'initial', more: more.map(one => ` ${one}`).join('') }
}
