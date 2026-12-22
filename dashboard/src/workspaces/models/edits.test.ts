import { expect, it } from 'vitest'
import { glm, makeAccount, makeExample, makeJob, makeOrder, makeService, makeSettings, makeStep, opus, sol } from '../../test-support/model-settings'
import { moveAccount } from './account-edits'
import { addSteps, moveStep, putStep, removeSteps, stepAt, type StepAt } from './chain-edits'
import { setJob, setSeat } from './job-edits'
import { stepsOf, type ModelStep } from './model-types'
import { placesOfModel } from './parts'
import { replaceModel } from './replace-edit'
import { draftOf, usesTools, withModel } from './step-draft'
import { assignKeepers } from './who-uses-edits'

const MAIN = { kind: 'order', name: 'main' } as const
const models = (steps: readonly ModelStep[] | undefined) => steps?.map((step) => step.model)

function place(steps: readonly ModelStep[], index: number): StepAt {
  const at = stepAt(steps, index)
  if (!at) throw new Error('no step')
  return at
}

it('writes a dragged step as the whole order, with the request values and accounts of every step', () => {
  const before = makeExample()
  const edit = moveStep(MAIN, place([sol, opus, glm], 0), sol, 1)
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)).toEqual([{
    change: 'set_order',
    order: 'main',
    max_context: null,
    steps: [
      { service: 'claude', model: 'opus', effort: 'high' },
      { service: 'codex', model: 'sol', effort: 'medium', accounts: ['b', 'a'], request: { seed: 7 } },
      { service: 'glm', model: 'glm', request: { temperature: 0.2 } },
    ],
  }])
})

it('changes of a step what the person changed, and keeps the rest as somebody else left it meanwhile', () => {
  const was = draftOf(makeExample(), sol)
  const theirs = makeExample({ orders: [makeOrder('main', [{ ...sol, effort: 'low', ownAccounts: ['a'] }, opus])] })
  const put = (draft: typeof was) => putStep(MAIN, place([sol, opus, glm], 0), was, draft).draw(theirs)?.orders[0]?.steps[0]
  expect(put({ ...was, effort: 'high' })).toMatchObject({ effort: 'high', ownAccounts: ['a'], request: sol.request })
  expect(put({ ...was, accounts: null })).toMatchObject({ effort: 'low', ownAccounts: null, request: sol.request })
  // How hard a model thinks was chosen with the model.
  expect(put({ ...was, model: 'luna', effort: null })).toMatchObject({ model: 'luna', effort: null, ownAccounts: ['a'] })
})

it('does not write a media seat over another model that somebody else put there meanwhile', () => {
  const was = draftOf(makeExample(), sol)
  const seated = (step: ModelStep) => makeExample({ media: [{ seat: 'READS_IMAGES', step }] })
  const edit = setSeat('reads_images', was, { ...was, effort: 'high' })
  expect(edit.draw(seated({ ...sol, ownAccounts: ['a'] }))?.media[0]?.step).toMatchObject({ effort: 'high', ownAccounts: ['a'] })
  expect(edit.draw(seated(opus))).toBeNull()
})

it('takes several steps out by what they are, wherever somebody moved them', () => {
  const out = [{ at: place([sol, opus, glm], 0), step: sol }, { at: place([sol, opus, glm], 2), step: glm }]
  const moved = makeExample({ orders: [makeOrder('main', [glm, sol, opus])] })
  expect(models(removeSteps(MAIN, out).draw(moved)?.orders[0]?.steps)).toEqual(['opus'])
})

it('describes a model the service does not know in the same save as the step that calls it', () => {
  const before = makeExample()
  const edit = addSteps(MAIN, [{ ...draftOf(before, opus), service: 'codex', model: 'new', described: { window: 300_000, tools: true } }])
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before).map((change) => change.change)).toEqual(['describe_model', 'set_order'])
})

it('gives a job that follows the default order steps of its own with the first change, and takes them away when it follows again', () => {
  const before = makeExample({ jobs: [makeJob('judge', [sol, opus, glm], { followsDefault: true })] })
  const was = draftOf(before, opus)
  const edit = putStep({ kind: 'job', name: 'judge' }, place([sol, opus, glm], 1), was, { ...was, effort: 'low' })
  const drawn = edit.draw(before)
  if (!drawn) throw new Error('not drawn')
  expect(edit.changes(drawn, before)).toEqual([{
    change: 'set_job',
    job: 'judge',
    steps: [
      { service: 'codex', model: 'sol', effort: 'medium', accounts: ['b', 'a'] },
      { service: 'claude', model: 'opus', effort: 'low' },
      { service: 'glm', model: 'glm' },
    ],
  }])
  expect(drawn.jobs[0]?.followsDefault).toBe(false)
  expect(drawn.orders).toEqual(before.orders)

  const back = setJob('judge', { kind: 'follow', order: 'main' })
  expect(back.draw(drawn)?.jobs[0]).toMatchObject({ followsDefault: true, steps: [sol, opus, glm] })
  expect(back.changes(before, drawn)).toEqual([{ change: 'set_job', job: 'judge', steps: null }])
})

it.each<[string, readonly (readonly string[])[]]>([
  ['judge', [[], ['provider-only']]],
  // This job goes out like the answer of a Keeper.
  ['verifier_exact', [[], ['temperature', 'provider-only']]],
])('leaves the request values behind that the server refuses in a job, when %s takes over the steps of the default order', (name, kept) => {
  const routed = makeStep('router', 'kimi', { request: [{ key: 'temperature', valueJson: '0.2' }, { key: 'provider-only', valueJson: '["here"]' }] })
  const settings = makeSettings({
    services: [makeService('codex', []), makeService('router', [], { kind: 'API' })],
    jobs: [makeJob(name, [sol, routed], { followsDefault: true })],
  })
  expect(stepsOf(settings, { kind: 'job', name })?.map((step) => step.request.map(({ key }) => key))).toEqual(kept)
})

it('counts no place for a model in a job that only follows the default order', () => {
  const jobs = [makeJob('judge', [sol, opus, glm], { followsDefault: true }), makeJob('notes', [opus])]
  expect(placesOfModel(makeExample({ jobs }), 'claude', 'opus').map((found) => found.in)).toEqual([
    { kind: 'order', name: 'main', step: 1 }, { kind: 'order', name: 'review', step: 0 }, { kind: 'job', name: 'notes', step: 0 },
  ])
})

it('lets a Keeper put on the default order follow the default', () => {
  const before = makeExample()
  const edit = assignKeepers(['reviewer'], 'main')
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)).toEqual([{ change: 'assign', keepers: ['reviewer'], order: null }])
})

it('writes the accounts of a service in their new order and leaves the ones set aside out', () => {
  const before = makeExample()
  const [codex] = before.services
  const second = codex?.accounts[1]
  if (!codex || !second) throw new Error('no account')
  const edit = moveAccount(codex, second, 0)
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)).toEqual([{ change: 'set_service', service: 'codex', accounts: ['b', 'a'], start: 'first' }])
})

it('replaces a model everywhere and leaves out the effort each step keeps', () => {
  const before = makeExample()
  const edit = replaceModel({ service: 'claude', model: 'opus' }, { ...draftOf(before, opus), model: 'sonnet' }, {})
  const drawn = edit.draw(before)
  expect(drawn?.orders.map((order) => models(order.steps))).toEqual([['sol', 'sonnet', 'glm'], ['sonnet']])
  expect(drawn && edit.changes(drawn, before)).toEqual([
    { change: 'replace_model', service: 'claude', model: 'opus', with: { service: 'claude', model: 'sonnet', thinking: null } },
  ])
})

it('takes the request values along within a service, unless the person drops them', () => {
  const before = makeExample()
  const values = (sets: Parameters<typeof replaceModel>[2]) =>
    replaceModel({ service: 'glm', model: 'glm' }, { ...draftOf(before, glm), model: 'flash' }, sets).draw(before)?.orders[0]?.steps.at(-1)?.request
  expect([values({}), values({ request: null })]).toEqual([glm.request, []])
})

it('leaves the accounts and request values of a step with the service it goes away from', () => {
  const before = makeExample()
  const drawn = replaceModel({ service: 'codex', model: 'sol' }, draftOf(before, opus), {}).draw(before)
  expect(drawn?.orders[0]?.steps[0]).toMatchObject({ service: 'claude', ownAccounts: null, request: [] })
  expect(withModel(before, draftOf(before, sol), 'claude', 'opus')).toMatchObject({ accounts: null, request: [] })
})

it('asks whether a model nobody lists uses tools, but not for a Keeper, who cannot do without', () => {
  const settings = makeSettings({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API' })] })
  const unlisted = withModel(settings, null, 'router', 'nova')
  expect([usesTools(settings, unlisted, ['job']), usesTools(settings, unlisted, ['job', 'order'])]).toEqual([null, true])
})
