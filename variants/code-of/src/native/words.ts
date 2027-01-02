// How words are set, and what of an element stands in its lines.
import type { Hex } from '../colour.ts'
import type { Area, LayoutBox, Style, Words as Said } from '../eyes/layout.ts'
import { tenth } from './areas.ts'
import { type End, leadOf, type Node, type Placed, type Run, type Type } from './screen.ts'
import { colourOf, edgeWidths, listed, type Miss, px } from './styles.ts'

export type Kid = LayoutBox | Said
export const isWords = (kid: Kid): kid is Said => 'text' in kid
export const displayOf = (box: LayoutBox): string => box.style['display'] ?? 'block'
export const isFree = ({ style }: LayoutBox): boolean => /^(absolute|fixed)$/.test(style['position'] ?? '')
/** Which element it is, and what its author called it. */
export function knownBy({ mark, attributes }: LayoutBox): Pick<Placed, 'mark' | 'called'> {
  const called = attributes['id'] ?? attributes['class']?.trim().split(/\s+/)[0]
  return { ...(mark === undefined ? {} : { mark }), ...(called ? { called } : {}) }
}

/** They have a size of their own, also in a line of words. */
const SIZED = /^(img|svg|video|audio|canvas|iframe|object|embed|input|button|select|textarea|progress|meter)$/
export const isSized = ({ tag }: Pick<LayoutBox, 'tag'>): boolean => SIZED.test(tag)
const spaceIn = (style: Style): number => ['padding-left', 'padding-right', 'margin-left', 'margin-right'].reduce((sum, p) => sum + Math.abs(px(style[p])), 0)
/** It stands in a line as one thing, and not as words of that line: a picture, a button, or a word with a frame around it. Words that go on in the next line do not stop for such a frame. */
export function isWhole(box: LayoutBox, goesOn: boolean): boolean {
  const { style, at } = box, edges = edgeWidths(style)
  if (isSized(box)) return true
  if (goesOn && box.kids.length && box.kids.every(isInline)) return false
  if (/^inline-/.test(displayOf(box))) return true
  return at !== undefined && displayOf(box) === 'inline' && (spaceIn(style) > 0 || edges.top + edges.left > 0 || Number(style['opacity'] ?? 1) < 1)
}
/** A frame around words in a line is as high as their letters and what it keeps free around them. It takes no more of the line than the words alone. */
export function framed(node: Node, box: LayoutBox): Node {
  if (node.is !== 'words' || !box.at || isSized(box) || displayOf(box) !== 'inline') return node
  const { pad, apart, runs } = node, high = box.at.h - pad.top - pad.bottom, beside = (leadOf(runs) - high) / 2
  return { ...node, runs: runs.map(run => ({ ...run, type: { ...run.type, lead: high } })), apart: { ...apart, top: tenth(beside - pad.top), bottom: tenth(beside - pad.bottom) } }
}
/** It has its place in a line of words, and none of its own above or below others. */
export const isInline = (kid: LayoutBox | Said): boolean => isWords(kid) || /^(inline|contents|ruby)/.test(displayOf(kid)) || (isSized(kid) && displayOf(kid) === 'inline')

const familiesOf = (style: Style): string[] => listed(style['font-family'] ?? '').map(name => name.replace(/^["']|["']$/g, ''))
/** The first colour of what shows through letters that are cut out of it. */
const behind = (style: Style): Hex | undefined => (style['background-clip'] === 'text' ? /#[0-9a-f]{6}(?:[0-9a-f]{2})?/i.exec(style['background-image'] ?? '')?.[0] as Hex | undefined : undefined)
/** One of a colour that shows nothing is there for whoever points at the words. */
function linedOf(style: Style, ink: Hex): Type['lined'] {
  const line = style['text-decoration-line'] ?? '', is = line.includes('underline') ? 'under' : line.includes('line-through') ? 'through' : undefined, said = style['text-decoration-color'], own = colourOf(said)
  return !is || (said !== undefined && !own) ? undefined : { is, ...(own && own !== ink ? { ink: own } : {}) }
}
/** What every toolkit draws in its own way. */
const LINE = ['text-underline-offset', 'text-decoration-thickness', 'text-decoration-style']
/** `tall` is how far its lines are apart where no style says it. */
export function typeOf(style: Style, tall: number | undefined): Type {
  const size = px(style['font-size']), lead = style['line-height'], ink = behind(style) ?? colourOf(style['-webkit-text-fill-color']) ?? colourOf(style['color']) ?? '#00000000'
  return {
    families: familiesOf(style), size, weight: Number(style['font-weight'] ?? 400), italic: /italic|oblique/.test(style['font-style'] ?? ''),
    stretch: px(style['font-stretch'] ?? '100%') / 100, lead: lead === undefined || lead === 'normal' ? tall ?? size * 1.2 : px(lead), tracking: px(style['letter-spacing']), ink,
    lined: linedOf(style, ink), even: /tabular-nums/.test(style['font-variant-numeric'] ?? '') || /"tnum"/.test(style['font-feature-settings'] ?? ''),
  }
}
export function alignOf(style: Style): End {
  const is = (style['text-align'] ?? 'start').replace('-webkit-', '')
  return is === 'center' ? 'center' : is === 'end' || is === (style['direction'] === 'rtl' ? 'left' : 'right') ? 'end' : 'start'
}

const cased = (text: string, how: string | undefined): string =>
  (how === 'uppercase' ? text.toUpperCase() : how === 'lowercase' ? text.toLowerCase() : how === 'capitalize' ? text.replace(/(^|[\s"'(])(\p{L})/gu, (_, before: string, letter: string) => before + letter.toUpperCase()) : text)

/** Spaces that no reader takes for one between two words, by their share of the size of the letters. */
const SPACES: readonly (readonly [least: number, space: string])[] = [[0.9, '\u2003'], [0.42, '\u2002'], [0.29, '\u2004'], [0.22, '\u2005'], [0.1, '\u2009']]
/** No toolkit keeps room free inside a text, and each has these. */
const spaceOf = (room: number, size: number): string => SPACES.find(([least]) => room >= least * size)?.[1] ?? ''

/** A piece of a line: words, with where the first of several lines begins and the last one ends, or something that stands in it as a whole, so many px above the line of the others. */
export type Piece = { readonly run: Run; readonly at: Area | undefined; readonly rows: number; readonly from?: number | undefined; readonly to?: number | undefined } | { readonly whole: LayoutBox; readonly raised: number }
export interface Around { readonly style: Style; readonly link?: Pick<Run, 'to' | 'mark' | 'called'> | undefined; readonly ground?: Hex | undefined; readonly lined?: Type['lined']; readonly raised?: number }

/** How high a capital stands over the line, and half of a small letter, for letters of a size of 1. */
const CAPITAL = 0.7, HALF_SMALL = 0.25
/** As far above the line, or below it, as a browser sets it among words of this size. */
function raisedIn({ style, tag, at }: LayoutBox, around: Style, miss: Miss): number {
  const said = style['vertical-align'], size = px(around['font-size'])
  if (said === undefined) return 0
  if (said === 'super') return size / 3
  if (said === 'sub') return -size / 5
  if (/^-?[\d.]+px$/.test(said)) return px(said)
  if (said.endsWith('%')) return (px(said) / 100) * px(style['line-height'])
  // Its middle goes where that of the small letters is.
  if (said === 'middle') return size * HALF_SMALL - (isSized({ tag }) && tag !== 'button' ? at?.h ?? 0 : px(style['font-size']) * CAPITAL) / 2
  miss('words that stand off the line', `They are set to "${said}", and stand on the line as the others do.`)
  return 0
}

/** What stands in the lines of an element, one after the other, with the words of the elements inside it. */
export function piecesOf(kids: readonly (LayoutBox | Said)[], around: Around, goesOn: boolean, miss: Miss): Piece[] {
  return kids.flatMap((kid): readonly Piece[] => {
    if (isWords(kid)) {
      const type = typeOf(around.style, kid.tall), text = cased(kid.text, around.style['text-transform']), lined = type.lined ?? around.lined
      if (lined && LINE.some(property => around.style[property] !== undefined)) miss('the line of underlined words', 'It is as thick and as far from them as the toolkit draws it.', 'approximated')
      return [{ run: { text, type: { ...type, lined }, ...around.link, ...(around.ground ? { ground: around.ground } : {}), ...(around.raised ? { raised: Math.round(around.raised * 100) / 100 } : {}) }, at: kid.at, rows: kid.rows, from: kid.from, to: kid.to }]
    }
    if (isFree(kid)) return []
    const raised = (around.raised ?? 0) + raisedIn(kid, around.style, miss)
    if (isWhole(kid, goesOn)) return [{ whole: kid, raised }]
    if (kid.style['background-image'] !== undefined) miss('a ground behind words', 'A picture or a gradient lies behind a few words of a line, and nothing here draws it.')
    const lined = typeOf(kid.style, undefined).lined ?? around.lined
    const own = kid.style, size = px(own['font-size']), its = colourOf(own['background-color']), roomOf = (side: 'left' | 'right') => ({ out: px(own[`margin-${side}`]), pad: px(own[`padding-${side}`]) })
    const space = (room: number, ground = around.ground): readonly Piece[] => { const text = spaceOf(room, size); return text ? [{ run: { text, type: typeOf(own, undefined), ...(ground ? { ground } : {}) }, at: undefined, rows: 1 }] : [] }
    /** From the outside to the inside. What it keeps free within its own colour has that too. */
    const beside = (side: 'left' | 'right'): readonly Piece[] => { const { out, pad } = roomOf(side); return its ? [...space(out), ...space(pad, its)] : space(out + pad) }
    if (spaceIn(own)) miss('room beside a few words', 'A space of about that width keeps it free.', 'approximated')
    const link = kid.tag === 'a' ? kid.attributes['href'] : undefined, isOff = link !== undefined && (kid.attributes['disabled'] !== undefined || own['pointer-events'] === 'none')
    if (isOff) miss('a link among words that is turned off', 'It is words alone there, and nobody hears that it is a link.', 'approximated')
    return [...beside('left'), ...piecesOf(kid.kids, { style: own, link: isOff ? undefined : link === undefined ? around.link : { to: link, ...knownBy(kid) }, ground: its ?? around.ground, lined, raised }, goesOn, miss), ...beside('right').toReversed()]
  })
}

const isOneLink = (a: Run, b: Run) => a.to === b.to && a.mark === b.mark
const alike = (a: Run, b: Run) => isOneLink(a, b) && a.ground === b.ground && a.raised === b.raised && JSON.stringify(a.type) === JSON.stringify(b.type)
/** Words as somebody reads them: without the spaces at the ends of a line, one space where two meet, and those that are set alike in one piece. */
export function tidied(runs: readonly Run[]): Run[] {
  const all: Run[] = []
  for (const run of runs) {
    const last = all.at(-1), before = last?.text.at(-1), text = before === undefined || before === ' ' || before === '\n' ? run.text.replace(/^ +/, '') : run.text
    if (last && text.startsWith('\n')) all[all.length - 1] = { ...last, text: last.text.replace(/ +$/, '') }
    if (!text) continue
    const end = all.at(-1)
    // A space or a break looks the same in any type, but for what is drawn along it or behind it. Beside a link it is none.
    if (end && (alike(end, run) || (!text.trim() && isOneLink(end, run) && !end.type.lined && !end.ground && !run.ground))) all[all.length - 1] = { ...end, text: end.text + text }
    else all.push({ ...run, text })
  }
  const last = all.at(-1)
  // Room that has a colour is seen at the end as well.
  if (last) all[all.length - 1] = { ...last, text: last.ground ? last.text.replace(/[ \n]+$/, '') : last.text.trimEnd() }
  return all.filter(({ text }) => text)
}
