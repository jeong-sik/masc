import { describe, expect, it } from 'vitest'
import { end, flow, keeper, sample, scene } from '../kit/scenes.test-fixture'
import { canvasGround } from '../kit/canvas'
import { checkTargets } from '../kit/targets.test-fixture'
import type { Box } from '../look'
import { deskOf, widthOf } from './plan'

const apart = (a: Box, b: Box) => a.x + a.width <= b.x || b.x + b.width <= a.x || a.y + a.height <= b.y + 0.01 || b.y + b.height <= a.y + 0.01

describe('strips of paper', () => {
  for (const [width, height, keepers, flows] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2], [1040, 504, 56, 0], [1304, 730, 0, 0]] as const) {
    it(`leads no strip over a face or a name at ${width} by ${height} with ${keepers} people`, () => {
      const view = { width, height }, facts = sample(keepers, flows), desk = deskOf(facts, view)
      checkTargets(facts, view, desk)
      const strips = desk.sheets.flatMap(sheet => sheet.strips)
      expect(strips).toHaveLength(facts.flows?.flatMap(f => f.receivers).length ?? 0)
      for (const [i, seat] of desk.seats.entries()) {
        for (const other of desk.seats.slice(i + 1)) expect(apart(seat, other)).toBe(true)
        for (const strip of strips) {
          const { level, to } = strip, wide = widthOf(strip, desk)
          expect(level.x).toBeLessThan(seat.x)
          expect(apart(seat, { x: level.x, y: to.y - wide / 2, width: to.x - level.x, height: wide })).toBe(true)
        }
      }
    })
  }

  it('leads the next flows to the face that is there, and those from further down to a slip', () => {
    const names = ['one', 'two', 'three', 'four'], people = ['ada', ...names].map(name => keeper(name))
    const facts = scene(people, names.map((name, i) => flow(name, i, [['ada', 9 - i], [name, 1]])))
    const { seats, sheets } = deskOf(facts, { width: 1304, height: 730 })
    const ada = seats.find(seat => seat.stop.keeper?.name === 'ada')
    const ends = sheets.map(({ strips }) => strips.find(strip => strip.stop.receiver.end.key === end('ada').key)?.to)
    if (!ada) throw new Error('no face')
    for (const to of ends.slice(0, 3)) {
      expect(to?.x).toBe(ada.centre.x - ada.radius - 9)
      expect(Math.abs((to?.y ?? 0) - ada.centre.y)).toBeLessThan(ada.height / 2)
    }
    expect(new Set(ends.slice(0, 3).map(to => to?.y)).size).toBe(3)
    const slip = seats.find(seat => seat.stop.transfer === 1)
    expect(slip?.route.flow.id).toBe('four')
    if (!slip) throw new Error('no slip')
    expect(ends[3]?.y).toBeCloseTo(slip.centre.y)
  })

  it('draws no strip narrower than one that carried less, and lays those that meet beside each other', () => {
    const people = ['ada', 'bob', 'cleo'].map(name => keeper(name))
    const facts = scene(people, [flow('one', 0, [['ada', 1000], ['bob', 100]]), flow('two', 1, [['ada', 500], ['cleo', 60]]), flow('three', 2, [['ada', 20]])])
    for (const view of [{ width: 1304, height: 730 }, { width: 1040, height: 504 }]) {
      const desk = deskOf(facts, view), strips = desk.sheets.flatMap(sheet => sheet.strips)
      const byCount = [...strips].sort((a, b) => (a.stop.receiver.delivered ?? 0) - (b.stop.receiver.delivered ?? 0)).map(strip => widthOf(strip, desk))
      for (const [i, wide] of byCount.entries()) expect(wide).toBeGreaterThan(byCount[i - 1] ?? 0)
      const met = strips.filter(strip => strip.stop.receiver.end.key === end('ada').key).sort((a, b) => a.to.y - b.to.y)
      expect(met).toHaveLength(3)
      for (const [i, strip] of met.entries()) {
        const above = met[i - 1]
        if (above) expect(strip.to.y - above.to.y).toBeGreaterThan((widthOf(strip, desk) + widthOf(above, desk)) / 2)
      }
      // A hand on any part of a strip takes that strip and not the one beside it.
      const hand = canvasGround(desk, view, () => 0)
      for (const strip of strips) for (const part of [-0.49, 0, 0.49]) {
        const { port, to } = strip
        expect(hand.gripAt(port.x + port.width / 2, to.y + part * widthOf(strip, desk))).toEqual({ kind: 'end', flow: port.flow.id, end: port.end })
      }
    }
  })

  it('begins every strip of a quiet flow at its tag', () => {
    const names = Array.from({ length: 9 }, (_, i) => 'lamp-' + i), people = ['ada', ...names].map(name => keeper(name))
    const { sheets } = deskOf(scene(people, [flow('loud', 0, [['ada', 4000]]), flow('quiet', 1, names.map(name => [name, 1]))]), { width: 1304, height: 730 })
    for (const { tag, strips } of sheets) for (const { from } of strips) {
      expect(from.y).toBeGreaterThan(tag.y)
      expect(from.y).toBeLessThan(tag.y + tag.height)
    }
  })

  it('shows the name of a long flow without scrolling', () => {
    const people = Array.from({ length: 40 }, (_, i) => keeper('lamp-' + i)), view = { width: 1304, height: 730 }
    const [sheet] = deskOf(scene(people, [flow('all', 0, people.map(k => [k.name, 3]))]), view).sheets
    if (!sheet) throw new Error('no flow')
    expect(sheet.tag.y + sheet.tag.height).toBeLessThan(view.height)
  })
})
