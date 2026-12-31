// What a page says of html and of body, for the one element that stands for the
// two in a site. In a drawing body lies in html: it takes over what html says of
// words, and what is said of body itself wins, however heavy the other is. So
// the two have to be told apart, also where a selector names neither of them.
import { plain } from '../css.ts'
import { type Declaration, declarations, deep, parted, type Span, type Term, termsOf } from '../syntax.ts'
import { colourIn, type Instead } from './back.ts'
import { type Attributes, type Components, PAGE, PAGE_OF, withNeeds, type Wore } from './components/part.ts'
import { USUAL } from './pixels.ts'
import { COMMENTS, elementsOf, isMark, isOfPage, isWord, PAGE_ROOT, pieceIn, PSEUDO_ELEMENT, selectorsOf } from './scope.ts'

export type Who = keyof Wore
/** What stands on each of them, as a selector finds it. */
export type Wears = Readonly<Record<Who, ReadonlySet<string>>>
const wornBy = (attributes: Attributes): ReadonlySet<string> => new Set(attributes.flatMap(({ name, value }) =>
  [`[${name}]`, ...(name === 'class' ? value.split(/\s+/).map(one => `.${one}`) : name === 'id' ? [`#${value}`] : [])]))
export function wearsIn(components: Components): Wears {
  const { html = [], body = [] } = components.get(PAGE)?.wore ?? {}
  return { html: wornBy(html), body: wornBy(body) }
}

const BOTH: readonly Who[] = ['html', 'body'], CALLED: Readonly<Record<Who, RegExp>> = { html: /^html$/i, body: /^body$/i }
/** The first elements that a selector can name, the outermost first. The two stand in each other, and beside nothing. */
const OUTERMOST: readonly (readonly Who[])[] = [['html'], ['body'], BOTH]
/** By what stands beside it. In a site that is for the site to say, so it is said of neither. */
const BESIDE = /^(?:(?:first|last|only)-(?:child|of-type)|nth-)/i
const isBeside = (term: Term): boolean => (term.kind === 'word' && BESIDE.test(term.text)) || (term.kind === 'call' && BESIDE.test(term.name))

/** Whether that one can be what this says, by what stands on it. It can be in any state. Where `isNamed`, the selector names the one or the other here or further in, and then what stands on neither can still come there, as the name of a theme does. */
const canBe = (terms: readonly Term[], who: Who, wears: Wears, isNamed: boolean): boolean => {
  const other = who === 'html' ? 'body' : 'html', has = (name: string) => wears[who].has(name) || (isNamed && !wears[other].has(name))
  return terms.every((term, i) => {
    const before = terms[i - 1]
    switch (term.kind) {
      case 'word': return isMark(before, '.') ? has(`.${term.text}`) : isMark(before, ':') ? !isBeside(term) && (who === 'html' || !PAGE_ROOT.test(term.text)) : CALLED[who].test(term.text)
      case 'hash': return has(term.text)
      case 'block': { const [name] = term.inside; return name?.kind === 'word' && has(`[${name.text.toLowerCase()}]`) }
      case 'call': return /^(?:is|where)$/.test(term.name) ? parted(term.inside, ',').some(one => canBe(one, who, wears, isNamed)) : !isBeside(term) && !(term.name === 'not' && [...deep(term.inside)].some(isBeside))
      default: return true
    }
  })
}

// -- Selectors. --

interface Change extends Span { readonly text: string }
/** A piece of a selector where some places say something else. */
function changed(selector: string, { from, to }: Span, changes: readonly Change[]): string {
  let text = '', at = from
  for (const change of changes.toSorted((a, b) => a.from - b.from)) if (change.from >= at && change.to <= to) { text += selector.slice(at, change.from) + change.text; at = change.to }
  return text + selector.slice(at, to)
}
/** Where these terms name one of those, or the root of the page, which html is. */
const namedIn = (terms: readonly Term[], all: readonly Who[], element: string, root: string): Change[] => terms.flatMap((term, i) => {
  const before = terms[i - 1]
  if (before && isMark(before, ':') && isWord(term, PAGE_ROOT)) return all.includes('html') ? [{ from: before.from, to: term.to, text: root }] : []
  return !isMark(before, '.:') && all.some(who => isWord(term, CALLED[who])) ? [{ from: term.from, to: term.to, text: element }] : []
})

/** How a selector of the page is written inside the rule of that element: `&` for the element, and `& h1` for what stands in it. */
export interface Stands {
  /** For what it says of html, without its weight. */
  readonly html: string | undefined
  readonly body: readonly string[]
  readonly inside: readonly string[]
}
export function onThePage(selector: string, mark: string, wears: Wears): Stands {
  const elements = elementsOf(selector), last = elements.findLastIndex(isOfPage), spans = elements.map((one): Span => ({ from: one[0]!.from, to: one.at(-1)!.to })), isWhole = pieceIn(elements.at(-1)!) < 0
  // What it says of html in brackets finds the same element, by its mark, and weighs as much.
  const inner = (terms: readonly Term[], all: readonly Who[]) => [...deep(terms)].flatMap(term => (term.kind === 'call' ? namedIn(term.inside, all, `div:where(${mark})`, mark) : []))
  const between = (i: number) => selector.slice(spans[i]!.to, spans[i + 1]?.from ?? spans[i]!.to).replace(COMMENTS, '').trim()
  const own = (i: number, who: Who, element: string, root: string) => { const one = elements[i]!; return changed(selector, spans[i]!, [...inner(one, [who]), ...namedIn(one, [who], element, root), ...one.filter(term => isMark(term, '*')).map(term => ({ from: term.from, to: term.to, text: '' }))]) }
  const from = (i: number, at: number) => changed(selector, { from: at, to: selector.length }, inner(elements.slice(i).flat(), BOTH))

  const standing = OUTERMOST.filter(all => all.length <= elements.length && all.length > last && all.every((who, i) => canBe(elements[i]!, who, wears, i <= last) && /^>?$/.test(between(i)))
    // Right inside html stands body alone.
    && (all.at(-1) === 'body' || !between(0)))
  const written = (all: readonly Who[]) => `&${all.map((who, i) => own(i, who, ':not(html)', `[${PAGE_OF}]`)).join('')}${from(all.length, spans[all.length - 1]!.to)}`
  const isItself = (all: readonly Who[]) => isWhole && all.length === elements.length, bare = standing.some(all => isItself(all) && all.at(-1) === 'html') ? own(0, 'html', '', '') : undefined
  return {
    html: bare === undefined ? undefined : bare ? `&:where(${bare})` : '&',
    body: standing.filter(all => isItself(all) && all.at(-1) === 'body').map(written),
    inside: [...standing.filter(all => !isItself(all)).map(written), ...(last < 0 ? [`& ${from(0, spans[0]!.from)}`] : [])],
  }
}

/** For what is said of html and not of body. */
export const ofHtmlAlone = ({ html, body }: Stands): string | undefined => (body.length ? undefined : html)

/** Any number of classes weigh less than an id, and any number of elements less than a class. */
const ID = 1e6, CLASS = 1e3
export const weightOf = (terms: readonly Term[]): number => terms.reduce((sum, term, i) => {
  const isPiece = isMark(terms[i - 1], ':') && (isMark(terms[i - 2], ':') || isWord(term, PSEUDO_ELEMENT))
  switch (term.kind) {
    case 'hash': return sum + ID
    case 'block': return sum + CLASS
    case 'word': return sum + (isPiece || !isMark(terms[i - 1], '.:') ? 1 : CLASS)
    case 'call': return sum + (term.name === 'where' ? 0 : /^(?:is|not|has)$/.test(term.name) ? Math.max(...parted(term.inside, ',').map(weightOf)) : isPiece ? 1 : CLASS)
    default: return sum
  }
}, 0)

// -- What is said of them. --

const AS_AROUND = /^(?:inherit|unset|revert|revert-layer)$/i, NO_GROUND = /^(?:none|transparent|initial)$/i
/** Whether it takes back what is said of that elsewhere. Then what is around shows there. */
export function takesBack({ property, terms: [first, second] }: Declaration): boolean {
  const word = first?.kind === 'word' && !second ? first.text : ''
  return AS_AROUND.test(word) || (/^background(?:-color)?$/.test(property) && NO_GROUND.test(word))
}
/** The part of a font, or of its size, that is a share of the size around it. A line is one of its own. */
const shareIn = (terms: readonly Term[]) => [...deep(parted(terms, '/')[0] ?? [])].flatMap(term => (term.kind === 'number' && /^(?:%|r?em)$/.test(term.unit) ? [term] : []))
const isSize = (property: string): boolean => /^font(?:-size)?$/.test(property)
/** How an element places what stands right in it. In html that is body, and in the element that stands for both it would be all that body holds. */
export const PLACES = /^(?:display|grid(?:-.*)?|flex-(?:direction|wrap|flow)|(?:align|justify|place)-(?:items|content)|(?:row-|column-)?gap|columns?(?:-.*)?)$/

/** What is around html, or around body, in a drawing. In a site others are. */
export interface Around {
  /** How large its words are, where that is one size. */
  readonly size: number | undefined
  /** What shows of a property where nothing is said of it, or no more than in the layers below. */
  readonly shows: (property: string, mark: string, isBelow?: boolean) => Instead | undefined
}
/** What a rule says of html or of body, for the element that stands for them. */
export function saidOf(block: string, who: Who, { size, shows }: Around): string {
  let text = '', at = 0
  const change = ({ from, to }: Span, by: string) => { const before = block.slice(at, from); text += by ? before + by : before.trimEnd(); at = to }
  for (const one of declarations(block, 'attribute')) {
    const { to, property, value, terms, important, selectors } = one
    if (selectors.length) continue
    // What is said of html gives way to all that is said of body.
    const mark = important && who === 'body' ? ' !important' : '', back = takesBack(one) ? shows(property, mark, isWord(terms[0], /^revert-layer$/i)) : undefined
    if (back && !(who === 'html' && PLACES.test(property))) { change({ from: value.from, to }, `${back.value}${mark};${back.more}`); continue }
    if (takesBack(one) || (who === 'html' && PLACES.test(property))) { change(one, ''); continue }
    // In a drawing the screen does this and scrolls. Here the site scrolls, and an element that could would hold whatever sticks to the screen.
    if (/^overflow(?:-(?:x|y|inline|block))?$/.test(property)) for (const term of terms) if (isWord(term, /^(?:hidden|auto|scroll|overlay)$/i)) change(term, isWord(term, /^hidden$/i) ? 'clip' : 'visible')
    // A rem in the size of html itself is no share of that.
    if (size !== undefined && isSize(property)) for (const share of shareIn(terms)) if (share.unit !== 'rem' || who === 'html') change(share, `${plain(share.value * size / (share.unit === '%' ? 100 : 1))}px`)
    // An empty page is behind a ground without a colour in a drawing, or html, and here the site is.
    const behind = property === 'background' && colourIn(block.slice(value.from, value.to)) === undefined ? shows('background-color', mark) : undefined
    if (behind) change({ from: value.to, to }, ` ${behind.value}${mark};${behind.more}`)
    else if (who === 'html' && important) change({ from: value.to, to }, ';')
  }
  return text + block.slice(at)
}

/** What a rule says with `!important`, without that mark. */
export const pressedIn = (block: string): string => declarations(block, 'attribute').flatMap(({ from, value, important, selectors, within }) => (important && !selectors.length && !within.length ? [` ${block.slice(from, value.to)}; `] : [])).join('')

/** What a page says of the size of its words where a selector is such a one, the heaviest last. */
const sizesIn = (components: Components, isSuch: (selector: string) => boolean) => (components.has(PAGE) ? withNeeds([PAGE], components) : [...components.values()]).flatMap(({ css }) => declarations(css, 'sheet')).flatMap(({ property, selectors: [own = '', inner], terms, within }) => {
  const weights = isSize(property) && inner === undefined ? selectorsOf(own).filter(isSuch).map(one => weightOf(termsOf(one))) : []
  return weights.length ? [{ terms, isAlways: !within.length, weight: Math.max(...weights) }] : []
}).toSorted((a, b) => a.weight - b.weight)
/** How large `1rem` is in a drawing, or nothing where that is not one size on every screen. */
export function remIn(components: Components): number | undefined {
  const wears = wearsIn(components), isOfHtml = (selector: string) => { const [first = [], second] = elementsOf(selector); return !second && pieceIn(first) < 0 && canBe(first, 'html', wears, false) }
  const all = sizesIn(components, isOfHtml).map(({ terms, isAlways }) => {
    const [size] = parted(terms, '/')[0]!.filter(term => term.kind === 'number' && /^(?:px|%|r?em)$/.test(term.unit))
    return isAlways && size?.kind === 'number' ? size.value * (size.unit === 'px' ? 1 : size.unit === '%' ? USUAL / 100 : USUAL) : undefined
  })
  return all.length ? (all.includes(undefined) ? undefined : all.at(-1)) : USUAL
}
/** Whether the words of body are a share of the size of html. */
export function followsHtml(components: Components): boolean {
  const wears = wearsIn(components)
  return sizesIn(components, selector => onThePage(selector, '', wears).body.length > 0).some(({ terms }) => shareIn(terms).some(({ unit }) => unit !== 'rem'))
}
