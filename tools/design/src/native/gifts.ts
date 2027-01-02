// Which of the words of a page somebody gave to a part, and under which name.
// The page is put together once more with a sign around each of these. Nobody
// draws that one: its words go to where the drawn page has the same ones, and
// so come through all that a tree is made by.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import type { LayoutBox, Words } from '../eyes/layout.ts'
import { type Gift, MARK, type Signs } from '../expand.ts'
import { attributeOf, isElement, isText, nodesOf, pageOf } from '../tree.ts'
import { isField } from './fields.ts'
import { isWords } from './words.ts'

/** Words of a part, taken apart at what it was given. `gift` is undefined where nobody can tell. */
export interface Given { readonly gift: Gift | undefined; readonly words: Pieces }
export type Pieces = readonly (string | Given)[]

/** Unicode keeps these letters for programs, so no text has them. After the first comes one more, which says what was given. */
const OPENS = '\ufdd0', CLOSES = '\ufdd1', SIGN = /\ufdd0[^]|\ufdd1/gu, TOKENS = /\ufdd0([^])|\ufdd1|[^\ufdd0\ufdd1]+/gu
/** A plane of letters without a meaning, from its first one on. That of all is for what nobody can tell. */
const UNTOLD = 0xf0000, MOST = 0xfffd

/** Words without their signs. */
export const unsigned = (words: string): string => words.replace(SIGN, '')
const isSigned = (words: string): boolean => words.includes(OPENS)
export const wordsOf = (pieces: Pieces): string => pieces.map(piece => (typeof piece === 'string' ? piece : wordsOf(piece.words))).join('')

/** Keeps what every sign stands for. */
export function openGifts(): { readonly signs: Signs; readonly read: (words: string) => Pieces } {
  const gifts: Gift[] = [], known = new Map<string, number>()
  return {
    signs: (words, gift) => {
      const [, before = '', own = '', after = ''] = /^(\s*)([^]*?)(\s*)$/.exec(words) ?? [], key = `${gift.at} ${gift.is} ${gift.name}`, id = known.get(key) ?? gifts.length + 1
      if (!own) return words
      if (id === gifts.length + 1 && id <= MOST) { gifts.push(gift); known.set(key, id) }
      // More than a plane holds is signed without a name, and nothing is made of it.
      return `${before}${OPENS}${String.fromCodePoint(UNTOLD + (id <= MOST ? id : 0))}${own}${CLOSES}${after}`
    },
    read: words => {
      const whole: (string | Given)[] = [], open: { readonly gift: Gift | undefined; readonly words: (string | Given)[] }[] = []
      const put = (piece: string | Given) => (open.at(-1)?.words ?? whole).push(piece)
      for (const [token, sign] of words.matchAll(TOKENS)) {
        if (sign !== undefined) open.push({ gift: gifts[sign.codePointAt(0)! - UNTOLD - 1], words: [] })
        else if (token === CLOSES) { const last = open.pop(); if (last) put(last) }
        else put(token)
      }
      return whole
    },
  }
}
const untold = (words: string): string => (words.trim() ? `${OPENS}${String.fromCodePoint(UNTOLD)}${words}${CLOSES}` : words)

/** The words as they are drawn, with the signs that the same ones have in the text of the page. Spaces can differ. None where other words stand there. */
function signedAs(drawn: string, text: string): string | undefined {
  const letters = [...drawn], isSpace = (letter: string | undefined) => letter !== undefined && !letter.trim()
  let all = '', opens = '', i = 0
  for (const [token, sign] of text.matchAll(TOKENS)) {
    if (sign !== undefined) opens += token
    else if (token === CLOSES) { all += opens + token; opens = '' }
    else for (const letter of token) {
      if (isSpace(letter)) continue
      while (isSpace(letters[i])) all += letters[i++]
      if (letters[i++] !== letter) return undefined
      all += opens + letter
      opens = ''
    }
  }
  const rest = letters.slice(i).join('')
  return rest.trim() ? undefined : all + rest
}

const CONTROL = /^(input|select|textarea|button|style|script)$/
/** What a label says, without the controls in it, as in stateOf of controls.ts. */
const labelled = (label: Tree.Element): string => label.childNodes.map(node => (isText(node) ? node.value : isElement(node) && !CONTROL.test(node.tagName) ? labelled(node) : '')).join('')
/** What a control is called by the elements around it. */
function nameFrom(element: Tree.Element, all: readonly Tree.Element[]): string {
  const by = (attributeOf(element, 'aria-labelledby') ?? '').split(/\s+/).filter(Boolean).flatMap(id => all.filter(one => attributeOf(one, 'id') === id)), id = attributeOf(element, 'id')
  if (by.length) return by.map(labelled).join(' ')
  const around: Tree.Element[] = []
  for (let one = element.parentNode; one && isElement(one); one = one.parentNode) if (one.tagName === 'label') around.push(one)
  return attributeOf(element, 'aria-label') ?? [...around, ...(id === undefined ? [] : all.filter(one => one.tagName === 'label' && attributeOf(one, 'for') === id))].map(labelled).join(' ')
}

const SAID = ['aria-label', 'alt', 'placeholder'] as const
const textIn = (element: Tree.Element): string => [...nodesOf(element)].filter(isText).map(({ value }) => value).join('')
/** What a list offers, with its signs. The page also has those that nobody can choose. */
function offered(offers: readonly string[], element: Tree.Element | undefined): readonly string[] {
  const all = element ? [...nodesOf(element)].filter(isElement).filter(({ tagName }) => tagName === 'option').map(one => attributeOf(one, 'label') || textIn(one)) : []
  let from = 0
  return offers.map(drawn => {
    const at = all.findIndex((text, i) => i >= from && signedAs(drawn, text) !== undefined)
    if (at < 0) return untold(drawn)
    from = at + 1
    return signedAs(drawn, all[at]!)!
  })
}
/** Something in a drawing beside what it is called, and beside a class, which its styles know. */
const isRedrawn = (svg: Tree.Element): boolean => [...nodesOf(svg)].some(node => (isElement(node) ? node.attrs.some(({ name, value }) => isSigned(value) && !/^(class|id|role|aria-label)$/.test(name)) : isText(node) && isSigned(node.value)))
/** In a page with signs, the part of a bar that shows how far something is has this share of it. No page asks for that. */
export const SHARE = 0.381966
/** How far something is, as somebody gave it: `value` of a progress bar. */
export interface Counted { readonly value: string; readonly most: number }
export interface Signed { readonly layout: LayoutBox; /** By the marks of the bars. */ readonly counted: ReadonlyMap<string, Counted>; /** What a field has in it, by its mark, as somebody gave it. */ readonly kept: ReadonlyMap<string, string>; /** The marks of drawings that something was given to. */ readonly redrawn: ReadonlySet<string> }

const shared = (part: LayoutBox): LayoutBox => ({ ...part, ...(part.tag === '::-webkit-progress-value' ? { asked: { ...part.asked, width: `${SHARE * 100}%` } } : {}), kids: part.kids.map(kid => (isWords(kid) ? kid : shared(kid))) })
/** The boxes of the drawn page with the signs of the page that `html` is. */
export function signedIn(layout: LayoutBox, html: string): Signed {
  const elements = [...nodesOf(pageOf(html))].filter(isElement), counted = new Map<string, Counted>(), kept = new Map<string, string>(), redrawn = new Set<string>()
  /** Those that no box has yet, by their marks. */
  type Left = ReadonlyMap<string | undefined, Tree.Element[]>
  const elementOf = ({ mark, tag }: LayoutBox, left: Left): Tree.Element | undefined => {
    const all = (mark === undefined ? undefined : left.get(mark)) ?? [], at = all.findIndex(one => one.tagName === tag)
    // The outermost elements of a part have one mark, and follow each other here as they do there.
    return at < 0 ? undefined : all.splice(at, 1)[0]
  }
  const attributesOf = (box: LayoutBox, element: Tree.Element): LayoutBox['attributes'] => {
    const { attributes, tag, mark = '' } = box, value = attributeOf(element, 'value'), isPressed = tag === 'input' && /^(submit|button|reset)$/.test(attributes['type'] ?? '')
    if (value !== undefined && tag === 'progress') counted.set(mark, { value, most: Number(attributes['max'] ?? 1) || 1 })
    if (value !== undefined && isField(box) && !isPressed) kept.set(mark, value)
    const said = (name: string, drawn: string): string => {
      const text = name === 'aria-label' ? nameFrom(element, elements) : attributeOf(element, name) ?? ''
      return signedAs(drawn, text) ?? untold(drawn)
    }
    return Object.fromEntries(Object.entries(attributes).map(([name, drawn]) => [name, SAID.some(one => one === name) || (name === 'value' && isPressed) ? said(name, drawn) : drawn]))
  }
  const signed = (box: LayoutBox, left: Left): LayoutBox => {
    // What opens and closes has the same elements either way.
    const otherwise = box.otherwise && signed(box.otherwise, new Map([...left].map(([mark, all]) => [mark, [...all]])))
    const element = elementOf(box, left), words = box.kids.filter((kid): kid is Words => isWords(kid) && kid.text.trim() !== ''), texts = element?.childNodes.filter(isText).filter(({ value }) => unsigned(value).trim()) ?? []
    if (element && box.drawing !== undefined && box.mark !== undefined && isRedrawn(element)) redrawn.add(box.mark)
    // A list position, counter or attribute can produce any characters.
    // Without a literal declaration keep the words at this particular use.
    const beside = (kid: LayoutBox): LayoutBox => {
      if (!kid.tag.startsWith('::')) return signed(kid, left)
      if (kid.literalContent) return kid
      return { ...kid, kids: kid.kids.map(one => (isWords(one) ? { ...one, text: untold(one.text) } : one)) }
    }
    const textOf = (word: Words): string => { const at = words.indexOf(word), text = texts[at]; return at < 0 || box.mark === undefined ? word.text : (element && words.length === texts.length && text ? signedAs(word.text, text.value) : undefined) ?? untold(word.text) }
    const isGiven = box.tag === 'progress' && isSigned(element ? attributeOf(element, 'value') ?? '' : '')
    return { ...box, ...(element ? { attributes: attributesOf(box, element) } : {}), ...(box.offers ? { offers: offered(box.offers, element) } : {}), ...(otherwise ? { otherwise } : {}), kids: box.kids.map(kid => (isWords(kid) ? { ...kid, text: textOf(kid) } : isGiven ? shared(kid) : beside(kid))) }
  }
  return { layout: signed(layout, Map.groupBy(elements, one => attributeOf(one, MARK))), counted, kept, redrawn }
}
