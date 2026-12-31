// Where the values of a page stand: in its style sheets, in the style of one
// element, and in the paint of a drawing.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { wearerOf } from '../carry/styles.ts'
import { type Declaration, declarations, type Span, termsOf } from '../syntax.ts'
import { attributeOf, isElement, isPlain, nodesOf } from '../tree.ts'
import { decides, namesIn, refersTo, type Slot } from './decides.ts'

/** One text of CSS in a page, and how it is written back there. */
export interface Region {
  /** `page` is the style of the page itself, and `style` the one of an element in it. */
  readonly kind: 'sheet' | 'page' | 'style' | 'paint'
  readonly at: Span
  readonly text: string
  readonly declarations: readonly Declaration[]
  /** Whether a declaration in it is of a foundation that went out from here, and that is for the whole page. */
  isOurs(declaration: Declaration): boolean
  written(text: string): string
}

/** One value that a foundation could hold. */
export interface Place extends Slot, Span {
  readonly region: Region
  readonly declaration: Declaration
  readonly text: string
  /** The custom property that is its whole value. */
  readonly refers: string | undefined
  /** Every custom property that it is made of. */
  readonly names: readonly string[]
}

/** One declaration that styles elements. It is known by its place in the list. */
export interface Statement {
  readonly region: Region
  readonly declaration: Declaration
  /** All properties that it decides. A custom property decides itself. */
  readonly covers: readonly string[]
  readonly places: readonly Place[]
}

/** Whether it is a line of a foundation that went out from here. */
export const isOurs = ({ region, declaration }: Statement): boolean => region.isOurs(declaration)
/** The rule that it stands in, with the conditions around that. */
export const ruleOf = ({ declaration: { selectors, within } }: Statement): string => [...within, ...selectors].join(' ') || 'the style of an element'

/** Attributes that paint a drawing. Sizes in a drawing are in its own measure and stay there. */
const PAINT = new Set(['fill', 'stroke', 'color', 'stop-color', 'flood-color', 'lighting-color'])
const escaped = (text: string) => text.replaceAll('&', '&amp;').replaceAll('"', '&quot;')

export function regionsOf(page: Tree.Document, source: string): Region[] {
  // An element that a browser opens once more, such as a bold one around two paragraphs, is written once.
  const found = new Map<number, Region>(), alone = new Set([...nodesOf(page)].flatMap(n => (isElement(n) ? attributeOf(n, 'data-wear') ?? [] : [])))
  /** The foundation.css of a release is for the page, or for the elements in it that wear it alone. */
  const isWorn = ({ selectors: [selector = ''] }: Declaration) => { const name = /\[data-wear="([^"]*)"\]$/.exec(selector)?.[1]; return name !== undefined && !alone.has(name) && selector === wearerOf({ name }) }
  for (const node of nodesOf(page)) {
    if (!isElement(node)) continue
    const at = node.sourceCodeLocation, plain = isPlain(node)
    if (node.tagName === 'style' && at?.startTag && at.endTag) {
      const place = { from: at.startTag.endOffset, to: at.endTag.startOffset }, text = source.slice(place.from, place.to), media = attributeOf(node, 'media')
      // In a drawing the text of a style is markup, and could hold escaped letters.
      if (plain || !/[&<]/.test(text)) found.set(place.from, { kind: 'sheet', at: place, text, isOurs: attributeOf(node, 'data-from') === 'foundation' ? () => true : isWorn, declarations: declarations(text, 'sheet').map(d => (media ? { ...d, within: [`@media ${media}`, ...d.within] } : d)), written: t => t })
    }
    for (const { name, value } of node.attrs) {
      const span = at?.attrs?.[name], paint = !plain && PAINT.has(name)
      if (!span || !value || !(name === 'style' || paint)) continue
      const all = { from: 0, to: value.length }
      found.set(span.startOffset, {
        kind: paint ? 'paint' : plain && /^(?:html|body)$/.test(node.tagName) ? 'page' : 'style', isOurs: () => false, at: { from: span.startOffset, to: span.endOffset }, text: value, written: text => `${name}="${escaped(text)}"`,
        declarations: paint ? [{ ...all, property: name, value: all, terms: termsOf(value), important: false, selectors: [], within: [] }] : declarations(value, 'attribute'),
      })
    }
  }
  return [...found.values()].sort((a, b) => a.at.from - b.at.from)
}

/** Custom properties whose names begin so are for the style sheet itself. */
export const PRIVATE = '--_'

/** Rules that hold no styles of an element. */
const APART = /^@(?:-webkit-|-moz-)?(?:font-face|page|property|counter-style|font-feature-values|font-palette-values|keyframes|color-profile|position-try|view-transition)\b/i
export const isApart = ({ within }: Declaration): boolean => within.some(w => APART.test(w))

export function statementsOf(regions: readonly Region[]): Statement[] {
  return regions.flatMap(region => region.declarations.flatMap((declaration): Statement[] => {
    if (isApart(declaration)) return []
    const { property } = declaration, said = property.startsWith('--') ? { covers: [property], slots: [] } : decides(declaration)
    if (!said) return []
    const places = said.slots.map((slot): Place => {
      const [first] = slot.terms, { from } = first, { to } = slot.terms.at(-1) ?? first
      return { ...slot, region, declaration, from, to, text: region.text.slice(from, to), refers: slot.terms.length === 1 ? refersTo(first) : undefined, names: namesIn(slot.terms) }
    })
    return [{ region, declaration, covers: said.covers, places }]
  }))
}

export interface Edit extends Span { readonly text: string }

/** A text with these stretches of it written anew. None of them lies across another. */
export function spliced(text: string, edits: readonly Edit[]): string {
  let at = 0
  const all = edits.toSorted((a, b) => a.from - b.from || a.to - b.to).map(edit => { const before = text.slice(at, edit.from); at = edit.to; return before + edit.text })
  return all.join('') + text.slice(at)
}
/** What changes in a region, as one edit of the page. */
export const inPage = (region: Region, edits: readonly Edit[]): Edit => ({ ...region.at, text: region.written(spliced(region.text, edits)) })
