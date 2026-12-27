import { describe, expect, it } from 'vitest'
import { canvasGround, findRegion } from '../kit/canvas'
import { flow, sample, scene } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { programme } from './plan'

describe('the Midnight Lodge programme', () => {
  const view = { width: 1040, height: 504 }

  it('finds recorded losses even with matching names, absent volume and misleading titles', () => {
    const first = { ...flow('a', 1, [['receiver', 0]]), name: '전달 실패 · 끊김' }
    const second = { ...first, id: 'b', lost: { at: 34, what: 'message', why: 'blocked' }, delivered: null, day: null }
    const third = { ...first, id: 'c', lost: { at: 12, what: 'event', why: 'gone' } }
    const room = scene([], [first, second, third])
    const original = programme(room, view)
    expect(original.failures).toBe(2)
    const flows = original.regions.filter(r => r.kind === 'flow')
    expect(flows.map(r => r.flow.id)).toEqual(['b', 'c', 'a'])
    const place = flows[0]!
    const point = (page: typeof original) => canvasGround(page, view, () => 0)
      .thingAt(place.x + place.width / 2, place.y + place.height / 2)
    expect(point(original)).toEqual({ kind: 'flow', id: 'b' })
    const after = programme(scene([], [first, { ...second, lost: null }, third]), view)
    expect(point(after)).toEqual({ kind: 'flow', id: 'c' })
    expect(programme({ ...room, flows: null }, view).failures).toBeNull()
    expect(programme({ ...room, flows: [] }, view).failures).toBe(0)
  })

  it('keeps the same Keeper under the pointer while a side panel grows or goes offline', () => {
    const crowd = sample(140, 45)
    const programmeOf = (data: typeof crowd) => {
      const page = programme(data, view)
      checkTargets(data, view, page)
      return page
    }
    const thing = { kind: 'keeper' as const, id: crowd.keepers[0]!.name }
    const seat = findRegion(programmeOf(crowd), thing)!
    const asks = Array.from({ length: 13 }, (_, i) => ({ ...crowd.asks![0]!, id: String(i) }))
    for (const next of [{ ...crowd, asks }, { ...crowd, asks: null, flows: null }]) {
      const hand = canvasGround(programmeOf(next), view, () => 0)
      expect(hand.thingAt(seat.x + seat.width / 2, seat.y + seat.height / 2)).toEqual(thing)
    }
  })
})
