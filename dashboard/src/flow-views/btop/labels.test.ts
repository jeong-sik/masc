import { expect, it } from 'vitest'
import { facesWith } from '../kit/faces'
import { end, flow, keeper, NOW, scene } from '../kit/scenes.test-fixture'
import { DAY_SLOTS, onlySource, type FlowScene, type SceneAsk } from '../scene'
import { labelsIn } from './labels'
import { planOf } from './plan'

function terminal() {
  const layer = document.createElement('div')
  const measure = (text: string) => text.length * 8
  const labels = labelsIn(layer, facesWith(() => null), measure)
  const show = (input: FlowScene, slot: number | null = null) => {
    const { plan } = planOf(input, { width: 1304, height: 730 }, NOW, null, measure)
    labels.place(input, plan)
    labels.tick(NOW)
    labels.past(input, plan, slot)
  }
  return { layer, show }
}

it('updates the permission, question count and timestamp of the same open question in place', () => {
  const { layer, show } = terminal()
  const ask: SceneAsk = { id: 'note', keeper: 'ana', text: '보낼까요?', questionCount: 2, askedAt: NOW - 60, canAnswer: true }
  const open = (item: SceneAsk) => show(scene([keeper(item.keeper)], [], { asks: [item] }))
  open(ask)
  const card = layer.querySelector('.ask')
  expect(card?.querySelector('.pill')?.textContent).toBe('답하기')
  expect(card?.querySelector('.questions')?.textContent).toBe('질문 2개')
  expect(card?.querySelector('.age')?.textContent).toBe('1분째')
  open({ ...ask, questionCount: 1, askedAt: null, canAnswer: false })
  expect(layer.querySelector('.ask')).toBe(card)
  expect(card?.querySelector('.pill')?.textContent).toBe('읽기')
  expect(card?.querySelector('.questions')?.textContent).toBe('')
  expect(card?.querySelector('.age')?.textContent).toBe('')
  open(ask)
  expect(card?.querySelector('.pill')?.textContent).toBe('답하기')
})

it('keeps senders by address when the flow name contains a sender or the titles coincide', () => {
  const { layer, show } = terminal()
  const base = flow('press', 0, [['ana', 3], ['bob', 2]])
  const report = (source: string, title: string) => {
    const current = { ...base, name: 'A desk', lines: base.lines.map((line, i) => ({
      ...line, from: { ...end(i === 0 ? 'a' : source), title: i === 0 ? 'A' : title },
    })) }
    show(scene([keeper('ana'), keeper('bob')], [current]))
    return { label: layer.querySelector('.flow .nm span')?.textContent, sender: onlySource(current)?.key }
  }
  expect(report('a', 'A')).toEqual({ label: 'A', sender: end('a').key })
  expect(report('b', 'A')).toEqual({ label: 'A, A', sender: undefined })
  expect(report('b', 'B')).toEqual({ label: 'A, B', sender: undefined })
  expect(report('a', 'A')).toEqual({ label: 'A', sender: end('a').key })
})

it('keeps grouped counts, zero and missing values distinct when browsing the day', () => {
  const { layer, show } = terminal()
  const facts = scene([keeper('ana')], [{
    ...flow('press', 0, [['ana', 1_234_567]]),
    day: Array.from({ length: DAY_SLOTS }, (_, i) => i === 0 ? null : i === 1 ? 1_234_567 : 0),
  }])
  const read = (slot: number | null) => {
    show(facts, slot)
    const number = layer.querySelector('.flow .no')
    return [number?.textContent, number?.classList.contains('none'), number?.classList.contains('nil')]
  }
  expect(read(null)).toEqual(['1,234,567', false, false])
  expect(read(0)).toEqual(['모름', true, false])
  expect(read(2)).toEqual(['0', false, true])
  expect(read(1)).toEqual(['1,234,567', false, false])
})

it('updates the day and the half-hour under the pointer when the missing report arrives', () => {
  const { layer, show } = terminal()
  const first = { ...flow('press', 0, [['ana', 3]]),
    day: Array.from({ length: DAY_SLOTS }, (_, i) => i === 1 ? null : i === 2 ? 3 : 0) }
  const second = flow('store', 1, [['ana', 2]])
  const incomplete = scene([keeper('ana')], [first, { ...second, delivered: null }])
  const then = () => layer.querySelector('.then-time b')?.textContent
  show(incomplete, 1)
  expect(then()).toBe('모름')
  show(incomplete, 2)
  expect(then()).toBe('3+')
  expect(layer.querySelector('.day b')?.textContent).toBe('3+')
  const complete = scene([keeper('ana')], [first, { ...second,
    day: Array.from({ length: DAY_SLOTS }, (_, i) => i === 2 ? 2 : 0) }])
  show(complete, 2)
  expect(then()).toBe('5')
  expect(layer.querySelector('.day b')?.textContent).toBe('5')
  show(complete, 3)
  expect(then()).toBe('0')
})
