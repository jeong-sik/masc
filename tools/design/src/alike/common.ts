// How much of what two drawings look like and say is the same, each thing on
// its own: the colours that they decide, their faces, the sizes of their
// letters, the shape of their boxes, and their words. Undefined where one of
// the two has nothing of it, or where what is remembered does not say it.
import { distance, fromHex, toRgb } from '../colour.ts'
import { PICTURES } from '../difference/edges.ts'
import { families } from '../faces.ts'
import type { Remembered } from '../remember.ts'
import { atMost, inParts, type Share } from '../share.ts'
import { SAME_COLOUR } from '../stray.ts'
import { isSeen, lettersIn, sizeOfText, styleOf, thingsIn } from './things.ts'

export type Measure = (one: Remembered, other: Remembered) => Share | undefined

/** So fine is a share told. */
const FINE = 1000
export const shareOf = (value: number): Share => inParts(value, FINE)

/** How much there is of each kind. */
type Tally = ReadonlyMap<string, number>
function tally(all: Iterable<readonly [kind: string, much: number]>): Tally {
  const found = new Map<string, number>()
  for (const [kind, much] of all) found.set(kind, (found.get(kind) ?? 0) + much)
  return found
}
const sum = (of: Tally): number => of.values().reduce((all, much) => all + much, 0)
/** What of both is the same, over all that there is of them. */
const inCommon = (one: Tally, other: Tally): number => (2 * one.entries().reduce((all, [kind, much]) => all + Math.min(much, other.get(kind) ?? 0), 0)) / (sum(one) + sum(other))
const inShares = (of: Tally): Tally => { const all = sum(of); return new Map(of.entries().map(([kind, much]) => [kind, much / all] as const)) }
/** The same, where both count for as much, however much there is of either. */
const evenly = (one: Tally, other: Tally): number => inCommon(inShares(one), inShares(other))

/** A design is made of these. How much of a drawing each covers no name says, so two that decide the same can still look different. */
const COLOURS = ['paper', 'ink', 'accent'] as const
export const colour: Measure = ({ names: one }, { names: other }) => {
  const same = COLOURS.flatMap(name => {
    const [a, b] = [one[name], other[name]].map(named => (named?.kind === 'colour' ? fromHex(named.is) : undefined))
    return a && b ? [distance(toRgb(a), toRgb(b)) < SAME_COLOUR] : []
  })
  return same.length ? [same.filter(Boolean).length, same.length] : undefined
}

const titleOf = (drawing: Remembered) => thingsIn(drawing).title?.letters
/** A family can have more names than one, and the table knows it by each of them. */
const faceOf = (family: string): string => families.get(family.toLowerCase())?.family ?? family
/** Sans serif, serif and so on: by the table, and for any other face by what stands in for it at the end of its list. */
const kindOf = (family: string, list = family): string => families.get(family.toLowerCase())?.category ?? list.slice(list.lastIndexOf(',') + 1).trim().replace('-', ' ')
/** All that is written on the page, by the face that its style names, and by the kind of that face. */
const facesOf = (drawing: Remembered): Tally => tally(lettersIn(drawing).map(({ node, letters }) => [faceOf(node.family), letters]))
const kindsOf = (drawing: Remembered): Tally => tally(lettersIn(drawing).map(({ node, letters }) => [kindOf(node.family, styleOf(drawing, node.mark)['font-family']), letters]))
/**
 * The letters that are in one face. None are where the largest of the two are not. Two faces of one kind can look alike in
 * a text, and their names do not say whether they do. Nothing is told where it depends on that.
 */
export const type = (from: Share): Measure => (one, other) => {
  const [a, b] = [titleOf(one), titleOf(other)]
  if (!a || !b) return undefined
  if (faceOf(a.family) !== faceOf(b.family)) return shareOf(0)
  const inOneFace = shareOf(evenly(facesOf(one), facesOf(other))), inOneKind = shareOf(evenly(kindsOf(one), kindsOf(other)))
  return atMost(from, inOneFace) === atMost(from, inOneKind) ? inOneFace : undefined
}
/** The smaller size over the larger, of the largest letters or of the text, where that is less. */
export const scale: Measure = (one, other) => {
  const [a, b, text, others] = [titleOf(one)?.size, titleOf(other)?.size, sizeOfText(one), sizeOfText(other)]
  return a && b && text && others ? shareOf(Math.min(a / b, b / a, text / others, others / text)) : undefined
}

/** Corners as somebody tells them apart, by their radius in px. */
const cornerOf = (radius: number, least: number): string => (radius <= 0 ? 'square' : radius >= least / 2 - 1 ? 'round' : radius <= 6 ? 'small' : radius <= 14 ? 'middle' : 'large')
/** In px². What is smaller is a dot. */
const SEEN = 200
/** The boxes of the page, by their corners and by whether they have a line and a shadow. */
function boxesOf(drawing: Remembered): Tally {
  return tally(drawing.nodes.flatMap(({ mark, tag, w, h, fill, behind }) => {
    const style = styleOf(drawing, mark), least = Math.min(w, h)
    // What is not the same on all sides or corners is kept for each.
    const of = (name: string) => Object.entries(style).flatMap(([property, value]) => (property === name || property.startsWith(`${name}-`) ? [value] : []))
    const line = of('border').some(isSeen), shadow = 'box-shadow' in style
    if (PICTURES.has(tag) || style['display'] === 'inline' || !(fill || behind || line || shadow) || w * h <= SEEN) return []
    const radius = Math.max(0, ...of('radius').map(value => (value.includes('%') ? (parseFloat(value) / 100) * least : parseFloat(value))))
    return [[`${cornerOf(radius, least)}${line ? ' line' : ''}${shadow ? ' shadow' : ''}`, 1] as const]
  }))
}
export const shape: Measure = (one, other) => { const [a, b] = [boxesOf(one), boxesOf(other)]; return a.size && b.size ? shareOf(evenly(a, b)) : a.size || b.size ? shareOf(0) : undefined }

/** The words of the whole page, each by its letters. */
const wordsOf = ({ worn: { text } }: Remembered): Tally => tally((text.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []).map(word => [word, word.length]))
export const content: Measure = (one, other) => { const [a, b] = [wordsOf(one), wordsOf(other)]; return a.size && b.size ? shareOf(inCommon(a, b)) : undefined }
