// The page of a design for a site of React that has styles of its own. One
// element stands there for html and body, and all that the page wears is one
// sheet that holds inside of it and nowhere else. What the site says of every
// h1 gives way to it, whichever of the two is loaded first.
// The rules lie in that of the element and not in a scope: tools write out a
// rule in another one for older browsers, and those drop a scope whole.
import { withPictures } from '../compose.ts'
import { comment } from '../css.ts'
import { groundRules, type Names } from '../ground.ts'
import type { Loss } from '../loss.ts'
import { type Declaration, declarations, termsOf } from '../syntax.ts'
import type { Values } from '../values.ts'
import { type Components, PAGE, PAGE_OF, withNeeds } from './components/part.ts'
import { inPixels, USUAL } from './pixels.ts'
import { elementsOf, halvesOf, isOfPage, type Said, selectorsOf } from './scope.ts'
import { followsHtml, isUnsaid, onThePage, PLACES, remIn, saidOf, type Stands, type Who, wearsIn, weightOf } from './standing.ts'
import type { Named } from './styles.ts'

const markOf = (design: string) => `[${PAGE_OF}="${design}"]`
/** Weighs as much as five elements and no class, and so does whatever stands in its rule. That is more than a site says of every `main article h1`, and less than what it says of a class. */
const boxOf = (design: string) => `div:where(${markOf(design)}):not(html html html html)`

/** What `lang` says to the browser. It chooses the font of the words by that, and `all` takes it away too. */
const SPOKEN = '-webkit-locale: revert-layer;'
/** What html and body are before anybody says something of them, whatever the site around them wears. It can still hide them. */
const BEGINS = `all: initial; ${SPOKEN} color-scheme: light; display: flow-root; box-sizing: border-box; position: relative; isolation: isolate; width: 100%; min-height: 100dvh; background: Canvas; visibility: inherit; pointer-events: inherit;`
/** Takes away what the site says of every element. What an attribute says, such as the size of a picture, would go with `revert`, and stays with `revert-layer`. The point around the words in a cell is of that kind too, though nobody writes it. */
const CLEARED = [
  `&::before, &::after, & *, & ::before, & ::after, & ::placeholder, & ::file-selector-button { all: revert; ${SPOKEN} }`,
  '& :where([width], [height]) { width: revert-layer; height: revert-layer; aspect-ratio: revert-layer; }',
  '& :where(ol[type]) { list-style-type: revert-layer; }',
  '& :where(td, th) { padding: 1px; }',
  '& :where(svg, svg *) { all: revert-layer; box-sizing: revert; margin: revert; border: revert; padding: revert; vertical-align: revert; }',
  '& :where(svg:not([display])) { display: revert; }',
]
/** The ground weighs no more than a rule of the page for every element, and stands before those. So all of them win over it, as they do over its layer in a drawing. */
const HERE: Names = { every: '&, & *, &::before, &::after, & ::before, & ::after', page: '&', such: state => `&:where(${state}), & :where(${state})`, kinds: tags => `& :where(${tags})` }

// -- What is not the same. --

/** What html and body say of themselves that an element in a site takes otherwise, what they say without a change, and what shows of each of the two in a drawing. */
const OF_THE_SCREEN = /^(?:margin.*|(?:max-)?(?:width|height|inline-size|block-size)|overflow(?:-(?:x|y|inline|block))?|overscroll-.*|scroll-.*|position|float)$/, NOTHING = /^(?:(?:0(?:px)?|auto|none|100%|static|relative|visible|block)(?:\s+|$))+$/, OF_EACH = /^(?:background|border|box-shadow|outline|padding)(?![\w])/
/** What of these styles comes out otherwise there, and why. `hasPaper` is whether the ground gives body one. */
function otherwise(css: string, file: string, standsFor: (selector: string) => Stands, hasPaper: boolean): readonly Loss[] {
  const said = declarations(css, 'sheet'), isNothing = ({ value }: Declaration) => NOTHING.test(css.slice(value.from, value.to))
  const isOf = (who: Who, one: Declaration) => { const [own = '', inner] = one.selectors; return inner === undefined && !isUnsaid(one) && selectorsOf(own).some(selector => standsFor(selector)[who]?.length) }
  const eachIn = ({ property }: Declaration) => OF_EACH.exec(property)?.[0] ?? '', ofBody = new Set([hasPaper ? 'background' : '', ...said.flatMap(one => (isOf('body', one) ? [eachIn(one)] : []))].filter(Boolean))
  const all = said.flatMap((one): (readonly [what: string, say: string])[] => {
    const { property, selectors: [own = '', ...inner], within } = one, isOfHtml = !isNothing(one) && isOf('html', one)
    const names = (list: string) => selectorsOf(list).map(elementsOf), layer = within.find(one => /^@layer(?![\w-])/i.test(one)), scope = within.find(one => /^@scope(?![\w-])/i.test(one)), other = inner.find(one => names(one).some(elements => elements.some(isOfPage)))
    return [
      ...(layer ? [[layer, 'Every rule in a layer gives way to the one that keeps the styles of the site out of the page, so none of these shows.'] as const] : []),
      ...(scope ? [[scope, 'What it says of a kind of element, such as every h1, gives way to the rule that keeps the styles of the site out of the page.'] as const] : []),
      ...(other ? [[other, 'It stands inside another rule, so there it means html and body of the site and not the page.'] as const] : []),
      ...(OF_THE_SCREEN.test(property) && !isNothing(one) && names(own).some(elements => isOfPage(elements.at(-1)!))
        ? [[`${property} of ${own}`, 'One element of the site stands for html and body. Its paper ends where the page does, and the site around it is what scrolls.'] as const] : []),
      ...(isOfHtml && PLACES.test(property) ? [[`${property} of ${own}`, 'In a drawing this places body in html. One element of the site stands for the two, and is as wide as its place.'] as const] : []),
      ...(isOfHtml && ofBody.has(eachIn(one)) ? [[`${property} of ${own}`, 'In a drawing html has one and body has another in it. One element of the site stands for the two, and has that of body.'] as const] : []),
    ]
  })
  return [...new Map(all).entries()].map(([what, say]) => ({ in: file, what, outcome: 'approximated', say }))
}

export interface Dressed {
  /** What the design is called, and this sheet of it. */
  readonly design: string
  readonly file: string
  /** The rules of its fonts, for a file that lies where this one does. */
  readonly faces: readonly string[]
  readonly foundation: (Named & { readonly values: Values }) | undefined
  /** Where a picture lies for this file. */
  readonly address: (picture: string) => string | undefined
}

/** The styles of the page with those of its parts, or nothing where there is no page. */
export function pageCss(components: Components, { design, file, faces, foundation, address }: Dressed): { readonly css: string; readonly lost: readonly Loss[] } | undefined {
  if (!components.has(PAGE)) return undefined
  const all = withNeeds([PAGE], components).filter(one => one.css), together = all.map(one => one.css).join('\n'), rem = remIn(components), wears = wearsIn(components)
  const standsFor = (selector: string) => onThePage(selector, markOf(design), wears), weigh = (selector: string) => weightOf(termsOf(selector)), sized = (rules: readonly string[]) => (rem === undefined ? rules : rules.map(one => inPixels(one, rem)))
  const saying = (selectors: readonly string[], block: string): readonly Said[] => (block.trim() ? selectors.map(selector => ({ selector, block })) : [])
  const sheets = all.map(({ name, css }) => {
    const { around, inside } = halvesOf(withPictures(css, address), (one, block) => { const { body, inside } = standsFor(one); return { inside: [...saying(body, saidOf(block, 'body', rem)), ...saying(inside, block)] } })
    return { name, around: sized(around), inside: sized(inside) }
  })
  // What is said of html alone gives way to the ground and to all that is said of body. So it stands before them and has no weight, and what weighed more comes later.
  const weights = new Set(declarations(together, 'sheet').flatMap(({ selectors: [own = ''] }) => selectorsOf(own).filter(one => standsFor(one).html !== undefined).map(weigh)))
  const ofHtml = [...weights].toSorted((a, b) => a - b).flatMap(weight => all.flatMap(({ css }) => sized(halvesOf(withPictures(css, address), (one, block) => {
    const { html } = standsFor(one)
    return html === undefined || weigh(one) !== weight ? {} : { inside: saying([html], saidOf(block, 'html', USUAL)) }
  }).inside)))
  const css = [
    comment(`The page of ${design} with all that it wears, also the names of its foundation and the styles of its parts. It holds inside the element with ${markOf(design).slice(1, -1)} and nowhere else, except for the names of fonts and animations.`),
    ...faces, ...foundation?.known ?? [], ...sheets.flatMap(one => one.around),
    [
      `${boxOf(design)} {`, BEGINS, ...CLEARED,
      ...(foundation ? foundation.names('&') : []),
      ...(ofHtml.length ? [comment('What it says of html. What it says of body wins over that.'), ...ofHtml] : []),
      ...(foundation ? groundRules(foundation.values, HERE) : []),
      ...sheets.flatMap(({ name, inside }) => (inside.length ? [comment(name === PAGE ? 'The page itself.' : name), ...inside] : [])),
      '}',
    ].join('\n'),
  ].join('\n\n')
  const unsaid: readonly Loss[] = rem === undefined && (inPixels(together, 1) !== together || followsHtml(components))
    ? [{ in: file, what: 'the size of html', outcome: 'approximated', say: 'The page gives it another one on some screens. So what is a share of it, as every rem is, follows the site there.' }] : []
  return { css: `${css}\n`, lost: [...otherwise(together, file, standsFor, foundation?.values.has('paper') === true), ...unsaid] }
}
