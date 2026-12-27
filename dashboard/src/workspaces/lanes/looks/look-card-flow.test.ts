// @vitest-environment happy-dom
import { signal } from '@preact/signals-react'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../../lib/html'
import type { LaneMoves } from './lane-moves'
import { FlowCard } from './look-card-flow'
import { lineOrders, type LineOrder } from '../../../flow-views/line-order'
import { LOOKS, type LookId } from '../../../flow-views/catalogue'
import { flowWaitingText, lineWaitingText } from '../../../flow-views/waiting'
import { DAY_SLOTS, type FlowScene, type SceneFlow, type SceneLine, type ScenePassage, type SceneWaiting } from '../../../flow-views/scene'

const NOW = 1_800_000_000
const passage = (over: Partial<ScenePassage> = {}): ScenePassage => ({
  day: Array.from({ length: DAY_SLOTS }, () => 0), delivered: 3, lastAt: NOW - 60,
  waiting: { count: 0, oldestAt: null, takenBy: [] }, lost: null, ...over,
})
const line = (sender: string, keeper: string, over: Partial<ScenePassage> = {}): SceneLine => ({
  id: `${sender}>${keeper}`, events: [{ key: 'post', title: '새 글', produced: true }], ...passage(over),
  from: { key: sender, kind: 'other', title: sender, keepers: [] },
  to: { key: `keeper:${keeper}`, kind: 'keeper', title: keeper, keepers: [keeper] },
})
const flow = (lines: readonly SceneLine[], over: Partial<SceneFlow> = {}): SceneFlow => ({
  id: 'f', name: '소식', description: '', on: true, owner: 'shared', canChange: true, holdsRules: false, tint: 0, lines,
  receivers: lines.map(({ to, ...rest }) => ({ ...rest, end: to })), ...passage(), ...over,
})
const waiting = (count: number, ago: number, takenBy: SceneWaiting['takenBy']) => ({ waiting: { count, oldestAt: NOW - ago, takenBy } })

function show(shown: SceneFlow, canWrite = true, order: LineOrder = lineOrders.volume) {
  const scene: FlowScene = { dayStartsAt: 0, keepers: [], groups: [], flows: [shown], asks: [], diskPct: null, laying: [] }
  const moves: LaneMoves = {
    laying: signal([]), question: signal(null), words: signal([]), switching: signal(new Map()), dismissWords: vi.fn(), refusal: () => null,
    connect: vi.fn(), move: vi.fn(), unplug: vi.fn(), switchFlow: vi.fn(),
  }
  const element = (now: SceneFlow) => h(FlowCard, {
    flow: now, order, scene, clock: signal(NOW), until: null, faces: { loaded: signal(new Map()), want: () => {} }, moves, canWrite, said: null,
  })
  const view = render(element(shown))
  return { moves, again: (now: SceneFlow) => view.rerender(element(now)) }
}
const outs = () => screen.queryAllByRole('button', { name: /떼기$/ }).map((button) => button.getAttribute('aria-label'))

describe('the card of a flow', () => {
  afterEach(cleanup)

  it('takes out the row whose button was pressed, once', () => {
    const { moves } = show(flow([line('a', 'ada'), line('a', 'bo'), line('b', 'bo')]))
    const button = screen.getByRole('button', { name: 'b에서 bo까지 떼기' })
    fireEvent.click(button)
    fireEvent.click(button)
    expect(moves.unplug).toHaveBeenCalledTimes(1)
    expect(moves.unplug).toHaveBeenCalledWith('f', 'b', 'keeper:bo')
  })

  it('leaves the lines where they are under a hand, whatever they deliver meanwhile', () => {
    const { again } = show(flow([line('a', 'ada', { delivered: 5 }), line('a', 'bo', { delivered: 4 })]))
    again(flow([line('a', 'ada', { delivered: 5 }), line('a', 'cy', { delivered: 9 }), line('a', 'bo', { delivered: 50 })]))
    expect(outs()).toEqual(['a에서 ada까지 떼기', 'a에서 bo까지 떼기', 'a에서 cy까지 떼기'])
  })

  it.each<[LookId, string]>([
    ['quiet', 'unread'], ['glass', 'busy'], ['cult', 'queue'], ['btop', 'old'], ['machine', 'silent'],
    ['ink', 'low'], ['news', 'new'], ['metro', 'gone'], ['stitch', 'events'], ['najeon', 'unread'],
    ['city', 'taken'], ['samguk', 'team'], ['lodge', 'lost'], ['dusk', 'taken'],
  ])('puts the address selected by %s first and keeps the actual button when the facts change', (picture, first) => {
    const addresses = [
      line('a', 'unread', { delivered: null, day: null, lastAt: null, waiting: null }),
      line('a', 'busy', { delivered: 17 }),
      line('a', 'new', { lastAt: NOW }),
      line('a', 'low', { delivered: 0, lastAt: null, ...waiting(10, 300, null) }),
      line('a', 'queue', waiting(8, 16, [])),
      line('a', 'taken', waiting(12, 200, ['taken'])),
      line('a', 'old', waiting(2, 90, [])),
      line('a', 'lost', { lost: { what: 'same', why: 'same', at: NOW } }),
      { ...line('a', 'events'), events: ['a', 'b'].map(key => ({ key, title: 'same', produced: null })) },
      { ...line('a', 'silent'), events: [{ key: 'c', title: 'same', produced: false }] },
      { ...line('a', 'gone'), to: { kind: 'keeper' as const, key: 'keeper:gone', title: 'same', keepers: [] } },
      { ...line('a', 'team'), to: { kind: 'group' as const, key: 'group:team', title: 'same', keepers: ['busy'] } },
    ].map(item => ({ ...item, to: { ...item.to, title: '미전달 · 대기' } }))
    const { moves, again } = show(flow(addresses), true, LOOKS[picture].order)
    const buttons = () => screen.getAllByRole('button', { name: 'a에서 미전달 · 대기까지 떼기' })
    const button = buttons()[0]!
    again(flow([...addresses].reverse().map(item => ({
      ...item, delivered: 0, lost: null, waiting: null, lastAt: null,
    }))))
    expect(buttons()[0]).toBe(button)
    fireEvent.click(button)
    expect(moves.unplug).toHaveBeenCalledExactlyOnceWith('f', 'a', first === 'team' ? 'group:team' : `keeper:${first}`)
  })

  it('orders observed zero before unread and leaves ties in the supplied order', () => {
    const unread = line('a', 'unread', { delivered: null })
    const zero = line('a', 'zero', { delivered: 0 })
    const also = line('a', 'also', { delivered: 0 })
    const lines = [unread, zero, also]
    show(flow(lines), true, lineOrders.volume)
    expect(outs()).toEqual(['a에서 zero까지 떼기', 'a에서 also까지 떼기', 'a에서 unread까지 떼기'])
    expect(lines).toEqual([unread, zero, also])
  })

  it.each([
    ['one of another person', { owner: 'other', canChange: false } as const, true],
    ['one\'s own that the server would not change', { owner: 'mine', canChange: false } as const, true],
    ['a reader who may not write', {}, false],
  ])('offers no change of %s', (_, over, canWrite) => {
    show(flow([line('a', 'ada')], { ...over, on: false }), canWrite)
    expect(screen.queryAllByRole('button')).toHaveLength(0)
    expect(screen.queryByRole('switch')).toBeNull()
    expect(screen.getByText('꺼짐')).toBeTruthy()
  })
})

describe('what waits', () => {
  it('is unknown, and not nothing, when a queue was not read', () => {
    expect(flowWaitingText(flow([line('a', 'ada')], { waiting: null }), NOW)).toBe('대기 모름')
    expect(flowWaitingText(flow([line('a', 'ada')]), NOW)).toBeNull()
  })

  it('has an age only where nobody works on it', () => {
    const taken = line('a', 'ada', waiting(2, 3600, ['ada']))
    const left = line('a', 'bo', waiting(1, 120, []))
    expect(lineWaitingText(taken, NOW)).toBe('대기 2 · 작업 중')
    expect(lineWaitingText(left, NOW)).toBe('대기 1 · 2분째')
    expect(flowWaitingText(flow([taken, left], waiting(3, 3600, ['ada'])), NOW)).toBe('대기 3 · 2분째 · ada 작업 중')
    expect(flowWaitingText(flow([taken], waiting(2, 3600, ['ada'])), NOW)).toBe('대기 2 · ada 작업 중')
    expect(flowWaitingText(flow([left], waiting(1, 120, null)), NOW)).toBe('대기 1 · 2분째')
  })
})
