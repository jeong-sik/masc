// @vitest-environment happy-dom
import { signal } from '@preact/signals-react'
import { expect, it, vi } from 'vitest'
import { flow, keeper, scene } from './kit/scenes.test-fixture'
import { openStage, sceneForHand } from './open-stage'

it('a viewer can inspect the same live scene without changing the editor or its data', () => {
  const draft = flow('editing', 0, [['ada', 3]])
  const locked = { ...flow('locked', 1, [['ada', 0]]), canChange: false }
  const source = scene([keeper('ada')], [draft, locked])
  const view = sceneForHand(source, {})
  expect(view.flows?.map(item => item.canChange)).toEqual([false, false])
  expect(view.flows?.[0]?.receivers).toBe(draft.receivers)
  expect(view.flows?.[1]).toBe(locked)
  expect(view.keepers).toBe(source.keepers)
  expect(source.flows?.[0]?.canChange).toBe(true)
  expect(sceneForHand(view, {})).toBe(view)
})

it('offers answers independently of connection editing and never grants a refused reply', () => {
  const ask = { id: 'q', keeper: 'ada', askedAt: null, questionCount: 1, text: '어느 쪽인가요?', canAnswer: true }
  const closed = { ...ask, id: 'closed', canAnswer: false }
  const source = scene([keeper('ada')], [flow('editing', 0, [['ada', 3]])], { asks: [ask, closed] })
  const edits = { refusal: () => null, connect: vi.fn(), move: vi.fn(), switchFlow: vi.fn() }
  const read = sceneForHand(source, {})
  expect(read.asks?.map(row => row.canAnswer)).toEqual([false, false])
  expect(read.asks?.[1]).toBe(closed)
  expect(read.flows?.[0]?.canChange).toBe(false)
  const reply = sceneForHand(source, { opensAnswerForm: true })
  expect(reply.asks?.map(row => row.canAnswer)).toEqual([true, false])
  expect(reply.flows?.[0]?.canChange).toBe(false)
  const wire = sceneForHand(source, { edits })
  expect(wire.asks?.[0]?.canAnswer).toBe(false)
  expect(wire.flows).toBe(source.flows)
  expect(sceneForHand(source, { edits, opensAnswerForm: true })).toBe(source)
  expect(sceneForHand({ ...source, flows: null }, {}).asks?.[0]?.canAnswer).toBe(false)
  expect(ask.canAnswer).toBe(true)
})

it('preserves the difference between missing flow data and a known empty workspace', () => {
  const empty = scene([keeper('ada')], [])
  const unknown = sceneForHand({ ...empty, flows: null, asks: null }, {})
  expect(unknown.flows).toBeNull()
  expect(unknown.asks).toBeNull()
  expect(sceneForHand(empty, {}).flows).toEqual([])
})

it('keeps ordinary typing in a field inside the drawing and passes through page shortcuts', async () => {
  const controller = new AbortController(), container = document.createElement('div')
  const outside = vi.fn()
  container.addEventListener('keydown', outside)
  try {
    const view = await openStage(container, { css: '', fonts: [], mount({ root }) {
      for (const kind of ['input', 'textarea', 'select', 'button']) root.append(document.createElement(kind))
      return { draw: () => false, box: () => null }
    } }, {
      signal: controller.signal, scene: signal(scene([], [])), lit: signal(null), clock: signal(0), still: signal(true),
      faces: { loaded: signal(new Map()), want: vi.fn() }, candles: signal(new Map()),
      hand: { point: vi.fn(), open: vi.fn() }, onFail: vi.fn(),
    })
    expect(view).not.toBeNull()
    const press = (kind: string, ctrlKey = false) => {
      const element = container.firstElementChild?.shadowRoot?.querySelector(kind)
      if (!element) throw new Error('missing control')
      element.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', ctrlKey, bubbles: true, composed: true }))
    }
    for (const kind of ['input', 'textarea', 'select']) press(kind)
    expect(outside).not.toHaveBeenCalled()
    press('input', true)
    press('button')
    expect(outside).toHaveBeenCalledTimes(2)
  } finally { controller.abort() }
})

it('does not attach a drawing when its host disappears during the change of views', async () => {
  const controller = new AbortController()
  const container = document.createElement('div')
  const mount = vi.fn(), onFail = vi.fn()
  const view = await openStage(container, { css: '', fonts: [], mount }, {
    signal: controller.signal, scene: signal(scene([], [])), lit: signal(null), clock: signal(0), still: signal(true),
    faces: { loaded: signal(new Map()), want: vi.fn() }, candles: signal(new Map()),
    hand: { point: vi.fn(), open: vi.fn() }, onReady: () => controller.abort(), onFail,
  })
  expect(view).toBeNull()
  expect(mount).not.toHaveBeenCalled()
  expect(onFail).not.toHaveBeenCalled()
  expect(container.childElementCount).toBe(0)
})
