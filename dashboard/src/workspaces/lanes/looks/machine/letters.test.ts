// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { facesWith } from '../kit/faces'
import { NOW, sample } from '../kit/scenes.test-fixture'
import type { SceneAsk } from '../scene'
import { lettersIn } from './letters'
import { paperOf } from './paper'

describe('question bell', () => {
  it('restarts the bell animation only on a newly observed question, including after a failed read', () => {
    const layer = document.createElement('div')
    const measure = (text: string) => [...text].length * 12
    const letters = lettersIn(layer, facesWith(() => null), measure)
    const draw = (asks: readonly SceneAsk[] | null) => {
      const paper = paperOf(asks ?? [], { x: 0, y: 0, w: 560, h: 140 }, measure)
      letters.place(paper, asks, NOW)
      // Replacing the SVG starts its CSS animation. A redraw must keep the
      // element when the only change was the availability of the read.
      const bell = layer.querySelector('.bell svg')
      if (bell === null) throw new Error('missing bell')
      return bell
    }
    const all = sample(2, 0).asks ?? []
    const first = all.slice(0, 1)
    const quiet = draw(null)
    expect(draw(first)).toBe(quiet)
    expect(draw(null)).toBe(quiet)
    expect(draw(first)).toBe(quiet)
    expect(draw(null)).toBe(quiet)
    const ring = draw(all)
    expect(ring).not.toBe(quiet)
    expect(draw([...all].reverse())).toBe(ring)
    expect(draw(first)).toBe(ring)
    expect(draw(all)).not.toBe(ring)
  })
})
