// How much room words need. No font is at hand here, so this is a guess, and
// rather too much than too little: a syllable of Hangul fills its em, and Latin
// letters take more than half of one.
import type { Span } from '../expression.ts'
import type { Style } from './styles.ts'

/** From here on a sheet has two columns, in px. */
export const TURN = 900
/** How wide a telephone is, and a desk. */
export const PHONE = 390
const DESK = 1440

/** A width of the screen, and how far what grows has come there on its way, from 0 to 1. */
export interface Screen { readonly width: number; readonly grown: number }
/** The narrowest screen, the first with two columns, and the widest. */
export type Screens = readonly [phone: Screen, turn: Screen, desk: Screen]
export function screensOf({ narrow, wide }: Span): Screens {
  const at = (width: number): Screen => ({ width, grown: Math.min(1, Math.max(0, (width - narrow) / (wide - narrow))) })
  return [at(Math.min(PHONE, narrow)), at(TURN), at(Math.min(DESK, Math.max(TURN, wide)))]
}
export const lengthAt = ({ narrow, wide }: Span, { grown }: Screen): number => narrow + (wide - narrow) * grown

/** So many px for words, on this screen. */
export interface Room { readonly screen: Screen; readonly wide: number }
export type Rooms = readonly [phone: Room, turn: Room, desk: Room]
export const roomsOf = ([phone, turn, desk]: Screens, wideAt: (screen: Screen, i: 0 | 1 | 2) => number): Rooms =>
  [{ screen: phone, wide: wideAt(phone, 0) }, { screen: turn, wide: wideAt(turn, 1) }, { screen: desk, wide: wideAt(desk, 2) }]

/** How tall something is on each of them, in px. */
export type Tall = readonly [phone: number, turn: number, desk: number]
export const NONE: Tall = [0, 0, 0]
export const added = (...all: readonly Tall[]): Tall => all.reduce<Tall>(([a, b, c], [x, y, z]) => [a + x, b + y, c + z], NONE)
/** Things below each other, so far apart. */
export const piled = (things: readonly Tall[], apart: Tall): Tall => added(...things.flatMap((t, i) => (i ? [apart, t] : [t])))

export const HANGUL = /[\u3131-\u318e\uac00-\ud7a3]/
const FULL = /[\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7ff\uf900-\ufaff\uff00-\uff60]/, SLIM = /[\s.,:;'|!()ijl]/, BROAD = /[mMW@%]/, CAPITAL = /[A-Z0-9&w]/
/** What each of those takes in a usual face, and each other letter, in em. */
const TAKES = { full: 1, even: 0.62, slim: 0.34, broad: 0.92, capital: 0.7, other: 0.58 }
/** So many times that in the widest of 19 faces that were measured: Dongle for Hangul, and Black Han Sans for Latin letters. */
const WIDEST = { full: 1.24, latin: 1.4 }, USUAL: typeof WIDEST = { full: 1, latin: 1 }
type Letters = Pick<Style, 'even' | 'spread'>
const emsOf = (text: string, { even, spread }: Letters, by = USUAL): number =>
  [...text].reduce((sum, c) => sum + spread + (FULL.test(c) ? TAKES.full * by.full : even ? TAKES.even : by.latin * (SLIM.test(c) ? TAKES.slim : BROAD.test(c) ? TAKES.broad : CAPITAL.test(c) ? TAKES.capital : TAKES.other)), 0)

const wordsIn = (text: string) => text.trim().split(/\s+/)
const emsAt = (style: Style, { screen, wide }: Room) => wide / lengthAt(style.span, screen)
/** Whether none of the words is wider than the room, whatever their face is. */
export const holds = (text: string, style: Style, room: Room): boolean => wordsIn(text).every(word => emsOf(word, style, WIDEST) <= emsAt(style, room))
export function linesIn(text: string, style: Style, room: Room): number {
  const wide = emsAt(style, room)
  let lines = 1, at = 0
  for (const word of wordsIn(text)) {
    const long = emsOf(word, style)
    if (at && at + TAKES.slim + long > wide) { lines++; at = 0 }
    at += (at ? TAKES.slim : 0) + long
    if (at > wide) { lines += Math.ceil(at / wide) - 1; at = wide }
  }
  return lines
}
/** A browser makes lines equally long only where they are few. */
export const BALANCED = 5
/** The classes of words that have more lines than that, on a telephone and on a desk. */
export const longIn = (text: string, style: Style, [phone, , desk]: Rooms): string[] =>
  [...(linesIn(text, style, phone) > BALANCED ? ['long'] : []), ...(linesIn(text, style, desk) > BALANCED ? ['long-wide'] : [])]
export const tallIn = (text: string, style: Style, room: Room): number => linesIn(text, style, room) * lengthAt(style.span, room.screen) * style.leading
export const tallOf = (text: string, style: Style, [phone, turn, desk]: Rooms): Tall => [tallIn(text, style, phone), tallIn(text, style, turn), tallIn(text, style, desk)]
/** One line of it. */
export const lineOn = ({ span, leading }: Style, [phone, turn, desk]: Screens): Tall => [lengthAt(span, phone) * leading, lengthAt(span, turn) * leading, lengthAt(span, desk) * leading]

/** The widest piece of a name, which can go on in a new line after each dot and hyphen, in px. */
export const widestPiece = (names: readonly string[], style: Style, screen: Screen): number =>
  Math.ceil(Math.max(0, ...names.flatMap(name => name.split(/(?<=[.-])/)).map(piece => emsOf(piece, style, WIDEST))) * lengthAt(style.span, screen))
