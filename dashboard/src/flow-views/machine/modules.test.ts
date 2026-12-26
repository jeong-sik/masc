// @vitest-environment happy-dom
import { expect, it } from 'vitest'
import { facesWith } from '../kit/faces'
import { end, flow, NOW } from '../kit/scenes.test-fixture'
import type { SceneEnd, SceneFlow } from '../scene'
import { modulesIn } from './modules'
import { rackOf } from './rack'

function panel() {
  const layer = document.createElement('div')
  const modules = modulesIn(layer, facesWith(() => null), text => [...text].length * 10)
  const show = (current: SceneFlow) => {
    const { rack } = rackOf([current], { x: 0, y: 0, w: 500, h: 600 }, NOW, null, false)
    modules.place(rack, NOW, 1)
  }
  return { layer, show }
}

it('switches between an unread report and two-digit counts on the same module', () => {
  const { layer, show } = panel()
  const base = flow('one', 0, [['ana', 12]])
  const report = (delivered: number | null) => {
    show({ ...base, delivered })
    const number = layer.querySelector('.mod .number')
    return [number?.classList.contains('unknown'), number?.textContent]
  }
  expect(report(null)).toEqual([true, '모름'])
  expect(report(12)).toEqual([false, '12'])
  expect(report(null)).toEqual([true, '모름'])
  expect(report(0)).toEqual([false, '0'])
})

it('removes a stale sender portrait when a second cable comes from another address', () => {
  const { layer, show } = panel()
  const base = flow('one', 0, [['ana', 2], ['bob', 3]])
  const display = (left: SceneEnd, right: SceneEnd) =>
    show({ ...base, lines: base.lines.map((line, i) => ({ ...line, from: i === 0 ? left : right })) })
  const first = end('a'), second = { ...end('b'), title: first.title }
  display(first, first)
  expect(layer.querySelector('.mod .face')).not.toBeNull()
  display(first, second)
  expect(layer.querySelector('.mod .face')).toBeNull()
  const shared: SceneEnd = { key: 'group:a', title: base.name, kind: 'group', keepers: ['a'] }
  display(shared, shared)
  expect(layer.querySelector('.mod header small')?.textContent).toBe(base.name)
  expect(layer.querySelector('.mod .face')).toBeNull()
  display(second, second)
  expect(layer.querySelector('.mod .face')).not.toBeNull()
})
