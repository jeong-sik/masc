import { describe, expect, it } from 'vitest'
import { makeAccount, makeJob, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { moveAccount, setAccount } from './account-edits'
import { addSteps, moveStep, putStep, removeSteps, stepAt } from './chain-edits'
import type { Change } from './changes'
import { placesOfModel } from './edit'
import { createEditLine, withEdits, type EntryState } from './edit-line'
import { setJob } from './job-edits'
import { stepsOf, type ModelSettings, type ModelStep } from './model-types'
import type { SaveAnswer } from './save'
import { assignKeepers, replaceModel } from './settings-edits'
import { draftOf, usesTools, withModel } from './step-draft'

const MAIN = { kind: 'order', name: 'main' } as const
const sol = makeStep('codex', 'sol', { effort: 'medium', ownAccounts: ['b', 'a'], request: [{ key: 'seed', valueJson: '7' }] })
const opus = makeStep('claude', 'opus', { effort: 'high' })
const glm = makeStep('glm', 'glm', { request: [{ key: 'temperature', valueJson: '0.2' }] })

function start(): ModelSettings {
  return makeSettings({
    orders: [makeOrder('main', [sol, opus, glm]), makeOrder('review', [opus])],
    services: [makeService('codex', [makeAccount('a', 0), makeAccount('b', 1), makeAccount('c', null)])],
    keepers: ['planner', 'reviewer'].map((name) => ({
      name, order: name === 'planner' ? 'main' : 'review', followsDefault: name === 'planner', next: null, resumesAt: null, skipped: [], lastAnswered: null,
    })),
  })
}

/** A server that answers what the test tells it, over settings the test can move on. */
function fakeServer(first: ModelSettings) {
  const sent: { readonly revision: string; readonly changes: readonly unknown[] }[] = []
  const answers: (() => SaveAnswer)[] = []
  const server = {
    held: first,
    now: first,
    sent,
    next(answer: () => SaveAnswer) { answers.push(answer) },
    stored: () => Promise.resolve(server.held),
    reread: (): Promise<ModelSettings | null> => { server.held = server.now; return Promise.resolve(server.held) },
    save: (revision: string, changes: readonly Change[] | readonly unknown[]) => {
      sent.push({ revision, changes })
      const answer = answers.shift()
      if (!answer) throw new Error('the test did not say how this save is answered')
      return Promise.resolve(answer())
    },
  }
  return server
}

const models = (steps: readonly ModelStep[] | undefined) => steps?.map((step) => step.model)

function moveSolTo(to: number) {
  const at = stepAt([sol, opus, glm], 0)
  if (!at) throw new Error('no step')
  return moveStep(MAIN, at, sol, to)
}

describe('edits of the model settings', () => {
  it('writes a dragged step as the whole order, with the request values and accounts of every step', async () => {
    const server = fakeServer(start())
    server.next(() => ({ kind: 'saved', revision: 'r2', undo: [], warnings: [] }))
    await createEditLine(server).add(moveSolTo(1))
    expect(server.sent).toEqual([{
      revision: 'r1',
      changes: [{
        change: 'set_order',
        order: 'main',
        max_context: null,
        steps: [
          { service: 'claude', model: 'opus', effort: 'high' },
          { service: 'codex', model: 'sol', effort: 'medium', accounts: ['b', 'a'], request: { seed: 7 } },
          { service: 'glm', model: 'glm', request: { temperature: 0.2 } },
        ],
      }],
    }])
  })

  it('keeps the accounts and request values of a step whose effort changes', () => {
    const at = stepAt([sol, opus, glm], 0)
    if (!at) throw new Error('no step')
    const drawn = putStep(MAIN, at, { ...draftOf(start(), sol), effort: 'high' }).draw(start())
    expect(drawn?.orders[0]?.steps[0]).toMatchObject({ effort: 'high', ownAccounts: ['b', 'a'], request: sol.request })
  })

  it('takes several steps out by what they are, wherever somebody moved them', () => {
    const out = [sol, glm].flatMap((step) => {
      const at = stepAt([sol, opus, glm], step === sol ? 0 : 2)
      return at ? [{ at, step }] : []
    })
    const moved = { ...start(), orders: [makeOrder('main', [glm, sol, opus])] }
    expect(models(removeSteps(MAIN, out).draw(moved)?.orders[0]?.steps)).toEqual(['opus'])
  })

  it('describes a model the service does not know in the same save as the step that calls it', () => {
    const before = start()
    const edit = addSteps(MAIN, [{ ...draftOf(start(), opus), service: 'codex', model: 'new', described: { window: 300_000, tools: true } }])
    const drawn = edit.draw(before)
    expect(drawn && edit.changes(drawn, before).map((change) => change.change)).toEqual(['describe_model', 'set_order'])
  })

  it('gives a job that follows the default order steps of its own with the first change, and takes them away when it follows again', () => {
    const before = { ...start(), jobs: [makeJob('judge', [sol, opus, glm], { followsDefault: true })] }
    const at = stepAt([sol, opus, glm], 1)
    if (!at) throw new Error('no step')
    const edit = putStep({ kind: 'job', name: 'judge' }, at, { ...draftOf(before, opus), effort: 'low' })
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
    expect(placesOfModel({ ...start(), jobs }, 'claude', 'opus').map((place) => place.in)).toEqual([
      { kind: 'order', name: 'main', step: 1 }, { kind: 'order', name: 'review', step: 0 }, { kind: 'job', name: 'notes', step: 0 },
    ])
  })

  it('lets a Keeper put on the default order follow the default', () => {
    const before = start()
    const edit = assignKeepers(['reviewer'], 'main')
    const drawn = edit.draw(before)
    expect(drawn && edit.changes(drawn, before)).toEqual([{ change: 'assign', keepers: ['reviewer'], order: null }])
  })

  it('writes the accounts of a service in their new order and leaves the ones set aside out', () => {
    const before = start()
    const [codex] = before.services
    const second = codex?.accounts[1]
    if (!codex || !second) throw new Error('no account')
    const edit = moveAccount(codex, second, 0)
    const drawn = edit.draw(before)
    expect(drawn && edit.changes(drawn, before)).toEqual([{ change: 'set_service', service: 'codex', accounts: ['b', 'a'], start: 'first' }])
  })

  it('replaces a model everywhere and leaves out the effort each step keeps', () => {
    const before = start()
    const edit = replaceModel({ service: 'claude', model: 'opus' }, { ...draftOf(start(), opus), model: 'sonnet' }, {})
    const drawn = edit.draw(before)
    expect(drawn?.orders.map((order) => models(order.steps))).toEqual([['sol', 'sonnet', 'glm'], ['sonnet']])
    expect(drawn && edit.changes(drawn, before)).toEqual([
      { change: 'replace_model', service: 'claude', model: 'opus', with: { service: 'claude', model: 'sonnet', thinking: null } },
    ])
  })

  it('takes the request values along within a service, unless the person drops them', () => {
    const before = start()
    const values = (sets: Parameters<typeof replaceModel>[2]) =>
      replaceModel({ service: 'glm', model: 'glm' }, { ...draftOf(before, glm), model: 'flash' }, sets).draw(before)?.orders[0]?.steps.at(-1)?.request
    expect([values({}), values({ request: null })]).toEqual([glm.request, []])
  })

  it('leaves the accounts and request values of a step with the service it goes away from', () => {
    const before = start()
    const drawn = replaceModel({ service: 'codex', model: 'sol' }, draftOf(before, opus), {}).draw(before)
    expect(drawn?.orders[0]?.steps[0]).toMatchObject({ service: 'claude', ownAccounts: null, request: [] })
    expect(withModel(before, draftOf(before, sol), 'claude', 'opus')).toMatchObject({ accounts: null, request: [] })
  })

  it('asks whether a model nobody lists uses tools, but not for a Keeper, who cannot do without', () => {
    const settings = makeSettings({ services: [makeService('router', [makeAccount('r', 0)], { kind: 'API' })] })
    const unlisted = withModel(settings, null, 'router', 'nova')
    expect([usesTools(settings, unlisted, ['job']), usesTools(settings, unlisted, ['job', 'order'])]).toEqual([null, true])
  })
})

describe('the edit line', () => {
  it('draws an edit until the settings that have it are read, and never on top of them', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    const saved = { ...start(), revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] }
    server.next(() => {
      expect(models(withEdits(server.held, line.entries.value).orders[0]?.steps)).toEqual(['opus', 'sol', 'glm'])
      server.now = saved
      return { kind: 'saved', revision: 'r2', undo: [], warnings: [] }
    })
    await line.add(moveSolTo(1))
    expect(models(withEdits(saved, line.entries.value).orders[0]?.steps)).toEqual(['opus', 'sol', 'glm'])
  })

  it('keeps a save on the screen when the settings with it could not be read, and reads them before the next save', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    const { reread } = server
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] }
      return { kind: 'saved', revision: 'r2', undo: [], warnings: [] }
    })
    server.reread = () => Promise.resolve(null)
    await line.add(moveSolTo(1))
    server.reread = () => {
      expect(models(withEdits(server.held, line.entries.value).orders[0]?.steps)).toEqual(['opus', 'sol', 'glm'])
      return reread()
    }
    server.next(() => ({ kind: 'saved', revision: 'r3', undo: [], warnings: [] }))
    await line.add(assignKeepers(['reviewer'], 'main'))
    expect(server.sent.map((save) => save.revision)).toEqual(['r1', 'r2'])
  })

  it('sends an edit again on the new settings when somebody changed another part', async () => {
    const server = fakeServer(start())
    const elsewhere = { ...start(), revision: 'r2', contextCap: 200_000 }
    server.next(() => { server.now = elsewhere; return { kind: 'moved_on' } })
    server.next(() => ({ kind: 'saved', revision: 'r3', undo: [], warnings: [] }))
    const state = await createEditLine(server).add(moveSolTo(2))
    expect(server.sent.map((save) => save.revision)).toEqual(['r1', 'r2'])
    expect(state.kind).toBe('saved')
  })

  it('does not take a change of the default order for a change of a job that follows it', async () => {
    const server = fakeServer({ ...start(), jobs: [makeJob('judge', [sol, opus, glm], { followsDefault: true })] })
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', [opus])], jobs: [makeJob('judge', [opus], { followsDefault: true })] }
      return { kind: 'moved_on' }
    })
    server.next(() => ({ kind: 'saved', revision: 'r3', undo: [], warnings: [] }))
    expect((await createEditLine(server).add(setJob('judge', { kind: 'enabled', enabled: false }))).kind).toBe('saved')
  })

  it('puts an edit on top of what somebody else did to the same order and waits for the person', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    const sonnet = makeStep('claude', 'sonnet')
    const theirs = { ...start(), revision: 'r2', orders: [makeOrder('main', [sol, opus, glm, sonnet])] }
    server.next(() => { server.now = theirs; return { kind: 'moved_on' } })
    const state = await line.add(moveSolTo(1))
    expect(state.kind).toBe('overtaken')
    expect(models(withEdits(theirs, line.entries.value).orders[0]?.steps)).toEqual(['opus', 'sol', 'glm', 'sonnet'])

    server.next(() => ({ kind: 'saved', revision: 'r3', undo: [], warnings: [] }))
    line.retry(line.entries.value[0]!.id)
    await expect.poll(() => server.sent.length).toBe(2)
    expect(server.sent[1]).toMatchObject({ revision: 'r2', changes: [{ steps: [{ model: 'opus' }, { model: 'sol' }, { model: 'glm' }, { model: 'sonnet' }] }] })
  })

  it.each<[string, readonly ModelStep[], readonly ModelStep[], EntryState['kind']]>([
    ['which is still the same one', [sol, opus, glm], [glm, { ...opus, effort: 'low' }], 'overtaken'],
    ['unless another step calls the model too', [sol, opus, { ...opus, effort: 'low' }], [sol, { ...opus, effort: 'low' }], 'gone'],
  ])('draws a change on a step that somebody else changed as well, %s', async (_, before, after, kind) => {
    const server = fakeServer({ ...start(), orders: [makeOrder('main', before)] })
    const line = createEditLine(server)
    const at = stepAt(before, 1)
    if (!at) throw new Error('no step')
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', after)] }
      return { kind: 'moved_on' }
    })
    expect((await line.add(putStep(MAIN, at, { ...draftOf(start(), opus), effort: 'max' }))).kind).toBe(kind)
    if (kind === 'overtaken') expect(withEdits(server.now, line.entries.value).orders[0]?.steps.map((step) => step.effort)).toEqual([null, 'max'])
  })

  it('keeps a refused order on the screen and sends the correction together with it', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    const at = stepAt([sol, opus, glm], 1)
    if (!at) throw new Error('no step')
    server.next(() => ({ kind: 'refused', refusals: [{ code: 'effort_not_taken', place: { ...MAIN, step: 1 }, takes: ['low'] }] }))
    await line.add(putStep(MAIN, at, { ...draftOf(start(), opus), effort: 'ultra' }))
    const shown = withEdits(start(), line.entries.value).orders[0]?.steps ?? []
    expect(shown[1]?.effort).toBe('ultra')

    const shownAt = stepAt(shown, 1)
    if (!shownAt) throw new Error('no step')
    server.next(() => ({ kind: 'saved', revision: 'r2', undo: [], warnings: [] }))
    await line.add(putStep(MAIN, shownAt, { ...draftOf(start(), opus), effort: 'low' }))
    expect(server.sent[1]?.changes).toMatchObject([{ change: 'set_order', steps: [{}, { effort: 'low' }, {}] }])
    expect(line.entries.value.map((entry) => entry.state.kind)).toEqual(['saved'])
  })

  it('sends a refused edit again with what an account has to say first', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'refused', refusals: [] }))
    server.next(() => ({ kind: 'saved', revision: 'r2', undo: [], warnings: [] }))
    await line.add(moveSolTo(1))
    line.retry(line.entries.value[0]!.id, setAccount(makeAccount('a', 0), { kind: 'max_concurrent', max: 2 }))
    await expect.poll(() => line.entries.value[0]?.state.kind).toBe('saved')
    expect(server.sent.at(-1)?.changes).toMatchObject([
      { change: 'set_order', steps: [{ model: 'opus' }, { model: 'sol' }, { model: 'glm' }] },
      { change: 'set_account', account: 'a', max_concurrent: 2 },
    ])
  })

  it('takes a save back with what the server gave for it, on the newest settings', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    const undo = [{ change: 'set_order', order: 'main' }]
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] }
      return { kind: 'saved', revision: 'r2', undo, warnings: [] }
    })
    await line.add(moveSolTo(1))
    server.now = { ...server.now, revision: 'r3', contextCap: null }
    server.next(() => ({ kind: 'moved_on' }))
    server.next(() => { server.now = { ...start(), revision: 'r4' }; return { kind: 'saved', revision: 'r4', undo: [], warnings: [] } })
    line.takeBack(line.undo.value!.id)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
    expect(server.sent.slice(1)).toEqual([{ revision: 'r2', changes: undo }, { revision: 'r3', changes: undo }])
  })

  it('asks before taking a save back over what somebody did to it since', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] }
      return { kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] }
    })
    await line.add(moveSolTo(1))
    server.held = { ...start(), revision: 'r3', orders: [makeOrder('main', [glm])] }
    server.now = server.held
    const { id } = line.undo.value!
    line.takeBack(id)
    await expect.poll(() => line.undo.value?.state.kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
    server.next(() => ({ kind: 'saved', revision: 'r4', undo: [], warnings: [] }))
    line.takeBack(id)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
  })

  it('asks first as well when somebody did it before the save was read back', async () => {
    const server = fakeServer(start())
    const line = createEditLine(server)
    server.next(() => {
      server.now = { ...start(), revision: 'r3', orders: [makeOrder('main', [glm])] }
      return { kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] }
    })
    await line.add(moveSolTo(1))
    line.takeBack(line.undo.value!.id)
    await expect.poll(() => line.undo.value?.state.kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
  })

  it.each<[string, readonly ModelStep[], EntryState['kind']]>([
    ['the save arrived', [opus, sol, glm], 'saved'],
    ['it did not', [sol, opus, glm], 'failed'],
  ])('finds out what became of a save whose answer was lost: %s', async (_, steps, kind) => {
    const server = fakeServer(start())
    server.next(() => {
      server.now = { ...start(), revision: 'r2', orders: [makeOrder('main', steps)] }
      return { kind: 'failed', message: 'network' }
    })
    expect((await createEditLine(server).add(moveSolTo(1))).kind).toBe(kind)
  })

  it('holds an edit while the settings file waits to be read in, and says when it cannot be', async () => {
    const outside = { ...start(), changedRevision: 'r1-outside' }
    const server = fakeServer(outside)
    const line = createEditLine(server)
    expect((await line.add(moveSolTo(1))).kind).toBe('held')
    server.next(() => ({ kind: 'failed', message: 'line 12' }))
    expect(await line.readFile()).toEqual({ kind: 'failed', message: 'line 12' })
    expect(server.sent).toEqual([{ revision: 'r1-outside', changes: [] }])
    server.next(() => {
      server.now = { ...start(), revision: 'r2' }
      return { kind: 'saved', revision: 'r2', undo: [], warnings: [] }
    })
    server.next(() => ({ kind: 'saved', revision: 'r3', undo: [], warnings: [] }))
    expect(await line.readFile()).toBeNull()
    expect(server.sent[2]).toMatchObject({ revision: 'r2', changes: [{ change: 'set_order' }] })
  })
})
