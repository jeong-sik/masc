import { describe, expect, it } from 'vitest'
import { fakeLineServer } from '../../test-support/model-line'
import { glm, makeAccount, makeExample, makeJob, makeKeeper, makeOrder, makeStep, opus, sol } from '../../test-support/model-settings'
import { setAccount } from './account-edits'
import { addSteps, moveStep, putStep, stepAt, type StepAt } from './chain-edits'
import type { Edit } from './edit'
import { createEditLine, type EditLine } from './edit-line'
import { withEdits, type EntryState } from './entries'
import { setJob } from './job-edits'
import type { ModelSettings, ModelStep } from './model-types'
import { newOrder } from './order-edits'
import { replaceModel } from './replace-edit'
import { draftOf } from './step-draft'
import { assignKeepers } from './who-uses-edits'

const MAIN = { kind: 'order', name: 'main' } as const
const luna = draftOf(makeExample(), makeStep('codex', 'luna'))

const start = makeExample
const mainOf = (settings: ModelSettings) => settings.orders[0]?.steps
const models = (steps: readonly ModelStep[] | undefined) => steps?.map((step) => step.model)
const kinds = (line: EditLine) => line.entries.value.map((entry) => entry.state.kind)

function place(steps: readonly ModelStep[], index: number): StepAt {
  const at = stepAt(steps, index)
  if (!at) throw new Error('no step')
  return at
}

const moveSolTo = (to: number) => moveStep(MAIN, place([sol, opus, glm], 0), sol, to)

/** Changes the second step of the main order. `steps` is that order as the screen shows it. */
const putOpus = (over: Partial<ReturnType<typeof draftOf>>, steps: readonly ModelStep[] = [sol, opus, glm]): Edit => {
  const step = steps[1] ?? opus
  return putStep(MAIN, place(steps, 1), draftOf(start(), step), { ...draftOf(start(), step), ...over })
}

describe('the edit line', () => {
  it('draws an edit until the settings that have it are read, and never on top of them', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    const saved = start({ revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] })
    server.next(() => {
      expect(models(mainOf(withEdits(server.held, line.entries.value)))).toEqual(['opus', 'sol', 'glm'])
      server.now = saved
      return { kind: 'saved', revision: 'r2', undo: [], warnings: [] }
    })
    await line.add(moveSolTo(1))
    expect(models(mainOf(withEdits(saved, line.entries.value)))).toEqual(['opus', 'sol', 'glm'])
  })

  it('keeps a save on the screen when the settings with it could not be read, and reads them before the next save', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    const { reread } = server
    server.saves(start({ revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] }))
    server.reread = () => Promise.resolve(null)
    await line.add(moveSolTo(1))
    server.reread = () => {
      expect(models(mainOf(withEdits(server.held, line.entries.value)))).toEqual(['opus', 'sol', 'glm'])
      return reread()
    }
    server.saves(start({ revision: 'r3' }))
    await line.add(assignKeepers(['reviewer'], 'main'))
    expect(server.sent.map((save) => save.revision)).toEqual(['r1', 'r2'])
  })

  const solAs = draftOf(start(), sol)
  it.each<[string, Edit, readonly string[]]>([
    [
      'the size of a model that a step calls already',
      putStep(MAIN, place([sol, opus, glm], 0), solAs, { ...solAs, described: { window: 200_000, tools: true } }),
      ['describe_model', 'set_order'],
    ],
    ['a Keeper that is on no order and is put on the default one', assignKeepers(['lost'], 'main'), ['assign']],
  ])('saves %s', async (_, edit, changes) => {
    const server = fakeLineServer(start({ keepers: [makeKeeper('lost', null)] }))
    server.saves(start({ revision: 'r2' }))
    await createEditLine(server).add(edit)
    expect(server.sent[0]?.changes).toMatchObject(changes.map((change) => ({ change })))
  })

  it('sends an edit again on the new settings when somebody changed another part', async () => {
    const server = fakeLineServer(start())
    server.next(() => { server.now = start({ revision: 'r2', contextCap: 200_000 }); return { kind: 'moved_on' } })
    server.saves(start({ revision: 'r3' }))
    const state = await createEditLine(server).add(moveSolTo(2))
    expect(server.sent.map((save) => save.revision)).toEqual(['r1', 'r2'])
    expect(state.kind).toBe('saved')
  })

  it('does not take a change of the default order for a change of a job that follows it', async () => {
    const server = fakeLineServer(start({ jobs: [makeJob('judge', [sol, opus, glm], { followsDefault: true })] }))
    server.next(() => {
      server.now = start({ revision: 'r2', orders: [makeOrder('main', [opus])], jobs: [makeJob('judge', [opus], { followsDefault: true })] })
      return { kind: 'moved_on' }
    })
    server.saves(start({ revision: 'r3' }))
    expect((await createEditLine(server).add(setJob('judge', { kind: 'enabled', enabled: false }))).kind).toBe('saved')
  })
})

describe('an edit that waits for the person', () => {
  it('stands on top of what somebody else did to the same order', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    const theirs = start({ revision: 'r2', orders: [makeOrder('main', [sol, opus, glm, makeStep('claude', 'sonnet')])] })
    server.next(() => { server.now = theirs; return { kind: 'moved_on' } })
    expect((await line.add(moveSolTo(1))).kind).toBe('overtaken')
    expect(models(mainOf(withEdits(theirs, line.entries.value)))).toEqual(['opus', 'sol', 'glm', 'sonnet'])

    server.saves(start({ revision: 'r3' }))
    await line.retry(line.entries.value[0]!.id)
    expect(server.sent[1]).toMatchObject({ revision: 'r2', changes: [{ steps: [{ model: 'opus' }, { model: 'sol' }, { model: 'glm' }, { model: 'sonnet' }] }] })
  })

  it.each<[string, readonly ModelStep[], readonly ModelStep[], EntryState['kind']]>([
    ['which is still the same one', [sol, opus, glm], [glm, { ...opus, effort: 'low' }], 'overtaken'],
    ['unless another step calls the model too', [sol, opus, { ...opus, effort: 'low' }], [sol, { ...opus, effort: 'low' }], 'gone'],
  ])('draws a change on a step that somebody else changed as well, %s', async (_, before, after, kind) => {
    const server = fakeLineServer(start({ orders: [makeOrder('main', before)] }))
    const line = createEditLine(server)
    server.next(() => {
      server.now = start({ revision: 'r2', orders: [makeOrder('main', after)] })
      return { kind: 'moved_on' }
    })
    expect((await line.add(putOpus({ effort: 'max' }, before))).kind).toBe(kind)
    if (kind === 'overtaken') expect(mainOf(withEdits(server.now, line.entries.value))?.map((step) => step.effort)).toEqual([null, 'max'])
  })

  it('goes out together with the correction of what it was refused for', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'refused', refusals: [{ code: 'effort_not_taken', place: { ...MAIN, step: 1 }, takes: ['low'] }] }))
    await line.add(putOpus({ effort: 'ultra' }))
    const shown = mainOf(withEdits(start(), line.entries.value)) ?? []
    expect(shown[1]?.effort).toBe('ultra')

    server.saves(start({ revision: 'r2' }))
    await line.add(putOpus({ effort: 'low' }, shown))
    expect(server.sent[1]?.changes).toMatchObject([{ change: 'set_order', steps: [{}, { effort: 'low' }, {}] }])
    expect(kinds(line)).toEqual(['saved'])
  })

  it('goes out again with what an account has to say first', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'refused', refusals: [] }))
    server.saves(start({ revision: 'r2' }))
    await line.add(moveSolTo(1))
    await line.retry(line.entries.value[0]!.id, setAccount(makeAccount('a', 0), { kind: 'max_concurrent', max: 2 }))
    expect(kinds(line)).toEqual(['saved'])
    expect(server.sent.at(-1)?.changes).toMatchObject([
      { change: 'set_order', steps: [{ model: 'opus' }, { model: 'sol' }, { model: 'glm' }] },
      { change: 'set_account', account: 'a', max_concurrent: 2 },
    ])
  })

  it('stays when something else of the same account is changed', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'failed', message: 'network' }))
    await line.add(setAccount(makeAccount('a', 0), { kind: 'label', label: 'work' }))
    server.saves(start({ revision: 'r2' }))
    await line.add(setAccount(makeAccount('a', 0), { kind: 'enabled', enabled: false }))
    expect(kinds(line)).toEqual(['failed', 'saved'])
  })

  it('still asks when the person made the next change before the question came', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => { server.now = start({ revision: 'r2', orders: [makeOrder('main', [glm, opus, sol])] }); return { kind: 'moved_on' } })
    void line.add(moveSolTo(1))
    expect((await line.add(addSteps(MAIN, [luna]))).kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
    expect(models(mainOf(withEdits(server.now, line.entries.value)))).toEqual(['glm', 'sol', 'opus', 'luna'])
  })

  it('does not hold the next change back when there is nothing left for it to change', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'refused', refusals: [{ code: 'effort_not_taken', place: { ...MAIN, step: 1 }, takes: ['low'] }] }))
    await line.add(putOpus({ effort: 'ultra' }))
    server.saves(start({ revision: 'r2', orders: [makeOrder('main', [sol, glm])] }))
    await line.add(replaceModel({ service: 'claude', model: 'opus' }, draftOf(start(), glm), {}))
    server.saves(start({ revision: 'r3' }))
    expect((await line.add(addSteps(MAIN, [luna]))).kind).toBe('saved')
    expect(server.sent.at(-1)?.changes).toMatchObject([{ steps: [{ model: 'sol' }, { model: 'glm' }, { model: 'luna' }] }])
  })

  it('does not make an order over one that somebody else gave the same name', async () => {
    const server = fakeLineServer(start())
    server.next(() => {
      server.now = start({ revision: 'r2', orders: [makeOrder('main', [sol]), makeOrder('quick', [opus])] })
      return { kind: 'moved_on' }
    })
    expect((await createEditLine(server).add(newOrder(start(), { name: 'quick', drafts: [luna], everybody: false }))).kind).toBe('gone')
  })
})

describe('a save whose answer was lost', () => {
  it.each<[string, readonly ModelStep[], EntryState['kind']]>([
    ['the save arrived', [opus, sol, glm], 'saved'],
    ['it did not', [sol, opus, glm], 'failed'],
  ])('is looked for in the settings: %s', async (_, steps, kind) => {
    const server = fakeLineServer(start())
    server.next(() => {
      server.now = start({ revision: 'r2', orders: [makeOrder('main', steps)] })
      return { kind: 'failed', message: 'network' }
    })
    expect((await createEditLine(server).add(moveSolTo(1))).kind).toBe(kind)
  })

  it('is neither drawn nor made a second time when it arrives later', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => ({ kind: 'failed', message: 'timeout' }))
    await line.add(addSteps(MAIN, [luna]))
    server.now = start({ revision: 'r2', orders: [makeOrder('main', [sol, opus, glm, makeStep('codex', 'luna')])] })
    server.held = server.now
    expect(models(mainOf(withEdits(server.held, line.entries.value)))).toEqual(['sol', 'opus', 'glm', 'luna'])
    expect((await line.retry(line.entries.value[0]!.id)).kind).toBe('saved')
    expect(server.sent).toHaveLength(1)
  })
})

it('holds an edit while the settings file waits to be read in, and says when it cannot be', async () => {
  const server = fakeLineServer(start({ changedRevision: 'r1-outside' }))
  const line = createEditLine(server)
  expect((await line.add(moveSolTo(1))).kind).toBe('held')
  server.next(() => ({ kind: 'failed', message: 'line 12' }))
  expect(await line.readFile()).toEqual({ kind: 'failed', message: 'line 12' })
  expect(server.sent).toEqual([{ revision: 'r1-outside', changes: [] }])
  server.saves(start({ revision: 'r2' }))
  server.saves(start({ revision: 'r3' }))
  expect(await line.readFile()).toBeNull()
  expect(server.sent[2]).toMatchObject({ revision: 'r2', changes: [{ change: 'set_order' }] })
})
