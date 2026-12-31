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
import { declarations, deep, parted, type Span, type Term } from '../syntax.ts'
import { isElement } from '../tree.ts'
import type { Values } from '../values.ts'
import { attributesOf, type Components, PAGE, PAGE_OF, withNeeds } from './components/part.ts'
import { inPixels, remIn } from './pixels.ts'
import { COMMENTS, elementsOf, halvesOf, isMark, isOfPage, isWord, PAGE_ELEMENT, PAGE_ROOT, type Put, selectorsOf } from './scope.ts'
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

// -- Selectors. --

interface Change extends Span { readonly text: string }
/** A piece of a selector where some places say something else. */
function changed(selector: string, { from, to }: Span, changes: readonly Change[]): string {
  let text = '', at = from
  for (const change of changes.toSorted((a, b) => a.from - b.from)) if (change.from >= at && change.to <= to) { text += selector.slice(at, change.from) + change.text; at = change.to }
  return text + selector.slice(at, to)
}
/** Where these terms name html or body, or the root of the page. */
const namedIn = (terms: readonly Term[], element: string, root: string): Change[] => terms.flatMap((term, i) => {
  const before = terms[i - 1]
  if (before && isMark(before, ':') && isWord(term, PAGE_ROOT)) return [{ from: before.from, to: term.to, text: root }]
  return isWord(term, PAGE_ELEMENT) && !isMark(before, '.:') ? [{ from: term.from, to: term.to, text: element }] : []
})
/** Whether the element of the page can be what this says, by what stands on it. It can be in any state. */
const canBe = (terms: readonly Term[], wears: ReadonlySet<string>): boolean => terms.every((term, i) => {
  const before = terms[i - 1]
  switch (term.kind) {
    case 'word': return isMark(before, '.') ? wears.has(`.${term.text}`) : isMark(before, ':') || PAGE_ELEMENT.test(term.text)
    case 'hash': return wears.has(term.text)
    case 'block': { const [name] = term.inside; return name?.kind === 'word' && wears.has(`[${name.text.toLowerCase()}]`) }
    case 'call': return !/^(?:is|where)$/.test(term.name) || parted(term.inside, ',').some(one => canBe(one, wears))
    default: return true
  }
})
/** What stands on an element, as a selector finds it. */
const wornBy = (attributes: ReturnType<typeof attributesOf>): ReadonlySet<string> => new Set(attributes.flatMap(({ name, value }) =>
  [`[${name}]`, ...(name === 'class' ? value.split(/\s+/).map(one => `.${one}`) : name === 'id' ? [`#${value}`] : [])]))

/** How a selector of the page is written inside the rule of its element, which is html and body at once: `&` for that, and `& h1` for what stands in it. */
export function onThePage(selector: string, mark: string, wears: ReadonlySet<string>): Put {
  const elements = elementsOf(selector), last = elements.findLastIndex(isOfPage), spans = elements.map((one): Span => ({ from: one[0]!.from, to: one.at(-1)!.to })), end = selector.length
  // What it says of html in brackets finds the same element, by its mark, and weighs as much.
  const inner = [...deep(elements.flat())].flatMap(term => (term.kind === 'call' ? namedIn(term.inside, `div:where(${mark})`, mark) : []))
  const between = (i: number) => selector.slice(spans[i]!.to, spans[i + 1]?.from ?? spans[i]!.to).replace(COMMENTS, '').trim()
  /** Whether the next one that it names stands in this one. */
  const holds = (i: number) => /^>?$/.test(between(i))
  const standing = elements.flatMap((_, k) => {
    // The two stand in each other and beside nothing, so at most the first two that a selector names can be them.
    const both = elements.slice(0, k + 1)
    if (k < last || k > Math.max(last, 1) || !both.every((one, i) => (i <= last || canBe(one, wears)) && holds(i))) return []
    // Right inside html stands body alone.
    if (k === 0 && between(0) && !isWord(elements[0]![0], /^body$/i) && isOfPage(elements[0]!)) return []
    const own = both.map((one, i) => changed(selector, spans[i]!, [...inner, ...namedIn(one, ':not(html)', `[${PAGE_OF}]`), ...one.filter(term => isMark(term, '*')).map(term => ({ from: term.from, to: term.to, text: '' }))]))
    return [`&${own.join('')}${changed(selector, { from: spans[k]!.to, to: end }, inner)}`]
  })
  return { inside: [...standing, ...(last < 0 ? [`& ${changed(selector, { from: spans[0]!.from, to: end }, inner)}`] : [])] }
}

// -- What is not the same. --

/** What html and body say of themselves that an element in a site takes otherwise, and what they say without a change. */
const OF_THE_SCREEN = /^(?:margin.*|(?:max-)?(?:width|height|inline-size|block-size)|overflow(?:-(?:x|y|inline|block))?|overscroll-.*|scroll-.*|position|float)$/, NOTHING = /^(?:(?:0(?:px)?|auto|none|100%|static|relative|visible)(?:\s+|$))+$/
/** What of these styles comes out otherwise there, and why. */
function otherwise(css: string, file: string): readonly Loss[] {
  const all = declarations(css, 'sheet').flatMap(({ property, value, selectors: [own = '', ...inner], within }): (readonly [what: string, say: string])[] => {
    const names = (list: string) => selectorsOf(list).map(elementsOf), layer = within.find(one => /^@layer(?![\w-])/i.test(one)), scope = within.find(one => /^@scope(?![\w-])/i.test(one)), other = inner.find(one => names(one).some(elements => elements.some(isOfPage)))
    return [
      ...(layer ? [[layer, 'Every rule in a layer gives way to the one that keeps the styles of the site out of the page, so none of these shows.'] as const] : []),
      ...(scope ? [[scope, 'What it says of a kind of element, such as every h1, gives way to the rule that keeps the styles of the site out of the page.'] as const] : []),
      ...(other ? [[other, 'It stands inside another rule, so there it means html and body of the site and not the page.'] as const] : []),
      ...(OF_THE_SCREEN.test(property) && !NOTHING.test(css.slice(value.from, value.to)) && names(own).some(elements => isOfPage(elements.at(-1)!))
        ? [[`${property} of ${own}`, 'One element of the site stands for html and body. Its paper ends where the page does, and the site around it is what scrolls.'] as const] : []),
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

/** The styles of the page with those of its parts, or nothing where there is no page. `rem` is how large one is in a drawing. */
export function pageCss(components: Components, { design, file, faces, foundation, address }: Dressed): { readonly css: string; readonly lost: readonly Loss[] } | undefined {
  const box = components.get(PAGE)?.tree.childNodes.find(isElement)
  if (!box) return undefined
  const all = withNeeds([PAGE], components).filter(one => one.css), together = all.map(one => one.css).join('\n'), rem = remIn(together), wears = wornBy(attributesOf(box))
  const sheets = all.map(({ name, css }) => ({ name, ...halvesOf(withPictures(rem === undefined ? css : inPixels(css, rem), address), one => onThePage(one, markOf(design), wears)) }))
  const css = [
    comment(`The page of ${design} with all that it wears, also the names of its foundation and the styles of its parts. It holds inside the element with ${markOf(design).slice(1, -1)} and nowhere else, except for the names of fonts and animations.`),
    ...faces, ...foundation?.known ?? [], ...sheets.flatMap(one => one.around),
    [
      `${boxOf(design)} {`, BEGINS, ...CLEARED,
      ...(foundation ? [...foundation.names('&'), ...groundRules(foundation.values, HERE)] : []),
      ...sheets.flatMap(({ name, inside }) => (inside.length ? [comment(name === PAGE ? 'The page itself.' : name), ...inside] : [])),
      '}',
    ].join('\n'),
  ].join('\n\n')
  const unsaid: readonly Loss[] = rem === undefined && inPixels(together, 1) !== together
    ? [{ in: file, what: 'rem', outcome: 'approximated', say: 'The page gives html another size on some screens, and there it follows html of the site.' }] : []
  return { css: `${css}\n`, lost: [...otherwise(together, file), ...unsaid] }
}
