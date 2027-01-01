// The page of a design for a site of React that has styles of its own. One
// element stands there for html and body, and all that the page wears is one
// sheet that holds inside of it and nowhere else. What the site says of every
// h1 gives way to it, whichever of the two is loaded first.
// The rules lie in that of the element and not in a scope: tools write out a
// rule in another one for older browsers, and those drop a scope whole.
import { withPictures } from '../compose.ts'
import { comment, plain } from '../css.ts'
import { groundRules, type Names } from '../ground.ts'
import type { Loss } from '../loss.ts'
import { type Declaration, declarations, termsOf } from '../syntax.ts'
import type { Values } from '../values.ts'
import { colourIn, hasPicture, insteadOf, isInherited, isPart, wordsIn } from './back.ts'
import { type Components, PAGE, PAGE_OF, withNeeds } from './components/part.ts'
import { inPixels, USUAL } from './pixels.ts'
import { elementsOf, halvesOf, isOfPage, isWord, type Said, selectorsOf } from './scope.ts'
import { type Around, CLASS, followsHtml, ofHtmlAlone, onThePage, PLACES, pressedIn, remIn, saidOf, type Stands, takesBack, wearsIn, weightOf } from './standing.ts'
import type { Named } from './styles.ts'

const markOf = (design: string) => `[${PAGE_OF}="${design}"]`
/** Weighs as much as five elements and no class, and so does whatever stands in its rule. That is more than a site says of every `main article h1`, and less than what it says of a class. */
const boxOf = (design: string) => `div:where(${markOf(design)}):not(html html html html)`

/** What `lang` says to the browser. It chooses the font of the words by that, and `all` takes it away too. */
const SPOKEN = '-webkit-locale: revert-layer;'
/** What html and body are before anybody says something of them, whatever the site around them wears. It can still hide them. */
const BEGINS = `all: initial; ${SPOKEN} color-scheme: light; display: flow-root; box-sizing: border-box; position: relative; isolation: isolate; width: 100%; min-height: 100dvh; background-color: Canvas; visibility: inherit; pointer-events: inherit;`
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
const OF_THE_SCREEN = /^(?:margin.*|(?:max-)?(?:width|height|inline-size|block-size)|overflow(?:-(?:x|y|inline|block))?|overscroll-.*|scroll-.*|position|float)$/, NOTHING = /^(?:(?:0(?:px)?|1|auto|none|100%|static|relative|visible|block)(?:\s+|$))+$/
/** Html stands around body, so each of these is seen of the two. A line is seen where it has a width, whatever else is said of it. */
const EACH = ['background', 'border', 'box-shadow', 'opacity', 'outline', 'padding'], OF_EACH = new RegExp(`^(?:${EACH.join('|')})(?!\\w)`), OF_A_LINE = /^(?:border|outline)-(?:.*-)?(?:collapse|color|offset|radius|spacing|style)$/
const isNoLine = ({ property, terms }: Declaration): boolean => { const widths = terms.flatMap(term => (term.kind === 'number' ? [term.value] : [])); return /^(?:border|outline)/.test(property) && (terms.some(term => isWord(term, /^(?:none|hidden)$/i)) || (widths.length > 0 && !widths.some(Boolean))) }
/** What of these styles comes out otherwise there, and why. `ground` is what the foundation says of body, and `shows` what is around body. */
function otherwise(css: string, file: string, standsFor: (selector: string) => Stands, ground: readonly string[], shows: Around['shows']): readonly Loss[] {
  const said = declarations(css, 'sheet'), wordOf = ({ value }: Declaration) => css.slice(value.from, value.to), isNothing = (one: Declaration) => NOTHING.test(wordOf(one)) || isNoLine(one)
  // Nobody presses the page as a whole, or goes to it with the keys.
  const isOf = ({ selectors: [own = '', inner] }: Declaration, find: (stands: Stands) => string | undefined) => inner === undefined && selectorsOf(own).some(selector => !/:(?:active|focus|hover|target)/i.test(selector) && find(standsFor(selector)) !== undefined), isOfBody = (one: Declaration) => isOf(one, ({ body: [own] }) => own)
  const eachIn = (property: string) => (OF_A_LINE.test(property) ? '' : OF_EACH.exec(property)?.[0] ?? ''), ofBody = [...ground, ...said.flatMap(one => (!takesBack(one) && isOfBody(one) ? [one.property] : []))], each = new Set(ofBody.map(eachIn))
  // Body can also take over what does not come to it by itself.
  const taken = new Set(said.flatMap(one => (/^inherit$/i.test(wordOf(one)) && isOfBody(one) ? (one.property === 'all' ? EACH : [eachIn(one.property)]) : [])))
  // The colour of html is still seen through a ground without one, and beside one that is the same.
  const isCovered = ground.includes('background-color') || said.some(one => !takesBack(one) && isOfBody(one) && (one.property === 'background-color' || (one.property === 'background' && colourIn(wordOf(one)) !== undefined)))
  const isOfEach = (one: Declaration) => { const which = eachIn(one.property); return which !== '' && (which === 'background' && !hasPicture(wordOf(one)) ? isCovered && !isOfBody(one) : each.has(which) || taken.has(which)) }
  // Paper and ink that body does not have of its own come from html, and so in its scheme.
  const scheme = shows('color-scheme', ''), isSaying = (name: string, one: string) => one === name || isPart(name, one), isBare = (one: Declaration) => takesBack(one) || (one.property === 'background' && colourIn(wordOf(one)) === undefined)
  const hasOwn = ['color', 'background-color'].every(name => ofBody.some(one => isSaying(name, one)) && !said.some(one => isBare(one) && isSaying(name, one.property) && isOfBody(one))), isOther = (one: Declaration) => one.property === 'color-scheme' && !hasOwn && (scheme?.value !== wordOf(one) || scheme.more !== '')
  const all = said.flatMap((one): (readonly [what: string, say: string])[] => {
    const { property, selectors: [own = '', ...inner], within } = one, isSaid = !isNothing(one) && !takesBack(one)
    const names = (list: string) => selectorsOf(list).map(elementsOf), layer = within.find(one => /^@layer(?![\w-])/i.test(one)), scope = within.find(one => /^@scope(?![\w-])/i.test(one)), other = inner.find(one => names(one).some(elements => elements.some(isOfPage)))
    return [
      ...(layer ? [[layer, 'Every rule in a layer gives way to the one that keeps the styles of the site out of the page, so none of these shows.'] as const] : []),
      ...(scope ? [[scope, 'What it says of a kind of element, such as every h1, gives way to the rule that keeps the styles of the site out of the page.'] as const] : []),
      ...(other ? [[other, 'It stands inside another rule, so there it means html and body of the site and not the page.'] as const] : []),
      ...(OF_THE_SCREEN.test(property) && !isNothing(one) && names(own).some(elements => isOfPage(elements.at(-1)!))
        ? [[`${property} of ${own}`, 'One element of the site stands for html and body. Its paper ends where the page does, and the site around it is what scrolls.'] as const] : []),
      ...(isSaid && PLACES.test(property) && isOf(one, ofHtmlAlone) ? [[`${property} of ${own}`, 'In a drawing this places body in html. One element of the site stands for the two, and is as wide as its place.'] as const] : []),
      ...(isSaid && isOfEach(one) && isOf(one, ({ html }) => html) ? [[`${property} of ${own}`, 'In a drawing html has one and body has another in it. One element of the site stands for the two, and has that of body.'] as const] : []),
      ...(isSaid && isOther(one) && isOfBody(one) ? [[`${property} of ${own}`, 'In a drawing the paper and the ink that nobody chose are those of html. One element of the site stands for the two, and has those of body.'] as const] : []),
      ...(takesBack(one) && isOfBody(one) && !shows(property, '', wordOf(one)) && ofBody.some(other => other === property || isPart(other, property) || isPart(property, other))
        ? [[`${property} of ${own}`, 'In a drawing body has there what html has, which says it together with other things. Here it keeps what is said of body elsewhere.'] as const] : []),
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
  const names = foundation?.names('&') ?? [], groundOf = (page: string) => (foundation ? groundRules(foundation.values, { ...HERE, page }) : [])
  /** `rules` is what is said of what is around it, and `ground` what its foundation says of it, which is left where it goes back by a layer. */
  const around = (size: number | undefined, rules: readonly string[], ground: readonly string[]): Around => {
    const [begins, its, itsSize, itsGround] = [[`& { ${BEGINS} }`], rules, size === undefined ? rules : [`& { font-size: ${plain(size)}px }`], ground].map(some => wordsIn(some.join('\n')))
    return {
      size,
      shows: (property, mark, word = '') => insteadOf(property, [
        ...begins!,
        ...(property === 'font-size' ? itsSize! : /^initial$/i.test(word) ? its!.filter(one => !isInherited(one)) : its!),
        ...(/^revert-layer$/i.test(word) ? itsGround! : []),
      ], mark),
    }
  }
  // Around html the words of a browser are black, also where those of html itself would be white. What goes back to the browser does not take them from there.
  const belowHtml = groundOf('html'), black = around(USUAL, ['& { color: #000 }'], []), ofBrowser = around(USUAL, [], belowHtml)
  const aroundHtml: Around = { size: USUAL, own: rem, shows: (property, mark, word = '') => (/^revert/i.test(word) ? ofBrowser : black).shows(property, mark, word) }
  /** What is said of html where a selector finds it so, and what won comes last. All of it gives way to the ground and to what is said of body, so it has no weight. */
  const saidOfHtml = (find: (stands: Stands) => string | undefined, isPressed: boolean, isSuch: (weight: number) => boolean): readonly string[] => {
    const weights = new Set(declarations(together, 'sheet').flatMap(({ selectors: [own = ''], important }) => (important || !isPressed ? selectorsOf(own).filter(one => find(standsFor(one)) !== undefined).map(weigh).filter(isSuch) : [])))
    return [...weights].toSorted((a, b) => a - b).flatMap(weight => all.flatMap(({ css }) => sized(halvesOf(withPictures(css, address), (one, block) => {
      const html = find(standsFor(one))
      return html === undefined || weigh(one) !== weight ? {} : { inside: saying([html], saidOf(isPressed ? pressedIn(block) : block, 'html', aroundHtml)) }
    }).inside)))
  }
  /** With the names, which the foundation gives to `:root`. */
  const rulesOfHtml = (find: (stands: Stands) => string | undefined): readonly string[] => [...saidOfHtml(find, false, weight => weight < CLASS), ...names, ...saidOfHtml(find, false, weight => weight >= CLASS), ...saidOfHtml(find, true, () => true)]
  const ofHtml = rulesOfHtml(ofHtmlAlone), aboveHtml = [...belowHtml, ...rulesOfHtml(({ html }) => html)], aroundBody = around(rem, aboveHtml, groundOf('&'))
  const sheets = all.map(({ name, css }) => {
    const { around, inside } = halvesOf(withPictures(css, address), (one, block) => { const { body, inside } = standsFor(one); return { inside: [...saying(body, body.length ? saidOf(block, 'body', aroundBody) : ''), ...saying(inside, block)] } })
    return { name, around: sized(around), inside: sized(inside) }
  })
  const css = [
    comment(`The page of ${design} with all that it wears, also the names of its foundation and the styles of its parts. It holds inside the element with ${markOf(design).slice(1, -1)} and nowhere else, except for the names of fonts and animations.`),
    ...faces, ...foundation?.known ?? [], ...sheets.flatMap(one => one.around),
    [
      `${boxOf(design)} {`, BEGINS, ...CLEARED,
      ...(ofHtml.length > names.length ? [comment('What it says of html. What it says of body wins over that.')] : []), ...ofHtml,
      ...groundOf('&'),
      ...sheets.flatMap(({ name, inside }) => (inside.length ? [comment(name === PAGE ? 'The page itself.' : name), ...inside] : [])),
      '}',
    ].join('\n'),
  ].join('\n\n')
  const unsaid: readonly Loss[] = rem === undefined && (inPixels(together, 1) !== together || followsHtml(components))
    ? [{ in: file, what: 'the size of html', outcome: 'approximated', say: 'The page gives it another one on some screens. So what is a share of it, as every rem is, follows the site there.' }] : []
  return { css: `${css}\n`, lost: [...otherwise(together, file, standsFor, wordsIn(groundOf('&').join('\n')).map(({ property }) => property), aroundBody.shows), ...unsaid] }
}
