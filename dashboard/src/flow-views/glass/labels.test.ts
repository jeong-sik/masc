// @vitest-environment happy-dom
import { expect, it } from 'vitest'
import { flow, NOW, scene, working } from '../kit/scenes.test-fixture'
import { labelsIn } from './labels'
import { planOf } from './plan'

it('tracks full labels on the current rows, including literal ellipses', () => {
  const measure = (text: string) => [...text].length * 10
  const labels = labelsIn(document.createElement('div'), () => null, measure)
  const show = (name: string) => {
    const facts = scene([working(name)], [flow('main', 0, [[name, 10]])])
    const { plan } = planOf(facts, { width: 1304, height: 730 }, NOW, null, 320, measure)
    labels.place(facts, plan)
  }
  const long = 'Ada'.repeat(100)
  show('…Ada')
  expect(labels.showsName('…Ada')).toBe(true)
  show(long)
  expect(labels.showsName('…Ada')).toBe(false)
  expect(labels.showsName(long)).toBe(false)
  show('…Ada')
  expect(labels.showsName('…Ada')).toBe(true)
})
