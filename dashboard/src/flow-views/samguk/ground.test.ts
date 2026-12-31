import { expect, it } from 'vitest'
import { sample } from '../kit/scenes.test-fixture'
import { landOf, realmsOf } from './ground'
import { atlasOf } from './plan'

for (const [width, height, people, flows] of [[1040, 504, 140, 45], [1440, 810, 59, 17], [1304, 730, 4, 2]] as const) {
  it(`gives every castle dry land of its own flow with ${people} people and ${flows} flows`, () => {
    const { provinces } = atlasOf(sample(people, flows), { width, height }), realms = realmsOf(provinces), land = landOf(realms)
    for (const { route, heart, places } of provinces) for (const { x, y } of [heart, ...places.map(place => place.centre)]) {
      const { own, river } = land(x, y)
      expect(own?.boxes.some(box => x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height)).toBe(true)
      expect(own?.tint).toBe(route.flow.tint)
      expect(river).toBeGreaterThan(18)
    }
  })
}
