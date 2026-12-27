import { describe, expect, it } from 'vitest'
import type { Box } from '../../../flow-views/look'
import { cornerFor, placeByCard, placeOf, type Corner, type Point } from './look-hang'

const ROOM = { width: 1304, height: 730 }
const CARD = { width: 372, height: 560 }

const hung = (box: Box | null, hand: Point | null, size = CARD): Corner => {
  const corner = cornerFor(box, hand, size, ROOM)
  if (corner === null) throw new Error('nowhere')
  return corner
}
const covers = (at: Point, box: Box, size = CARD) =>
  at.x < box.x + box.width && at.x + size.width > box.x && at.y < box.y + box.height && at.y + size.height > box.y
const away = (at: Point, hand: Point, size = CARD) =>
  Math.hypot(Math.max(at.x - hand.x, 0, hand.x - at.x - size.width), Math.max(at.y - hand.y, 0, hand.y - at.y - size.height))

describe('cornerFor', () => {
  it('leaves the thing free and stays inside, wherever the thing stands and whether a hand or a key opened it', () => {
    for (let x = 0; x <= 1200; x += 60) {
      for (let y = 0; y <= 680; y += 40) {
        const box = { x, y, width: 100, height: 48 }
        for (const hand of [null, { x: x + 80, y: y + 20 }]) {
          const at = placeOf(hung(box, hand), CARD, ROOM)
          expect(covers(at, box), `${x},${y}`).toBe(false)
          expect(at.x >= 0 && at.y >= 0 && at.x + CARD.width <= ROOM.width && at.y + CARD.height <= ROOM.height, `${x},${y}`).toBe(true)
        }
      }
    }
  })

  it('hangs beside the hand when the look names a box far from it, and free of the hand in a thing that fills the stage', () => {
    const flame = { x: 1280, y: 10, width: 10, height: 16 }
    for (const box of [flame, { x: 0, y: 0, ...ROOM }]) {
      for (const hand of [{ x: 200, y: 300 }, { x: 700, y: 640 }, { x: 1290, y: 700 }]) {
        const at = placeOf(hung(box, hand), CARD, ROOM)
        expect(away(at, hand)).toBeGreaterThan(20)
        expect(away(at, hand)).toBeLessThan(60)
      }
    }
  })

  it('keeps the corner next to the thing while the card grows', () => {
    const box = { x: 500, y: 300, width: 100, height: 48 }
    for (let y = 20; y <= 700; y += 40) {
      const corner = hung({ ...box, y }, { x: 520, y: y + 10 }, { width: 372, height: 300 })
      const before = placeOf(corner, { width: 372, height: 300 }, ROOM)
      const after = placeOf(corner, { width: 372, height: 372 }, ROOM)
      expect(after.x).toBe(before.x)
      expect(corner.up ? after.y + 372 : after.y, `${y}`).toBe(corner.up ? before.y + 300 : before.y)
    }
  })
})

describe('placeByCard', () => {
  it('never lays the words over the card while there is room beside it', () => {
    const words = { width: 420, height: 58 }
    for (const card of [{ x: 100, y: 12, width: 372, height: 560 }, { x: 100, y: 158, width: 372, height: 560 }, { x: 900, y: 12, width: 392, height: 706 }]) {
      for (const up of [true, false]) {
        const at = placeByCard(card, up, words, ROOM)
        expect(covers(at, card, words), JSON.stringify({ card, up })).toBe(false)
        expect(at.x >= 0 && at.y >= 0 && at.x + words.width <= ROOM.width && at.y + words.height <= ROOM.height).toBe(true)
      }
    }
  })
})
