import { expect, it } from 'vitest'
import { makeAccount, makeKeeper, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { addSteps, putStep, stepAt } from './chain-edits'
import { contextDrops } from './context-drop'
import type { Edit } from './edit'
import type { ModelOrder } from './model-types'
import { newOrder, newOrderFor } from './order-edits'
import { replaceModel } from './replace-edit'
import { draftOf, withModel, type StepDraft } from './step-draft'

const [wide, narrow] = [makeStep('box', 'wide'), makeStep('box', 'narrow')]
const settings = (orders: readonly ModelOrder[], contextCap: number | null = 400_000) => makeSettings({
  contextCap,
  services: [makeService('box', [makeAccount('a', 0)], {
    kind: 'API',
    offers: [makeOffer('wide', { window: 1_000_000 }), makeOffer('narrow', { window: 262_144 }), makeOffer('unsaid', { window: null })],
  })],
  orders,
})
const before = settings([makeOrder('main', [wide], { window: 400_000 })])
const main = { kind: 'order', name: 'main' } as const
const draft = (model: string, window: number | null = null): StepDraft => {
  const chosen = withModel(before, null, { service: 'box', model })
  return window === null ? chosen : { ...chosen, described: { window, tools: true } }
}
const at = stepAt([wide], 0)
if (!at) throw new Error('no step')
const drop = { order: 'main', keepers: null, from: 400_000, to: 262_144 }

it.each<[string, Edit, readonly unknown[]]>([
  ['a smaller model is added', addSteps(main, [draft('narrow')]), [drop]],
  ['a smaller model takes the place of another', putStep(main, at, draftOf(before, wide), draft('narrow')), [drop]],
  ['a model is replaced everywhere', replaceModel(before, { service: 'box', model: 'wide' }, draft('narrow'), {}), [drop]],
  ['a person says how small the model is', addSteps(main, [draft('unsaid', 100_000)]), [{ ...drop, to: 100_000 }]],
  ['nobody has said it yet', addSteps(main, [draft('unsaid')]), []],
  ['the model takes more than the order reads', addSteps(main, [draft('wide')]), []],
  ['the second model of a new order is smaller', newOrder(before, { name: 'new', drafts: [draft('wide'), draft('narrow')], window: null, everybody: false }), [{ ...drop, order: 'new' }]],
  ['a new order is to read less than either', newOrder(before, { name: 'new', drafts: [draft('wide'), draft('narrow')], window: 200_000, everybody: false }), []],
])('says before the save what an order loses of its context when %s', (_, edit, drops) => {
  expect(contextDrops(before, edit)).toEqual(drops)
})

it('compares an order for one Keeper with the one that Keeper leaves', () => {
  const held = { ...before, keepers: [makeKeeper('writer', 'main')] }
  const alone = (...models: readonly string[]) => contextDrops(held, newOrderFor(held, { name: 'own', drafts: models.map((model) => draft(model)), window: null }, 'writer'))
  expect(alone('narrow')).toEqual([{ ...drop, order: 'own', keepers: { only: 'writer', count: 1, losing: 1 } }])
  expect(alone('wide')).toEqual([])
})

it.each([
  ['they all leave one size', ['main', 'main'], { count: 2, losing: 2 }, 400_000],
  ['they leave different sizes', ['main', 'large'], { count: 2, losing: 2 }, null],
  ['some of them read no more than that already', ['main', 'small'], { count: 2, losing: 1 }, 400_000],
  ['one of them was on none', ['main', null], { count: 2, losing: 1 }, 400_000],
])('counts the Keepers that lose by a new order for everybody, when %s', (_, on, lost, from) => {
  const held = {
    ...settings([makeOrder('main', [wide], { window: 400_000 }), makeOrder('large', [wide], { window: 1_000_000 }), makeOrder('small', [narrow], { window: 200_000 })]),
    keepers: on.map((order, index) => makeKeeper(`k${index}`, order)),
  }
  const edit = newOrder(held, { name: 'new', drafts: [draft('narrow')], window: null, everybody: true })
  expect(contextDrops(held, edit)).toEqual([{ order: 'new', keepers: { only: null, ...lost }, from, to: 262_144 }])
})

it('counts no step whose accounts are all off, as the server does', () => {
  const off = makeService('off', [makeAccount('o', 0, { enabled: false })], { kind: 'API', offers: [makeOffer('tiny', { window: 200_000, described: true })] })
  const tiny = makeStep('off', 'tiny')
  const held = { ...before, services: [...before.services, off], orders: [makeOrder('main', [wide, tiny], { window: 400_000 })] }
  const step = stepAt([wide, tiny], 1)
  const was = draftOf(held, tiny)
  const edit = step && putStep(main, step, was, { ...was, described: { window: 100_000, tools: true } })
  expect(contextDrops(held, edit)).toEqual([])
  expect(contextDrops({ ...held, services: held.services.map((service) => ({ ...service, accounts: service.accounts.map((account) => ({ ...account, enabled: true })) })) }, edit)).toHaveLength(1)
})

it('says it of every order that calls a model whose size a person changes', () => {
  const described = settings([makeOrder('main', [narrow], { window: 262_144 }), makeOrder('spare', [wide, narrow], { window: 262_144 }), makeOrder('own', [narrow], { window: 100_000 })])
  const step = stepAt([narrow], 0)
  const edit = step && putStep(main, step, draftOf(described, narrow), { ...draftOf(described, narrow), described: { window: 128_000, tools: true } })
  expect(contextDrops(described, edit).map(({ order }) => order)).toEqual(['main', 'spare'])
})
