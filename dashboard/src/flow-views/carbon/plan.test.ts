import { describe, expect, it } from 'vitest'
import { flow, keeper, sample, scene } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { inside } from '../kit/canvas'
import type { Box } from '../look'
import type { FlowScene } from '../scene'
import { onOrbit, skyOf, type Sky } from './plan'

const apart = (a: Box, b: Box) => a.x + a.width <= b.x + 0.01 || b.x + b.width <= a.x + 0.01 || a.y + a.height <= b.y + 0.01 || b.y + b.height <= a.y + 0.01

/** No round and no word lies on another, and no orbit runs through a word. */
function checkClear({ systems }: Sky) {
  const moons = systems.flatMap(system => system.moons)
  for (const [i, a] of moons.entries()) for (const b of moons.slice(i + 1)) expect(apart(a, b)).toBe(true)
  for (const system of systems.filter(one => one.moons.length)) for (let a = 0; a < 2 * Math.PI; a += 0.02) {
    const { x, y } = onOrbit(system, a)
    expect(moons.some(({ label }) => inside(label, x, y))).toBe(false)
  }
}

describe('sparks and their orbits', () => {
  for (const [width, height, keepers, flows] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1920, 1000, 59, 17], [1304, 730, 4, 2], [1040, 504, 56, 0], [1304, 730, 0, 0]] as const) {
    it(`keeps every word clear at ${width} by ${height} with ${keepers} people`, () => {
      const view = { width, height }, facts = sample(keepers, flows), sky = skyOf(facts, view)
      checkTargets(facts, view, sky)
      checkClear(sky)
    })
  }

  it.each([1, 2, 3, 4, 5, 6, 7, 20])('gives each of %i receivers one place and one way to it', count => {
    const people = Array.from({ length: count }, (_, i) => keeper('lamp-' + i, { backlog: i % 2 ? 40 : 0 }))
    // Four times, because neighbouring sparks are mirrored.
    const facts: FlowScene = scene(people, ['a', 'b', 'c', 'd'].map((id, tint) => flow(id, tint, people.map(k => [k.name, 3]))))
    const sky = skyOf(facts, { width: 1304, height: 730 })
    checkClear(sky)
    for (const { flow: { id } } of sky.routes.lines) {
      const own = sky.systems.filter(system => system.route.flow.id === id)
      expect(own.flatMap(system => system.moons.map(moon => moon.stop.receiver.end.title))).toEqual(people.map(k => k.name))
      expect(own.map(system => system.continued)).toEqual(own.map((_, i) => i > 0))
    }
    for (const { way: [from, to] } of sky.systems.flatMap(system => system.moons)) expect(to - from).toBeGreaterThan(0.1)
  })
})
