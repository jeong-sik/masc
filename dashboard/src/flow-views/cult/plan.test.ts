// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { keeper, flow, NOW, sample, scene, working } from '../kit/scenes.test-fixture'
import type { Measure } from '../kit/words'
import type { Box } from '../look'
import type { FlowScene, SceneAsk, SceneKeeper } from '../scene'
import { frontKey } from './candles'
import { boxOf, groundOf, planOf } from './plan'
import { wordsIn } from './words'

const measure: Measure = (text, font) => [...text].length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 12) * 0.55
const plan = (of: FlowScene, size = { width: 1670, height: 950 }) => planOf(of, size, NOW, null, measure, () => null).plan
const ask = (i: number): SceneAsk => ({ id: `a${i}`, keeper: 'k0', askedAt: NOW - i * 90, text: 'Which of the two shall it be, the first or the second?', questionCount: 2, canAnswer: true })
const crowd = (asks: number): FlowScene => scene(
  Array.from({ length: 59 }, (_, i) => i % 3 === 0 ? working(`k${i}`, i) : keeper(`k${i}`)),
  [flow('big', 1, [['k0', 900], ['k6', 40], ['k9', 30]]), flow('small', 2, [['k1', 9]]), flow('other', 3, [['k12', 90], ['k15', 40]])],
  { asks: Array.from({ length: asks }, (_, i) => ask(i)) },
)

const middle = (box: Box) => [box.x + box.width / 2, box.y + box.height / 2] as const

it('offers a caption only for omitted names and updates it on the same flow', () => {
  const words = wordsIn(document.createElement('div'), measure)
  const captions = (name: string, title: string) => {
    const facts = scene([working(name)], [{ ...flow('source', 0, [[name, 10]]), name: title }])
    const shown = plan(facts)
    words.place(facts, shown, NOW)
    return [
      words.spokenName(facts, shown, { kind: 'flow', id: 'source' })?.text ?? null,
      words.spokenName(facts, shown, { kind: 'keeper', id: name })?.text ?? null,
    ]
  }
  const longName = 'Ada'.repeat(54), longTitle = '소식'.repeat(120)
  expect(captions('…Ada', '소식…')).toEqual([null, null])
  expect(captions(longName, longTitle)).toEqual([longTitle, longName])
  expect(captions('…Ada', '소식…')).toEqual([null, null])
})

describe('a hall of any size', () => {
  it('leaves room to light and select a candle below the moons on a short stage', () => {
    const size = { width: 1040, height: 504 }, facts = sample(140, 45)
    const before = planOf({ ...facts, asks: [] }, size, NOW, null, measure, () => null)
    const shown = planOf(facts, size, NOW, before.held, measure, () => null)
    const { thingAt } = groundOf(shown.plan, facts, () => true)
    for (const soul of shown.plan.souls) {
      expect(soul.k).toBeGreaterThan(0)
      if (soul.keeper.activity === 'turning') expect(soul.flame?.w).toBeGreaterThan(0)
      if (soul.seat.place !== 'floor') continue
      const thing = { kind: 'keeper', id: soul.name } as const
      const box = boxOf(shown.plan, thing)
      if (box === null) throw new Error('candle has no target')
      expect(thingAt(...middle(box))).toEqual(thing)
    }
    const back = planOf({ ...facts, asks: [] }, size, NOW, shown.held, measure, () => null)
    expect(back.plan.hall.lines.lip).toBe(before.plan.hall.lines.lip)
  })

  it('lights a turn observed just before the client clock reaches its start', () => {
    const shown = plan(scene([{ ...working('one'), turnStartedAt: NOW + 1 }], []))
    expect(shown.souls[0]?.flame?.h).toBeGreaterThan(0)
  })

  it.each([1, 2, 3, 4, 7, 12, 30])('lets a hand press each of %i questions', (count) => {
    for (const height of [500, 700, 950]) for (let width = 1040; width <= 1920; width += 40) {
      const of = crowd(count), made = plan(of, { width, height }), { thingAt } = groundOf(made, of, () => true)
      for (const { id } of of.asks ?? []) {
        const box = boxOf(made, { kind: 'ask', id })
        if (box === null) throw new Error(`${id} has no place at ${width}x${height}`)
        expect(box.x >= 0 && box.y >= 0 && box.x + box.width <= width && box.y + box.height <= height, `${id} at ${width}x${height}`).toBe(true)
        expect(thingAt(...middle(box)), `${width}x${height}`).toEqual({ kind: 'ask', id })
      }
    }
  })

  it('hangs no question over a Keeper', () => {
    const of = crowd(6)
    for (let height = 500; height <= 950; height += 50) for (const width of [1040, 1280, 1670]) {
      const made = plan(of, { width, height }), { thingAt } = groundOf(made, of, () => true)
      const hidden = of.keepers.flatMap(({ name }) => { const box = boxOf(made, { kind: 'keeper', id: name }); return box !== null && thingAt(...middle(box))?.kind !== 'ask' ? [] : [name] })
      expect(hidden, `${width}x${height}`).toEqual([])
    }
  })
})

describe('a day on which a flow was read in part', () => {
  const full = Array.from({ length: 12 }, (_, i) => flow(`full${i}`, i, [[`k${i}`, 100]]))
  const part = { ...flow('part', 12, [['k20', 900], ['k21', null]]), delivered: null }
  const shown = plan(scene(Array.from({ length: 40 }, (_, i) => i < 3 ? working(`k${i}`) : keeper(`k${i}`)), [...full, part]))

  it('hangs its moons beside each other', () => {
    const hung = shown.moons.filter(({ as }) => as === 'vault').sort((a, b) => a.x - b.x)
    expect(hung.map(({ flow: { id } }) => id)).toContain('part')
    for (const [i, moon] of hung.entries()) {
      const next = hung[i + 1]
      if (next !== undefined) expect(next.x - moon.x, `${moon.flow.id} and ${next.flow.id}`).toBeGreaterThanOrEqual(moon.r + next.r)
    }
  })

  it('lets no wax out of a moon narrower than the wax', () => {
    const { moons, runs } = plan(scene([working('k0'), working('k20'), working('k21')], [...full.slice(0, 1), part]))
    const radius = new Map(moons.map(({ flow: { id }, r }) => [id, r])), falling = runs.filter(({ far }) => !far)
    expect(falling.map((run) => run.flow)).toContain('part')
    for (const run of falling) expect(run.w, run.id).toBeLessThan(2 * (radius.get(run.flow) ?? 0))
  })

  it('says that the count is not known above the name in the moon', () => {
    const moon = shown.moons.find(({ flow: { id } }) => id === 'part')
    if (moon?.name?.inside !== true) throw new Error('expected the name in the moon')
    expect(moon.unknown).toBe(true)
    expect(moon.countY).toBeLessThan(moon.name.top)
  })
})

describe('a Keeper', () => {
  const alone = (more: Partial<SceneKeeper>) => scene([keeper('one', more), ...Array.from({ length: 30 }, (_, i) => working(`k${i}`, 3))], [])
  it('is drawn again when it stops', () => {
    expect(frontKey(plan(alone({ activity: 'down' })))).not.toBe(frontKey(plan(alone({}))))
  })
  it('does not look as if nothing waited while nobody knows', () => {
    const says = (backlog: number | null) => {
      const layer = document.createElement('div'), of = alone({ backlog })
      wordsIn(layer, measure).place(of, plan(of), NOW)
      return layer.textContent
    }
    expect(says(null)).not.toBe(says(0))
  })
})
