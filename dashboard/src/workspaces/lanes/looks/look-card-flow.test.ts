// @vitest-environment happy-dom
import { signal } from '@preact/signals-react'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../../lib/html'
import type { LaneMoves } from './lane-moves'
import { FlowCard } from './look-card-flow'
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

function show(shown: SceneFlow, canWrite = true) {
  const scene: FlowScene = { dayStartsAt: 0, keepers: [], groups: [], flows: [shown], asks: [], diskPct: null, laying: [] }
  const moves: LaneMoves = {
    laying: signal([]), question: signal(null), words: signal([]), switching: signal(new Map()), dismissWords: vi.fn(), refusal: () => null,
    connect: vi.fn(), move: vi.fn(), unplug: vi.fn(), switchFlow: vi.fn(),
  }
  const element = (now: SceneFlow) => h(FlowCard, {
    flow: now, scene, clock: signal(NOW), until: null, faces: { loaded: signal(new Map()), want: () => {} }, moves, canWrite, said: null,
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
