import { expect, it } from 'vitest'
import { DAY_SLOTS, HALF_HOUR_SEC, type DayCounts, type FlowScene } from '../scene'
import { arrivals } from './arrivals'
import { flow, keeper, scene } from './scenes.test-fixture'

const day = (...last: readonly (number | null)[]): DayCounts => [...Array.from({ length: DAY_SLOTS - last.length }, () => 0), ...last]
function brought(counts: DayCounts | null, later = 0, id = 'x'): FlowScene {
  const made = flow(id, 0, [['a', 0]]), of = scene([keeper('a')], [{ ...made, receivers: made.receivers.map((r) => ({ ...r, day: counts })) }])
  return { ...of, dayStartsAt: of.dayStartsAt + later * HALF_HOUR_SEC }
}

it('counts what came since', () => {
  expect(arrivals(brought(day(3, 1)), brought(day(3, 4)))).toEqual([{ flow: 'x', end: 'keeper:a', count: 3 }])
})

it('counts what came after the day moved on, although the oldest half hour fell out of it', () => {
  const old = [900, ...day(1).slice(1)]
  expect(arrivals(brought(old), brought([...old.slice(1), 2], 1))).toEqual([{ flow: 'x', end: 'keeper:a', count: 2 }])
})

it('says nothing about what it cannot know: a first scene, a new flow, a count that was not read', () => {
  expect(arrivals(null, brought(day(5)))).toEqual([])
  expect(arrivals(brought(day(5), 0, 'other'), brought(day(5)))).toEqual([])
  expect(arrivals(brought(null), brought(day(5)))).toEqual([])
  expect(arrivals(brought(day(null)), brought(day(5)))).toEqual([])
})

it('does not invent an arrival from an older or misaligned window or a missing observation', () => {
  const latest = brought(day(1))
  expect(arrivals(latest, brought(day(8), -1))).toEqual([])
  expect(arrivals(latest, brought(day(8), 0.25))).toEqual([])
  expect(arrivals(brought(day(1).slice(0, -1)), brought(day(8)))).toEqual([])
})
