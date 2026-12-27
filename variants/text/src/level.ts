// How tall the letters of a face are for the size they are set in, and how
// high they stand. 100px of one face can be half again as tall as 100px of
// another, and sit a third of an em lower. A sheet's faces are levelled: the
// same number gives letters of the same height, in the middle of their line.
// So a design keeps its sizes when it takes the letters of another one, and
// when its font comes late or not at all.
import { type Font, reach } from './sfnt.ts'

/** In em. */
export interface Level {
  /** The height of usual Hangul syllables, on average; 0 where the face has no Hangul. */
  readonly hangul: number
  /** The height of a capital. */
  readonly capital: number
  /** From the baseline to the middle of its letters. */
  readonly middle: number
}

// The syllables that Korean text is mostly made of. In many display faces a
// syllable with a final consonant hangs lower than the others, so what a line
// looks like is the average of the usual ones, not of the full ones.
export const SYLLABLES = '이다는에을가의고하지은한로사를기도서리그어자아시나대인일들정수부있과제만스상해보', CAPITAL = 'H'

/** The heights that sizes are written for: the middle of ten Korean text faces, such as Noto, Plex and Gowun. */
const USUAL = { hangul: 0.86, capital: 0.73 }
/** The room that a line takes above and below the middle of its letters. */
const HALF_OF_A_LINE = 0.6

/** How a font is drawn to be level, as shares of the size and of the scaled size. */
export interface Levelled { readonly scale: number; readonly above: number; readonly below: number }

export function levelled({ hangul, capital, middle }: Level): Levelled {
  const scale = hangul ? USUAL.hangul / hangul : capital ? USUAL.capital / capital : 1
  // A browser scales the room above and below together with the letters.
  return { scale, above: HALF_OF_A_LINE / scale + middle, below: HALF_OF_A_LINE / scale - middle }
}

const mean = (list: readonly number[]) => (list.length ? list.reduce((a, b) => a + b, 0) / list.length : undefined)
const round = (n: number) => Math.round(n * 1000) / 1000

export function levelOf(font: Font): Level | undefined {
  const full = [...SYLLABLES].flatMap(c => { const r = reach(font, c); return r ? [r] : [] }), capital = reach(font, CAPITAL)
  const height = mean(full.map(([low, high]) => high - low)), middle = mean(full.map(([low, high]) => (low + high) / 2)) ?? (capital && (capital[0] + capital[1]) / 2)
  return middle === undefined ? undefined : { hangul: round(height ?? 0), capital: round(capital ? capital[1] - capital[0] : 0), middle: round(middle) }
}
