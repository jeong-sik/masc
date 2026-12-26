/** The strip over the window: a letter for each question that waits, and a flame for each Keeper. */

import type { LanesScene, SceneAsk, SceneKeeper } from '../scene'
import type { Rect } from './window'
import type { Pile } from '../kit/pile'
import type { Measure } from '../kit/words'
import { FACE } from './fonts'

export interface Letter extends Rect {
  readonly ask: SceneAsk
  /** Folded letters show who wrote them and no words. */
  readonly open: boolean
}

export interface Flame { readonly keeper: string; /** Null when nobody knows. */ readonly burns: boolean | null; readonly x: number; readonly y: number }

export interface Strip {
  readonly letters: readonly Letter[]
  /** Letters that have no room at all. */
  readonly more: Pile | null
  readonly flames: readonly Flame[]
  readonly flamePitch: { readonly x: number; readonly y: number }
}

export const LETTER = { top: 12, height: 62, font: `700 17px ${FACE.korean}`, face: 74, seal: 78 } as const
const GAP = 12
const FOLDED = 64
const NARROWEST = 300
/** So many letters are open where each keeps `NARROWEST`. */
const OPEN = 3

export const askText = (ask: SceneAsk): string => ask.questionCount > 1 ? `${ask.text} (질문 ${ask.questionCount}개)` : ask.text

/** The width of a letter on two lines, and on one when it is short. */
function need(ask: SceneAsk, measure: Measure): { readonly least: number; readonly wish: number } {
  const line = measure(askText(ask), LETTER.font), around = LETTER.face + LETTER.seal
  const least = around + Math.min(line + 14, Math.max(150, Math.min(640, line * 0.58 + 36)))
  return { least, wish: line <= 380 ? around + Math.max(150, line + 14) : least }
}

function lettersIn(asks: readonly SceneAsk[], room: number, x0: number, measure: Measure): Pick<Strip, 'letters' | 'more'> {
  const needs = asks.map((ask) => need(ask, measure)), sum = (list: readonly number[]) => list.reduce((a, b) => a + b, 0)
  const folded = (count: number) => count * (FOLDED + 6)
  let open = 0, width = 0
  while (open < asks.length) {
    const next = width + (needs[open]?.least ?? 0) + (open > 0 ? GAP : 0), others = Math.min(3, asks.length - open - 1)
    const squeezed = (room - folded(others) - open * GAP) / (open + 1)
    if (open > 0 && next + folded(others) > room && !(open < OPEN && squeezed >= NARROWEST)) break
    width = next
    open++
  }
  const left = room - folded(Math.min(3, asks.length - open))
  const shown = needs.slice(0, open), spare = left - (open - 1) * GAP - sum(shown.map((n) => n.least)), more = sum(shown.map((n) => n.wish - n.least))
  // Only long letters give room away: a short one would lose half its words.
  const gives = (least: number) => Math.max(0, least - NARROWEST), given = Math.min(1, -spare / Math.max(1, sum(shown.map((n) => gives(n.least)))))
  const widthOf = ({ least, wish }: { readonly least: number; readonly wish: number }) => Math.min(left, spare < 0 ? least - gives(least) * given : least + (wish - least) * Math.min(1, spare / Math.max(1, more)))
  const letters: Letter[] = []
  let x = x0
  for (const [i, ask] of asks.entries()) {
    const own = shown[i]
    if (own !== undefined) {
      const w = widthOf(own)
      letters.push({ ask, open: true, x, y: LETTER.top, w, h: LETTER.height })
      x += w + GAP
    } else if (x + FOLDED * (i === asks.length - 1 ? 1 : 2) <= x0 + room) {
      letters.push({ ask, open: false, x, y: LETTER.top, w: FOLDED, h: LETTER.height })
      x += FOLDED + 6
    } else return { letters, more: { asks: asks.slice(i).map((a) => a.id), x: x + 2, y: LETTER.top + 6, w: 56, h: LETTER.height - 12 } }
  }
  return { letters, more: null }
}

/** Candles that have the whole room between them stand no further apart than this. */
const WIDEST_PITCH = 26
/** Their room is the same whatever is asked: a question that comes or goes moves nobody. */
const flameRoom = (width: number) => Math.min(330, Math.max(190, width * 0.19))

/** As many lines as leave each candle the largest place. */
function flamesIn(keepers: readonly SceneKeeper[], right: number, room: number): Pick<Strip, 'flames' | 'flamePitch'> {
  const pitchOf = (lines: number) => ({ lines, x: Math.min(WIDEST_PITCH, room / Math.max(1, Math.ceil(keepers.length / lines))), y: Math.min(WIDEST_PITCH, LETTER.height / lines) })
  const { lines, x, y } = [1, 2, 3, 4, 5].map(pitchOf).reduce((best, next) => Math.min(next.x, next.y) > Math.min(best.x, best.y) + 0.5 ? next : best)
  const perLine = Math.max(1, Math.ceil(keepers.length / lines)), x0 = right - perLine * x, y0 = LETTER.top + LETTER.height / 2 - (lines - 1) / 2 * y
  return {
    flamePitch: { x, y },
    flames: keepers.map((k, i) => ({
      keeper: k.name, burns: k.activity === 'unobserved' ? null : k.activity === 'turning', x: x0 + (i % perLine + 0.5) * x, y: y0 + Math.floor(i / perLine) * y,
    })),
  }
}

/** `words` is the width of the number and the words at the right end. */
export function stripOf(scene: LanesScene, width: number, words: number, measure: Measure): Strip {
  const x0 = 16, asks = scene.asks ?? [], right = width - 16 - words
  const vigil = flamesIn(scene.keepers, right, flameRoom(width))
  const until = Math.min(right, ...vigil.flames.map((f) => f.x)) - 26
  return { ...lettersIn(asks, until - x0, x0, measure), ...vigil }
}
