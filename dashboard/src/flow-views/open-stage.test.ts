import { signal } from '@preact/signals-react'
import { expect, it, vi } from 'vitest'
import { flow, keeper, scene } from './kit/scenes.test-fixture'
import { asViewer, openStage } from './open-stage'

it('a viewer can inspect the same live scene without changing the editor or its data', () => {
  const draft = flow('editing', 0, [['ada', 3]])
  const locked = { ...flow('locked', 1, [['ada', 0]]), canChange: false }
  const source = scene([keeper('ada')], [draft, locked])
  const view = asViewer(source)
  expect(view.flows?.map(item => item.canChange)).toEqual([false, false])
  expect(view.flows?.[0]?.receivers).toBe(draft.receivers)
  expect(view.flows?.[1]).toBe(locked)
  expect(view.keepers).toBe(source.keepers)
  expect(source.flows?.[0]?.canChange).toBe(true)
  expect(asViewer(view)).toBe(view)
})

it('preserves the difference between missing flow data and a known empty workspace', () => {
  const empty = scene([keeper('ada')], [])
  const unknown = { ...empty, flows: null }
  expect(asViewer(unknown).flows).toBeNull()
  expect(asViewer(empty).flows).toEqual([])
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
