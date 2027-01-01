// What something is for whoever does not see the page: its name, and what can
// be done with it.
import type { LayoutBox } from '../eyes/layout.ts'
import { isField } from './fields.ts'
import type { Means } from './screen.ts'
import { isFree, isInline, isSized, isWords, type Kid } from './words.ts'

const isHushed = ({ attributes, style }: LayoutBox): boolean => attributes['aria-hidden'] === 'true' || style['visibility'] !== undefined
/** It is there for those who do not see the page, or for the page to know something. */
export const isUnseen = (box: LayoutBox): boolean => isFree(box) && ((box.at !== undefined && box.at.w <= 1 && box.at.h <= 1) || Number(box.style['opacity'] ?? 1) === 0 || box.style['visibility'] !== undefined)

const nameOf = ({ attributes, drawing }: LayoutBox): string | undefined => attributes['aria-label'] ?? (attributes['alt'] || undefined) ?? ((drawing && /<title[^>]*>([^<]*)</.exec(drawing)?.[1]) || undefined)
const tidy = (words: string): string => words.replace(/\s+/g, ' ').trim()
const readOut = (kids: readonly Kid[]): string => kids.map(kid => {
  if (isWords(kid)) return kid.text
  const words = isHushed(kid) ? '' : nameOf(kid) ?? readOut(kid.kids)
  return isInline(kid) && !isSized(kid) ? words : ` ${words} `
}).join('')
/** What a screen reader reads of some things, one after the other. */
export const aloud = (kids: readonly Kid[]): string => tidy(readOut(kids))
/** Those in it that have words, and are seen by nobody. */
const unseenIn = (kids: readonly Kid[]): readonly LayoutBox[] => kids.flatMap(kid => (isWords(kid) || isHushed(kid) ? [] : !isUnseen(kid) ? unseenIn(kid.kids) : aloud([kid]) ? [kid] : []))

const isPress = ({ tag, attributes }: LayoutBox): boolean => tag === 'button' || attributes['role'] === 'button' || (tag === 'input' && /^(submit|button|reset)$/.test(attributes['type'] ?? ''))
const linkOf = ({ tag, attributes }: LayoutBox): string | undefined => (tag === 'a' ? attributes['href'] : undefined)
/** Whether it is something that people press or fill in, and cannot here. */
export const isOff = (box: LayoutBox): boolean => box.attributes['disabled'] !== undefined && (isPress(box) || linkOf(box) !== undefined || isField(box))

/** `heard` are those that nobody sees whose words the name of this one says. */
export function meansOf(box: LayoutBox): { readonly means: Means; readonly heard: readonly LayoutBox[] } {
  const { tag, attributes, drawing, kids } = box, role = attributes['role'], level = role === 'heading' ? Number(attributes['aria-level'] ?? 2) : Number(/^h([1-6])$/.exec(tag)?.[1] ?? 0)
  const isButton = isPress(box), link = linkOf(box), isOne = isButton || link !== undefined || level > 0
  const own = nameOf(box), unseen = unseenIn(kids), isLine = kids.every(kid => isWords(kid) || isInline(kid) || isUnseen(kid)) && kids.some(kid => (isWords(kid) ? kid.text.trim() !== '' : !isUnseen(kid)))
  // What has a line of words for all to see and more for some is read as one.
  const label = own ?? (unseen.length && (isOne || isLine) ? aloud(kids) : undefined), share = Number(attributes['value']) / (Number(attributes['max'] ?? 1) || 1), isBar = tag === 'progress'
  // A press opens something by its title, so that is read by its name alone, as a button is.
  const isWhole = label !== undefined && !isButton && link === undefined && (own === undefined || role === 'img' || isBar || tag === 'summary')
  return {
    means: {
      ...(level ? { heading: level } : {}), ...(isButton ? { button: true } : {}), ...(link === undefined ? {} : { link }), ...(label ? { label } : {}), ...(isWhole ? { whole: true } : {}),
      ...(isBar && attributes['value'] !== undefined && Number.isFinite(share) ? { done: Math.min(1, Math.max(0, share)) } : {}),
      ...(attributes['aria-hidden'] === 'true' || attributes['alt'] === '' || (isSized({ tag }) && drawing && !label) ? { silent: true } : {}),
      ...(isOff(box) ? { disabled: true } : {}),
    },
    heard: label !== undefined && (isOne || isWhole) ? unseen : [],
  }
}
