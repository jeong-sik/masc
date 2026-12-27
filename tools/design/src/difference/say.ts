// Words for elements and numbers, as the outline of a drawing has them.
import type { Placed } from '../eyes/nodes.ts'
import { pageIn } from '../page-name.ts'
import type { Thing } from './laid.ts'

/** Some letters, such as an emoji, are two units long. A piece of a text begins and ends with whole ones. */
export const piece = (text: string, from: number, to: number): string => text.slice(from, to).replace(/^[\udc00-\udfff]|[\ud800-\udbff]$/g, '')
export const cut = (text: string, most: number): string => (text.length > most ? `${piece(text, 0, most).trimEnd()}…` : text)
export const quoted = (text: string, most: number): string => `"${cut(text, most)}"`

/** A length, without digits that nobody sees. */
export const px = (n: number): string => String(Math.abs(n) < 10 ? Math.round(n * 10) / 10 : Math.round(n))
export const sized = (w: number, h: number): string => `${px(w)}x${px(h)}px`
export const listed = (all: readonly string[]): string => (all.length < 2 ? all.join('') : `${all.slice(0, -1).join(', ')} and ${all.at(-1)!}`)
/** "26 → 28px", with the unit once. */
export const step = (was: number, is: number, unit = 'px'): string => `${px(was)} → ${px(is)}${unit}`

/** From the least to the most: "6 to 123px", or "up to 123px". */
export function between(all: readonly number[], unit = 'px'): string {
  const sizes = all.map(Math.abs), least = px(Math.min(...sizes)), most = `${px(Math.max(...sizes))}${unit}`
  if (`${least}${unit}` === most) return most
  return least === '0' ? `up to ${most}` : `${least} to ${most}`
}

/** "10px further right and 4px lower" */
export const further = (right: number, down: number): string => listed([
  ...(right ? [`${px(Math.abs(right))}px further ${right > 0 ? 'right' : 'left'}`] : []),
  ...(down ? [`${px(Math.abs(down))}px ${down > 0 ? 'lower' : 'higher'}`] : []),
])

const IN_RGB = /rgb\((\d+), (\d+), (\d+)\)/g, LENGTH = /-?[\d.]+(?=px)/g
const hex = (...rgb: readonly string[]) => `#${rgb.map(v => Number(v).toString(16).padStart(2, '0')).join('')}`
/** A value of a style with colours as they are told, and without digits that nobody sees. */
export const plain = (value: string): string => value.replace(IN_RGB, (_, r: string, g: string, b: string) => hex(r, g, b)).replace(LENGTH, n => px(Number(n)))

/** So many letters stay beside what differs. A longer word than the second would take its place in the line. */
const FEW = 8, WORD = 24
/** Two texts without what is the same at both ends, but for a few letters. A number is not cut there: the rest of it would be another one. */
export function pieces(was: string, is: string): readonly [was: string, is: string] {
  const most = Math.min(was.length, is.length)
  let start = 0, end = 0
  while (start < most && was[start] === is[start]) start++
  while (end < most - start && was.at(-1 - end) === is.at(-1 - end)) end++
  const other = (text: string) => {
    let from = start > FEW + 2 ? start - FEW : 0, to = end > FEW + 2 ? text.length - end + FEW : text.length
    const begins = text.lastIndexOf(' ', from) + 1, space = text.indexOf(' ', to), ends = space < 0 ? text.length : space
    if (from - begins < WORD) from = begins
    if (ends - to < WORD) to = ends
    return `${from ? '…' : ''}${piece(text, from, to)}${to < text.length ? '…' : ''}`
  }
  return [other(was), other(is)]
}

/** Two values: both whole when neither is longer than that, and else what `pieces` leaves of them. */
export const compared = (was: string, is: string, most: number): readonly [was: string, is: string] => (Math.max(was.length, is.length) > most ? pieces(was, is) : [was, is])

const FEW_WORDS = 20
/** An element with what helps to find it: `e4 h1 "느린빵"`. One that is gone has its mark from before. */
export function called({ mark, is, was }: Thing): string {
  if (mark === 'body' || mark === 'html') return 'the page'
  const n: Placed | undefined = is?.node ?? was?.node, words = n?.reads || n?.shows, said = words ? ` ${quoted(words, FEW_WORDS)}` : ''
  return is ? `${mark} ${is.tag}${said}` : `${was!.tag}${said} (${was!.mark} before)`
}

const MOST_MARKS = 6
/** Elements in a row are told by the first and the last of them: "e8 to e11, e15 and 4 more". No row goes on from one page into the next. */
export function marks(all: readonly string[], order: ReadonlyMap<string, number>): string {
  const runs: string[][] = []
  for (const mark of all) {
    const run = runs.at(-1), last = run?.at(-1)
    if (run && last !== undefined && order.get(mark) === order.get(last)! + 1 && pageIn(mark) === pageIn(last)) run.push(mark); else runs.push([mark])
  }
  const told = runs.flatMap(run => (run.length > 2 ? [{ text: `${run[0]!} to ${run.at(-1)!}`, many: run.length }] : run.map(text => ({ text, many: 1 }))))
  const left = told.slice(MOST_MARKS).reduce((sum, { many }) => sum + many, 0)
  return left > 1 ? `${told.slice(0, MOST_MARKS).map(t => t.text).join(', ')} and ${left} more` : listed(told.map(t => t.text))
}
