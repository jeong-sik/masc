import { expect, it } from 'vitest'
import { glm, makeAccount, makeExample, makeJob, makeOffer, makeOrder, makeService, makeSettings, makeStep, opus, sol } from '../../test-support/model-settings'
import { moveAccount } from './account-edits'
import { writtenOf } from './also-changed'
import { addSteps, moveStep, putStep, removeSteps, stepAt, type StepAt } from './chain-edits'
import { setJob, setSeat } from './job-edits'
import { stepsOf, type ModelStep } from './model-types'
import { newOrder } from './order-edits'
import { placesOfModel } from './parts'
import { mergedBy, replaceModel } from './replace-edit'
import { alsoChanged, draftOf, howItThinks, isUnfinished, mannerLost, readyFor, takesEffort, usesTools, withAdded, withDraft, withKnownTools, withModel, type StepDraft } from './step-draft'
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
  const seated = (step: ModelStep) => makeExample({ media: [{ seat: 'READS_IMAGES', step, answersNow: null, picked: null }] })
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

it.each<[string, string | null, string | null, string, readonly string[] | undefined]>([
  ['declares only the level chosen for a model without reported efforts', null, null, 'high', ['high']],
  ['says nothing of them when the step only keeps the one it has', 'high', null, 'high', undefined],
  ['declares the requested level when correcting a refusal', 'high', 'as the server wrote it', 'high', ['high']],
])('%s', (_, was, refusal, effort, efforts) => {
  const nova = makeStep('router', 'nova', { effort: was, refusal })
  const before = makeSettings({
    services: [makeService('router', [], { kind: 'API', offers: [makeOffer('nova', { efforts: null })] })], orders: [makeOrder('main', [nova])],
  })
  const edit = putStep(MAIN, place([nova], 0), draftOf(before, nova), { ...draftOf(before, nova), effort, accounts: ['a'] })
  const drawn = edit.draw(before)
  const described = drawn && edit.changes(drawn, before).find(({ change }) => change === 'describe_model')
  expect(described).toEqual(efforts && { change: 'describe_model', service: 'router', model: 'nova', max_context: null, tools_support: true, efforts })
})

it.each<[string, readonly string[] | null, string | null, readonly string[] | undefined]>([
  ['includes just the selected effort for a typed model with unreported support', null, 'high', ['high']],
  ['leaves the efforts out for a typed model of a service that has named them', ['low', 'high'], 'high', undefined],
  ['drops the effort for a typed model of a service that has no place for one', [], null, undefined],
])('%s', (_, unknownModelEfforts, effort, efforts) => {
  const before = makeExample({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API', unknownModelEfforts })] })
  const typed = { ...withModel(before, draftOf(before, opus), { service: 'router', model: 'nova' }), described: { window: 200_000, tools: true } }
  const edit = addSteps(MAIN, [typed])
  const drawn = edit.draw(before)
  const described = drawn && edit.changes(drawn, before).find(({ change }) => change === 'describe_model')
  expect([typed.effort, described]).toEqual([
    effort, { change: 'describe_model', service: 'router', model: 'nova', max_context: 200_000, tools_support: true, ...(efforts && { efforts }) },
  ])
})

it('reopens a local high allowance for step edits and bulk replacement, keeping provider limits closed', () => {
  const nova = makeStep('router', 'nova', { effort: 'high' })
  const current = makeStep('router', 'old', { effort: 'medium' })
  const settings = (unverifiedEfforts: readonly string[] | null) => makeSettings({
    services: [makeService('router', [makeAccount('r', 0)], {
      kind: 'API', offers: [makeOffer('nova', { described: true, efforts: ['high'], unverifiedEfforts })],
    })],
    orders: [makeOrder('main', [nova, current])],
  })
  const before = settings(['high'])
  const draft = draftOf(before, nova)
  expect(takesEffort(howItThinks(before, draft), 'medium')).toBe(true)
  expect(takesEffort(howItThinks(settings(null), draft), 'medium')).toBe(false)
  const listed = { model: 'nova', efforts: ['high'], takesTools: true, takesImages: null, thinkingSwitch: false, window: null }
  expect(takesEffort(howItThinks(before, { ...draft, listed }), 'medium')).toBe(false)
  for (const edit of [
    putStep(MAIN, place([nova, current], 0), draft, { ...draft, effort: 'medium' }),
    replaceModel(before, current, draft, {}),
  ]) {
    const drawn = edit.draw(before)
    expect(drawn && edit.changes(drawn, before)[0]).toMatchObject({
      change: 'describe_model', model: 'nova', efforts: ['medium', 'high'],
    })
  }
})

it('combines selected levels and existing admitted levels without adopting refused ones', () => {
  const model = makeOffer('nova', { efforts: null })
  const using = (effort: string, refusal: string | null = null) => makeStep('router', model.model, { effort, refusal })
  const before = makeSettings({
    services: [makeService('router', [], { kind: 'API', offers: [model] })],
    orders: [makeOrder('main', [using('ultra', 'not accepted')]), makeOrder('other', [using('low')])],
  })
  const edit = addSteps(MAIN, ['high', 'medium'].map((level) => draftOf(before, using(level))))
  const drawn = edit.draw(before)
  const descriptions = drawn && edit.changes(drawn, before).filter(({ change }) => change === 'describe_model')
  expect(descriptions).toMatchObject([{ model: 'nova', efforts: ['low', 'medium', 'high'] }])
})

it('copies just the levels of replaced steps when keeping their efforts', () => {
  const incoming = makeStep('router', 'nova')
  const before = makeSettings({
    services: [makeService('router', [], { kind: 'API', offers: [makeOffer('nova', { efforts: null })] })],
    orders: [makeOrder('main', [sol]), makeOrder('other', [{ ...sol, effort: 'high' }])],
  })
  const edit = replaceModel(before, sol, draftOf(before, incoming), {})
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)[0]).toMatchObject({ change: 'describe_model', efforts: ['medium', 'high'] })
})

it('names what a step had set of how hard to think, when the model chosen for it does not take that', () => {
  const offers = [
    makeOffer('plain', { efforts: [] }), makeOffer('soft', { efforts: ['low'] }), makeOffer('strong', { efforts: ['low', 'high'] }),
    makeOffer('switch', { efforts: [], thinkingSwitch: true }),
  ]
  const settings = makeExample({ services: [makeService('router', [makeAccount('r', 0)], { offers })] })
  const lost = (effort: string | null, thinking: boolean | null) => ['plain', 'soft', 'strong', 'switch'].map((model) => {
    const was = { ...draftOf(settings, opus), effort, thinking }
    return mannerLost(was, withModel(settings, was, { service: 'router', model }))?.en ?? null
  })
  expect(lost('high', null)).toEqual(['high', 'high', null, 'high'])
  expect(lost('high', true)).toEqual(['high', 'high', null, 'high'])
  expect(lost(null, true)).toEqual(['thinking on', 'thinking on', 'thinking on', null])
  expect(lost(null, false)).toEqual(['thinking off', 'thinking off', 'thinking off', null])
  expect(lost(null, null)).toEqual([null, null, null, null])
})

it('leaves the efforts out when only the context of a model is changed that has a switch and no efforts', () => {
  const nova = makeStep('router', 'nova', { thinking: true })
  const offer = makeOffer('nova', { efforts: [], thinkingSwitch: true, described: true })
  const before = makeSettings({ services: [makeService('router', [], { kind: 'API', offers: [offer] })], orders: [makeOrder('main', [nova])] })
  const was = draftOf(before, nova)
  const edit = putStep(MAIN, place([nova], 0), was, { ...was, described: { window: 100_000, tools: true } })
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)[0]).toEqual({ change: 'describe_model', service: 'router', model: 'nova', max_context: 100_000, tools_support: true })
})

it('writes down what an account said of a model it listed, and asks for the rest', () => {
  const before = makeExample({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API' })] })
  const listed = { model: 'nova', window: 262_144, takesTools: true, takesImages: true, efforts: ['low', 'high'], thinkingSwitch: false }
  const nova = withModel(before, draftOf(before, opus), { service: 'router', model: 'nova', listed })
  const edit = addSteps(MAIN, [nova])
  const drawn = edit.draw(before)
  expect(drawn && edit.changes(drawn, before)[0]).toEqual({
    change: 'describe_model', service: 'router', model: 'nova', max_context: 262_144, tools_support: true, images_support: true,
  })
  expect(isUnfinished(withModel(before, null, { service: 'router', model: 'nova', listed: { ...listed, window: null } }))).toBe(true)
})

it('requires a new choice before reusing listed capabilities on a different revision', () => {
  const settings = makeExample({
    media: [{ seat: 'READS_IMAGES', step: null, answersNow: null, picked: null }],
    services: [...makeExample().services, makeService('router', [makeAccount('desk', 0)], { kind: 'API' })],
  })
  const moved = { ...settings, revision: 'r2' }
  const listed = { model: 'nova', window: 262_144, takesTools: true, takesImages: true, efforts: ['low'], thinkingSwitch: false }
  const ref = { service: 'router', model: listed.model, listed, foundOn: ['desk'] }
  const draft = withModel(settings, null, ref)
  const edits = [
    addSteps(MAIN, [draft]),
    setSeat('reads_images', null, draft),
    replaceModel(settings, sol, draft, {}),
    newOrder(settings, { name: 'another', drafts: [draft], window: null, everybody: false }),
  ]
  for (const edit of edits) {
    expect(edit.draw(settings)).not.toBeNull()
    expect(edit.draw(moved)).toBeNull()
  }
  expect(readyFor(moved, draft, ['order'])).toBe(false)
  const wanted = { effort: null, window: null, limit: null }
  const fresh = { ...ref, listed: { ...listed, window: 32768 } }
  const after = withAdded(moved, [draft], fresh, wanted)
  expect(after[1]?.described?.window).toBe(32768)
  expect(addSteps(MAIN, after).draw(moved)).toBeNull()
  expect(addSteps(MAIN, after.slice(1)).draw(moved)).not.toBeNull()
  const typed = withModel(settings, null, { service: ref.service, model: ref.model })
  const shared = withAdded(settings, [draft], typed, wanted).slice(1)
  expect(shared[0]?.described).toEqual(draft.described)
  expect(addSteps(MAIN, shared).draw(moved)).toBeNull()
})

it('describes a model once when two steps of one list call it', () => {
  const before = makeExample({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API' })] })
  const alone = { effort: null, window: null, limit: null }
  const [nova] = withAdded(before, [], { service: 'router', model: 'nova' }, alone)
  if (!nova) throw new Error('nothing was added')
  const described = withDraft([nova], 0, { ...nova, described: { window: 128_000, tools: true } })
  const both = withDraft(withAdded(before, described, nova, alone), 1, { ...nova, effort: 'high', described: { window: 64_000, tools: true } })
  const edit = addSteps(MAIN, both)
  const drawn = edit.draw(before)
  const sent = drawn ? edit.changes(drawn, before).filter(({ change }) => change === 'describe_model') : []
  expect([withAdded(before, described, nova, alone).some(isUnfinished), sent]).toMatchObject([false, [{ max_context: 64_000 }]])
})

it('finds what else changes when a person describes a model, and nothing while they describe none', () => {
  const settings = makeExample({ jobs: [makeJob('judge', [sol, opus, glm], { followsDefault: true }), makeJob('notes', [opus])] })
  const draft = draftOf(settings, opus)
  const described = { ...draft, described: { window: 100_000, tools: true } }
  expect(alsoChanged(settings, draft, MAIN)).toEqual([])
  expect(alsoChanged(settings, described, MAIN)).toEqual([{ kind: 'order', name: 'review' }, { kind: 'job', name: 'notes' }])
})

it('names what a save writes down of a model, and nothing that is so already', () => {
  const settings = makeExample({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API', offers: [makeOffer('old', { window: 200_000, efforts: null, described: true })] })] })
  const old = { service: 'router', model: 'old' }
  const written = (over: Partial<StepDraft>) => writtenOf(settings, addSteps(MAIN, [{ ...withModel(settings, null, old), ...over }]), old)
  expect(written({})).toEqual([])
  expect(written({ described: { window: 128_000, tools: true } })).toEqual(['size'])
  expect(written({ described: { window: 200_000, tools: false } })).toEqual(['tools'])
  expect(written({ effort: 'high' })).toEqual(['efforts'])
})

it('counts the steps that become one when a model is replaced', () => {
  const before = makeExample({ orders: [makeOrder('main', [opus, { ...opus, model: 'sonnet' }, glm]), makeOrder('review', [opus])] })
  const edit = replaceModel(before, { service: 'claude', model: 'opus' }, { ...draftOf(before, opus), model: 'sonnet' }, {})
  expect([mergedBy(edit, before), models(edit.draw(before)?.orders[0]?.steps)]).toEqual([1, ['sonnet', 'glm']])
})

it('replaces a model everywhere and leaves out the effort each step keeps', () => {
  const before = makeExample()
  const edit = replaceModel(before, { service: 'claude', model: 'opus' }, { ...draftOf(before, opus), model: 'sonnet' }, {})
  const drawn = edit.draw(before)
  expect(drawn?.orders.map((order) => models(order.steps))).toEqual([['sol', 'sonnet', 'glm'], ['sonnet']])
  expect(drawn && edit.changes(drawn, before)).toEqual([
    { change: 'replace_model', service: 'claude', model: 'opus', with: { service: 'claude', model: 'sonnet', thinking: null } },
  ])
})

it('takes the request values along within a service, unless the person drops them', () => {
  const before = makeExample()
  const values = (sets: Parameters<typeof replaceModel>[3]) =>
    replaceModel(before, { service: 'glm', model: 'glm' }, { ...draftOf(before, glm), model: 'flash' }, sets).draw(before)?.orders[0]?.steps.at(-1)?.request
  expect([values({}), values({ request: null })]).toEqual([glm.request, []])
})

it('leaves the accounts and request values of a step with the service it goes away from', () => {
  const before = makeExample()
  const drawn = replaceModel(before, { service: 'codex', model: 'sol' }, draftOf(before, opus), {}).draw(before)
  expect(drawn?.orders[0]?.steps[0]).toMatchObject({ service: 'claude', ownAccounts: null, request: [] })
  expect(withModel(before, draftOf(before, sol), { service: 'claude', model: 'opus' })).toMatchObject({ accounts: null, request: [] })
})

it('uses an account listing for efforts without silently replacing a saved tools answer', () => {
  for (const takesTools of [true, false]) {
    const settings = makeSettings({
      services: [makeService('router', [makeAccount('r', 0)], {
        kind: 'API',
        offers: [makeOffer('nova', { described: true, takesTools, window: 200_000, unverifiedEfforts: ['high'] })],
      })],
    })
    const listed = { model: 'nova', window: 128_000, efforts: ['low'], takesTools: !takesTools, takesImages: null, thinkingSwitch: false }
    const draft = withKnownTools(settings, withModel(settings, null, { service: 'router', model: 'nova', listed }))
    expect(howItThinks(settings, draft).efforts).toEqual(['low'])
    expect(usesTools(settings, draft)).toBeNull()
    expect(draft.described).toBeNull()
    expect(readyFor(settings, draft, ['order'])).toBe(takesTools)
    const changed = { ...draft, described: { window: 200_000, tools: !takesTools } }
    expect(readyFor(settings, changed, ['order'])).toBe(!takesTools)
  }
})

it('keeps tool requirements separate from the evidence for each use', () => {
  const settings = makeSettings({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API' })] })
  const unlisted = withModel(settings, null, { service: 'router', model: 'nova' })
  const called = { ...settings, orders: [makeOrder('main', [makeStep('router', 'nova')])] }
  expect(usesTools(called, unlisted)).toBeNull()
  for (const tools of [null, false, true]) {
    const draft = withKnownTools(settings, { ...unlisted, described: { window: 128_000, tools } })
    expect(draft.described?.tools).toBe(tools)
    expect(readyFor(settings, draft, ['job'])).toBe(tools !== null)
    expect(readyFor(settings, draft, ['job', 'order'])).toBe(tools === true)
    expect(readyFor(called, draft, ['job'])).toBe(tools === true)
    const listed = { model: 'nova', window: 128_000, takesTools: tools, takesImages: null, efforts: null, thinkingSwitch: false }
    const found = withKnownTools(settings, withModel(settings, null, { service: 'router', model: 'nova', listed }))
    expect(readyFor(settings, found, ['order'])).toBe(tools === true)
    expect(usesTools(settings, found)).toBe(tools)
  }
  const edit = addSteps(MAIN, [{ ...unlisted, effort: 'high', described: { window: 128_000, tools: null } }])
  const drawn = edit.draw(called)
  expect(drawn && edit.changes(drawn, called).filter(({ change }) => change === 'describe_model')).toEqual([])
})
