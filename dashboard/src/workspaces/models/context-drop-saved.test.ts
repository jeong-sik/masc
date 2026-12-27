import { expect, it } from 'vitest'
import { makeAccount, makeKeeper, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { disconnectAccount, moveAccount, setAccount, setAside } from './account-edits'
import { addSteps, moveStep, putStep, removeSteps, stepAt } from './chain-edits'
import { contextDrops } from './context-drop'
import type { Edit } from './edit'
import { accountsFor, offerOf, orderNamed, type ModelOrder, type ModelSettings } from './model-types'
import { newOrder, newOrderFor, removeOrder, renameOrder, setContextCap, setOrderWindow } from './order-edits'
import { replaceModel } from './replace-edit'
import { draftOf, withModel, type StepDraft } from './step-draft'
import { assignKeepers, useAsDefault, useAsSpare, useForEverybody } from './who-uses-edits'

/** How much an order reads, as the server has it: its limit, or the smallest model that an account is on to call. `null` when there is none. */
function read(settings: ModelSettings, { steps, contextLimit }: ModelOrder): number | null {
  const sizes = steps
    .filter(({ service, ownAccounts }) => accountsFor(settings, service, ownAccounts).some(({ enabled }) => enabled))
    .flatMap(({ service, model }) => offerOf(settings, service, model)?.window ?? [])
  return sizes.length === 0 ? null : Math.min(contextLimit ?? settings.contextCap ?? Infinity, ...sizes)
}

const [wide, narrow, tiny] = [makeStep('box', 'wide'), makeStep('box', 'narrow'), makeStep('off', 'tiny')]
const [a, b, o] = [makeAccount('a', 0), makeAccount('b', 1), makeAccount('o', 0, { enabled: false })]
const box = makeService('box', [a, b], { kind: 'API', offers: [makeOffer('wide', { window: 1_000_000 }), makeOffer('narrow', { window: 262_144 })] })
const plain = makeSettings({
  contextCap: 400_000,
  defaultOrder: 'main',
  services: [box, makeService('off', [o], { kind: 'API', offers: [makeOffer('tiny', { window: 100_000 })] })],
  orders: [makeOrder('main', [wide]), makeOrder('unused', [wide, narrow]), makeOrder('asleep', [wide, tiny]), makeOrder('dark', [tiny])],
  keepers: [makeKeeper('planner', 'main', { followsDefault: true }), makeKeeper('triage', 'main', { followsDefault: true }), makeKeeper('writer', 'asleep')],
})
const before: ModelSettings = { ...plain, orders: plain.orders.map((order) => ({ ...order, window: read(plain, order) })) }

const [main, unused] = [{ kind: 'order', name: 'main' }, { kind: 'order', name: 'unused' }] as const
const draft = (model: string): StepDraft => withModel(before, null, { service: 'box', model })
const both = { name: 'new', drafts: [draft('wide'), draft('narrow')], window: null }
const [first, second] = [stepAt([wide, narrow], 0), stepAt([wide, narrow], 1)]
if (!first || !second) throw new Error('no steps')

const dropOf = (order: string) => ({ order, keepers: null, from: 400_000, to: 262_144 })
const moved = (only: string | null, count: number) => ({ ...dropOf('new'), keepers: { only, count, losing: count } })

it.each<[string, Edit, readonly unknown[]]>([
  ['an order is made that nobody is on', newOrder(before, { ...both, everybody: false }), []],
  ['one is made for everybody', newOrder(before, { ...both, everybody: true }), [moved(null, 3)]],
  ['one is made for a Keeper', newOrderFor(before, both, 'writer'), [moved('writer', 1)]],
  ['an order nobody uses gets another name', renameOrder(before, 'unused', 'renamed'), []],
  ['the default order gets another name', renameOrder(before, 'main', 'renamed'), []],
  ['an order is removed', removeOrder(before, 'unused', null), []],
  ['the Keepers of a removed order move on', removeOrder(before, 'asleep', 'main'), []],
  ['a smaller model is added', addSteps(main, [draft('narrow')]), [dropOf('main')]],
  ['a model is added that is there', addSteps(unused, [draft('narrow')]), []],
  ['a smaller model takes the place of another', putStep(main, first, draftOf(before, wide), draft('narrow')), [dropOf('main')]],
  ['a model moves', moveStep(unused, second, narrow, 0), []],
  ['a model is taken out', removeSteps(unused, [{ at: second, step: narrow }]), []],
  ['a model is replaced everywhere', replaceModel(before, { service: 'box', model: 'wide' }, draft('narrow'), {}), [dropOf('main'), dropOf('asleep')]],
  ['an account is turned on that a step waited for', setAccount(o, { kind: 'enabled', enabled: true }), [{ ...dropOf('asleep'), to: 100_000 }]],
  ['an account is turned off', setAccount(a, { kind: 'enabled', enabled: false }), []],
  ['accounts change places', moveAccount(box, b, 0), []],
  ['an account is set aside', setAside(box, a, true), []],
  ['an account is disconnected', disconnectAccount(b, { on: before.revision, places: [] }, null), []],
  ['the limit of an order changes, which the line says itself', setOrderWindow('main', 100_000), []],
  ['the limit of all orders changes, which it says too', setContextCap(100_000), []],
  ['Keepers move to a smaller order that was there', assignKeepers(['writer'], 'unused'), []],
  ['everybody does', useForEverybody(before, 'unused'), []],
  ['another order is the default one', useAsDefault(before, 'unused'), []],
  ['another order is the spare one', useAsSpare('unused'), []],
])('says after a save only what has really dropped, when %s', (_, edit, drops) => {
  const drawn = edit.draw(before)
  if (!drawn) throw new Error('nothing to save')
  const said = contextDrops(before, edit, true)
  expect(said).toEqual(drops)
  for (const { order, keepers, from, to } of said) {
    const [was, is] = [orderNamed(before, order), orderNamed(drawn, order)]
    expect(is && read(drawn, is)).toBe(to)
    if (keepers === null) expect(was?.window).toBe(from)
    else expect(was).toBeUndefined()
  }
})

it('takes an order with another name for the one it was, though the server reads more of it than its models say', () => {
  // The server leaves a step out that it cannot call, and has said 400k with that.
  const larger = { ...before, orders: [makeOrder('main', [wide, narrow], { window: 400_000 })] }
  expect(contextDrops(larger, renameOrder(larger, 'main', 'renamed'), true)).toEqual([])
})
