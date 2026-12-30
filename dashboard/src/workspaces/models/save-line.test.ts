import { expect, it, vi } from 'vitest'
import { fakeLineServer } from '../../test-support/model-line'
import { glm, makeAccount, makeExample, makeOrder, makeService, makeStep, opus, sol } from '../../test-support/model-settings'
import { addSteps, moveStep, stepAt } from './chain-edits'
import type { ModelSettings, ModelStep } from './model-types'
import { removeOrder, renameOrder, setContextCap } from './order-edits'
import { replaceModel } from './replace-edit'
import type { SaveAnswer } from './save'
import { createSaveLine, isUnheard, withOut, type SaveLine, type Way } from './save-line'
import { draftOf, withAdded, withModel } from './step-draft'
import { useAsSpare } from './who-uses-edits'

const MAIN = { kind: 'order', name: 'main' } as const
const luna = makeStep('codex', 'luna')
const first = makeExample()
/** The example as another save left it. */
const at = (revision: string, steps: readonly ModelStep[] = [sol, opus, glm], over: Partial<ModelSettings> = {}): ModelSettings =>
  makeExample({ revision, orders: [makeOrder('main', steps), makeOrder('review', [opus])], ...over })
const addLuna = addSteps(MAIN, [draftOf(first, luna)])
const conflict = (): SaveAnswer => ({ kind: 'moved_on' })
const lost = (): SaveAnswer => ({ kind: 'failed', message: 'network' })
const refused = (): SaveAnswer => ({ kind: 'refused', refusals: [{ code: 'order_absent', order: 'main' }] })

function begin(settings = first) {
  const server = fakeLineServer(settings)
  return { server, line: createSaveLine(server) }
}
const isSent = () => new Promise<void>((resolve) => { setTimeout(resolve) })
const mainOf = (settings: ModelSettings, line: SaveLine) => withOut(settings, line.now.value).orders[0]?.steps.map(({ model }) => model)

it('draws a change while it is out, but not over settings that have it already', async () => {
  const { server, line } = begin()
  const land = server.holds()
  const saving = line.save(addLuna)
  await isSent()
  const saved = at('r2', [sol, opus, glm, luna])
  expect(mainOf(first, line)).toEqual(['sol', 'opus', 'glm', 'luna'])
  // A notice can bring them before the answer comes.
  expect(mainOf(saved, line)).toEqual(['sol', 'opus', 'glm', 'luna'])
  land({ kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] }, saved)
  await saving
  expect(line.now.value).toBeNull()
})

it.each<[string, ModelSettings, string, readonly string[]]>([
  ['sends it again when only something else was changed', at('r2', undefined, { contextCap: 1 }), 'saved', ['r1', 'r2']],
  ['leaves it to the person when the same order was changed', at('r2', [opus]), 'overtaken', ['r1']],
  ['does not send it twice on the same revision', first, 'failed', ['r1']],
])('is told that the settings moved on, and %s', async (_, theirs, kind, revisions) => {
  const { server, line } = begin()
  server.next(() => {
    server.now = theirs
    return conflict()
  })
  server.saves(at('r3', [sol, opus, glm, luna]))
  expect((await line.save(addLuna)).kind).toBe(kind)
  expect(server.sent.map(({ revision }) => revision)).toEqual(revisions)
})

it('never retries a model listing on a different file even when the order itself is unchanged', async () => {
  const settings = makeExample({ services: [...first.services, makeService('router', [makeAccount('desk', 0)], { kind: 'API' })] })
  const { server, line } = begin(settings)
  const listed = { model: 'nova', window: 32768, takesTools: true, takesImages: null, efforts: null, thinkingSwitch: false }
  const step = withModel(settings, null, { service: 'router', model: 'nova', listed, foundOn: ['desk'] })
  const add = addSteps(MAIN, [step])
  server.next(() => {
    server.now = { ...settings, revision: 'r2' }
    return conflict()
  })
  expect((await line.save(add)).kind).toBe('gone')
  expect((await line.save(add)).kind).toBe('gone')
  expect(server.sent.map(({ revision }) => revision)).toEqual(['r1'])
  expect(line.told.value).toBeNull()
})

it('retires a copied listing even after restoring its revision and removing its original step', async () => {
  const settings = makeExample({ services: [...first.services, makeService('router', [makeAccount('desk', 0)], { kind: 'API' })] })
  const { server, line } = begin(settings)
  const source = new AbortController()
  const listed = { model: 'nova', window: 32768, takesTools: true, takesImages: null, efforts: null, thinkingSwitch: false }
  const ref = { service: 'router', model: 'nova' }
  const picked = withModel(settings, null, { ...ref, listed, listedOn: { revision: settings.revision, changed: source.signal } })
  const steps = withAdded(settings, [picked], ref, { effort: null, window: null, limit: null })
  const copied = addSteps(MAIN, steps.slice(1))
  expect(copied.draw(settings)).not.toBeNull()
  source.abort()
  expect((await line.save(copied)).kind).toBe('gone')
  expect(server.sent).toHaveLength(0)
})

it('takes a conflict as a change of file, though the next read has the revision it was sent on', async () => {
  const settings = makeExample({ services: [...first.services, makeService('router', [makeAccount('desk', 0)], { kind: 'API' })] })
  const { server, line } = begin(settings)
  const listed = { model: 'nova', window: 32768, takesTools: true, takesImages: null, efforts: null, thinkingSwitch: false }
  const pick = () => addSteps(MAIN, [withModel(settings, null, {
    service: 'router', model: 'nova', listed, listedOn: { revision: settings.revision, changed: line.fileChanged.value },
  })])
  const add = pick()
  server.next(conflict)
  expect((await line.save(add)).kind).toBe('failed')
  expect((await line.save(add)).kind).toBe('gone')
  expect(server.sent).toHaveLength(1)
  server.saves({ ...settings, revision: 'r2' })
  expect((await line.save(pick())).kind).toBe('saved')
  expect(server.sent).toHaveLength(2)
})

it('asks before it removes an order whose models somebody has changed meanwhile', async () => {
  const { server, line } = begin()
  server.next(() => {
    server.now = makeExample({ revision: 'r2', orders: [makeOrder('main', [sol, opus, glm]), makeOrder('review', [glm])] })
    return conflict()
  })
  expect((await line.save(removeOrder(first, 'review', 'main'))).kind).toBe('overtaken')
})

it('writes over what somebody else did once the person says so', async () => {
  const { server, line } = begin()
  server.next(() => {
    server.now = at('r2', [opus])
    return conflict()
  })
  await line.save(addLuna)
  server.saves(at('r3', [opus, luna]))
  expect((await line.save(addLuna)).kind).toBe('saved')
  expect(server.sent[1]).toMatchObject({ revision: 'r2', changes: [{ steps: [{ model: 'opus' }, { model: 'luna' }] }] })
})

it('reads the settings to learn what became of a save, or of taking it back, when no answer came', async () => {
  const { server, line } = begin()
  server.saves(at('r2', undefined, { contextCap: 1 }), ['back'])
  await line.save(setContextCap(1))
  server.next(() => {
    server.now = first
    return lost()
  })
  expect((await line.go('back')).kind).toBe('saved')
  server.next(() => {
    server.now = at('r3', [sol, opus, glm, luna])
    return lost()
  })
  expect((await line.save(addLuna)).kind).toBe('saved')
})

it.each<[string, ModelSettings, string]>([
  ['has it', at('r2', [sol, opus, glm, luna]), 'saved'],
  ['does not have it', first, 'failed'],
])('keeps a change out while nobody can say whether it was saved, until a read %s', async (_, there, kind) => {
  const { server, line } = begin()
  server.isAway = true
  server.next(lost)
  const saving = line.save(addLuna)
  await isSent()
  expect(isUnheard(line.now.value)).toBe(true)
  // Neither drawn as if it were saved, nor open to be sent a second time.
  expect(mainOf(first, line)).toEqual(['sol', 'opus', 'glm'])
  expect((await line.save(addLuna)).kind).toBe('failed')
  server.now = there
  server.comesBack()
  expect((await saving).kind).toBe(kind)
  expect([server.sent.length, line.now.value, line.unsaved.value === null]).toEqual([1, null, kind === 'saved'])
})

it('keeps taking a save back out in the same way', async () => {
  const { server, line } = begin()
  server.saves(at('r2', undefined, { contextCap: 1 }), ['back'])
  await line.save(setContextCap(1))
  server.isAway = true
  server.next(lost)
  const taking = line.go('back')
  await isSent()
  expect([isUnheard(line.now.value), line.told.value?.outcome]).toEqual([true, null])
  server.now = first
  server.comesBack()
  expect((await taking).kind).toBe('saved')
})

it('asks before it adds a model a second time, when the save it lost the answer of arrives late', async () => {
  const { server, line } = begin()
  server.next(lost)
  expect((await line.save(addLuna)).kind).toBe('failed')
  server.held.value = server.now = at('r2', [sol, opus, glm, luna])
  expect((await line.save(addLuna)).kind).toBe('overtaken')
  expect(server.sent).toHaveLength(1)
})

it('asks once more when the same is changed again after the person was asked', async () => {
  const { server, line } = begin()
  server.saves(at('r2', undefined, { contextCap: 1 }), ['back'])
  await line.save(setContextCap(1))
  server.held.value = server.now = at('r3', undefined, { contextCap: 2 })
  expect((await line.go('back')).kind).toBe('overtaken')
  server.held.value = server.now = at('r4', undefined, { contextCap: 3 })
  expect((await line.go('back', true)).kind).toBe('overtaken')
  server.saves(at('r5'))
  expect((await line.go('back', true)).kind).toBe('saved')
})

it('sends nothing, and offers no way back, when the settings hold it already', async () => {
  const { server, line } = begin()
  expect((await line.save(setContextCap(first.contextCap ?? null))).kind).toBe('saved')
  expect([server.sent, line.told.value]).toEqual([[], null])
})

it('sends one thing at a time', async () => {
  const { server, line } = begin()
  server.saves(at('r2', undefined, { contextCap: 1 }), ['back'])
  await line.save(setContextCap(1))
  server.saves(first)
  await Promise.all([line.go('back'), line.go('back'), line.save(addLuna), line.readFile()])
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'set_context_cap', tokens: 1 }], ['back']])
})

it('sends a key again on settings that have moved on, and not twice on the same', async () => {
  const { server, line } = begin()
  const on: string[] = []
  const done = await line.sendUndrawn(({ revision }) => {
    on.push(revision)
    server.now = at('r2')
    return Promise.resolve({ kind: 'turned_down', message: 'no key' })
  })
  expect(done).toEqual({ kind: 'failed', message: 'no key' })
  expect(on).toEqual(['r1', 'r2'])
})

it('keeps an account out until the settings say whether it was connected, when no answer came', async () => {
  const { server, line } = begin()
  server.isAway = true
  const send = vi.fn(() => Promise.resolve({ kind: 'unheard', message: 'network' } as const))
  const sending = line.sendUndrawn(send, ({ revision }) => (revision === 'r2' ? revision : null))
  await isSent()
  expect(isUnheard(line.now.value)).toBe(true)
  server.now = at('r2')
  server.comesBack()
  expect(await sending).toEqual({ kind: 'done', value: 'r2' })
  expect([send.mock.calls.length, line.now.value]).toEqual([1, null])
})

it.each([
  ['once what is out has landed', () => {}, 'done', 1],
  ['not at all when the session ends before that', (line: SaveLine) => line.clear(), 'failed', 0],
])('sends a key %s', async (_, meanwhile, kind, times) => {
  const { server, line } = begin()
  const land = server.holds()
  const saving = line.save(addLuna)
  await isSent()
  const send = vi.fn(() => Promise.resolve({ kind: 'done', value: null } as const))
  const sending = line.sendUndrawn(send)
  meanwhile(line)
  await isSent()
  expect(send).not.toHaveBeenCalled()
  land({ kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] }, at('r2', [sol, opus, glm, luna]))
  await saving
  expect((await sending).kind).toBe(kind)
  expect(send).toHaveBeenCalledTimes(times)
})

it('takes the last save back on the newest settings, and asks first when somebody changed the same since', async () => {
  const swapped = [opus, sol, glm]
  const before = stepAt([sol, opus, glm], 0)
  if (!before) throw new Error('no step')
  const { server, line } = begin()
  server.saves(at('r2', swapped), ['back'])
  await line.save(moveStep(MAIN, before, sol, 1))

  server.held.value = server.now = at('r3', [opus, sol])
  expect((await line.go('back')).kind).toBe('overtaken')
  expect(server.sent).toHaveLength(1)
  server.held.value = server.now = at('r4', swapped, { contextCap: 1 })
  server.saves(at('r5'))
  expect((await line.go('back', true)).kind).toBe('saved')
  expect(server.sent[1]).toEqual({ revision: 'r4', changes: ['back'] })
})

it('takes a save back without the yes once nobody else has changed the same any more', async () => {
  const { server, line } = begin()
  server.saves(at('r2', undefined, { contextCap: 1 }), ['back'])
  await line.save(setContextCap(1))
  server.held.value = server.now = at('r3', undefined, { contextCap: 2 })
  expect((await line.go('back')).kind).toBe('overtaken')
  server.held.value = server.now = at('r4', undefined, { contextCap: 1 })
  server.saves(at('r5'))
  expect([(await line.go('back')).kind, server.sent.at(-1)]).toEqual(['saved', { revision: 'r4', changes: ['back'] }])
})

it('asks once more when the question whether to take it back all the same was closed', async () => {
  const swapped = [opus, sol, glm]
  const { server, line } = begin()
  const before = stepAt([sol, opus, glm], 0)
  if (!before) throw new Error('no step')
  server.saves(at('r2', swapped), ['back'])
  await line.save(moveStep(MAIN, before, sol, 1))
  server.held.value = server.now = at('r3', [opus, sol])
  expect((await line.go('back')).kind).toBe('overtaken')
  line.dismissTold()
  expect([line.told.value, line.history.value.back.length]).toEqual([null, 1])
  expect([(await line.go('back')).kind, line.told.value?.outcome?.kind, server.sent.length]).toEqual(['overtaken', 'overtaken', 1])
  // Pressed again, it only shows the question again. The answer to that is said on its own.
  expect([(await line.go('back')).kind, server.sent.length]).toEqual(['overtaken', 1])
  server.saves(at('r4', [sol, opus, glm]))
  expect((await line.go('back', true)).kind).toBe('saved')
  line.dismissTold()
  expect(line.told.value).toBeNull()
})

let nth = 0
const capped = (cap: number) => at(`cap ${(nth += 1)}`, undefined, { contextCap: cap })
const ahead = ({ history: { value: { back, again } } }: SaveLine) => [back.length, again.length]

/** A line that saved the limits 1, 2 and 3 one after the other. */
async function threeCaps() {
  const { server, line } = begin()
  for (const cap of [1, 2, 3]) {
    server.saves(capped(cap), [`to ${cap - 1}`])
    await line.save(setContextCap(cap))
  }
  /** Goes that way, and has the server answer with the limit there is then and what turns it round. */
  const goes = async (way: Way, cap: number, round: readonly unknown[] | null) => {
    server.saves(capped(cap), round)
    const { kind } = await line.go(way)
    return [kind, server.sent.at(-1)?.changes]
  }
  return { server, line, goes }
}

it('goes back one save after the other, and makes them again in the order they were made', async () => {
  const { line, goes } = await threeCaps()
  expect(await goes('back', 2, ['again 3'])).toEqual(['saved', ['to 2']])
  expect(await goes('back', 1, ['again 2'])).toEqual(['saved', ['to 1']])
  expect([ahead(line), line.told.value]).toMatchObject([[1, 2], { way: 'back', outcome: { kind: 'saved' } }])
  expect(await goes('again', 2, ['back from 2'])).toEqual(['saved', ['again 2']])
  expect(await goes('again', 3, ['back from 3'])).toEqual(['saved', ['again 3']])
  expect(await goes('back', 2, ['again 3'])).toEqual(['saved', ['back from 3']])
  expect(ahead(line)).toEqual([2, 1])
})

it('has nothing left to make again once something else is saved, or once nothing says how', async () => {
  const { server, line, goes } = await threeCaps()
  await goes('back', 2, ['again 3'])
  server.saves(at('spare', undefined, { contextCap: 2, spareOrder: 'review' }), ['no spare'])
  await line.save(useAsSpare('review'))
  expect(ahead(line)).toEqual([3, 0])
  await goes('back', 2, null)
  expect(ahead(line)).toEqual([2, 0])
})

it('goes no further back than a save that nothing takes back, and no further than one the server refuses', async () => {
  const { server, line } = await threeCaps()
  server.saves(at('gone', undefined, { contextCap: 3, spareOrder: 'review' }))
  await line.save(useAsSpare('review'))
  expect([ahead(line), (await line.go('back')).kind]).toEqual([[0, 0], 'failed'])
  const other = await threeCaps()
  other.server.next(refused)
  expect([(await other.line.go('back')).kind, ahead(other.line)]).toEqual(['refused', [0, 0]])
})

it('asks at each save whether somebody has changed the same since, and only there', async () => {
  const { server, line, goes } = await threeCaps()
  await goes('back', 2, ['again 3'])
  server.held.value = server.now = capped(9)
  expect([(await line.go('back')).kind, (await line.go('again')).kind]).toEqual(['overtaken', 'overtaken'])
  expect(ahead(line)).toEqual([2, 1])
  server.held.value = server.now = capped(2)
  expect(await goes('back', 1, ['again 2'])).toEqual(['saved', ['to 1']])
})

it.each([
  ['a model that was replaced everywhere', replaceModel(first, sol, { ...draftOf(first, sol), model: 'luna' }, {}), at('r2', [{ ...sol, model: 'luna' }, opus, glm])],
  ['an order that was removed', removeOrder(first, 'review', 'main'), makeExample({ revision: 'r2', orders: [makeOrder('main', [sol, opus, glm])], keepers: [] })],
])('asks before it takes back %s, when somebody has changed that order since', async (_, edit, saved) => {
  const { server, line } = begin()
  server.saves(saved, ['back'])
  await line.save(edit)
  server.held.value = server.now = { ...saved, revision: 'r3', orders: [makeOrder('main', [glm]), makeOrder('review', [glm])] }
  expect((await line.go('back')).kind).toBe('overtaken')
})

it('does not take a new name for taken back when somebody else has made an order of the old one', async () => {
  const main = makeOrder('main', [sol, opus, glm])
  const { server, line } = begin()
  server.saves(makeExample({ revision: 'r2', orders: [main, makeOrder('fast', [opus])] }), ['back'])
  await line.save(renameOrder(first, 'review', 'fast'))
  server.held.value = server.now = makeExample({ revision: 'r3', orders: [main, makeOrder('fast', [opus]), makeOrder('review', [glm])] })
  expect((await line.go('back')).kind).toBe('overtaken')
})

it('tells a settings file that cannot be used from a server that cannot be reached', async () => {
  const { server, line } = begin(makeExample({ changedRevision: 'by-hand' }))
  expect((await line.save(addLuna)).kind).toBe('failed')
  server.next(() => ({ kind: 'turned_down', message: 'line 3' }))
  expect(await line.readFile()).toMatchObject({ kind: 'refused', refusals: [{ code: 'unreadable', message: 'line 3' }] })
  server.isAway = true
  expect((await line.readFile()).kind).toBe('failed')
  server.isAway = false
  server.saves(at('r2'))
  expect((await line.readFile()).kind).toBe('saved')
  expect(server.sent).toEqual([{ revision: 'by-hand', changes: [] }, { revision: 'by-hand', changes: [] }])
})

it('has a changed file taken in while it reads again only by a server that waits for one', async () => {
  const { server, line } = begin()
  server.now = at('r1', undefined, { changedRevision: 'by-hand' })
  await line.readAgain()
  expect([server.held.value.changedRevision, server.sent]).toEqual(['by-hand', []])
  server.now = at('r1', undefined, { changedRevision: 'by-hand', running: false })
  server.next(refused)
  await line.readAgain()
  expect(line.notTakenIn.value).toMatchObject({ file: 'by-hand', why: { kind: 'refused' } })
  server.saves(at('r2'))
  await line.readAgain()
  expect([server.sent.length, server.held.value.revision, line.notTakenIn.value]).toEqual([2, 'r2', null])
})

it('says nothing to the next session about a change of the last one', async () => {
  const { server, line } = begin()
  const land = server.holds()
  const saving = line.save(addLuna)
  await isSent()
  line.clear()
  land({ kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] })
  await saving
  expect([line.now.value, line.told.value, line.unsaved.value]).toEqual([null, null, null])
})

it('keeps the last change that was not saved until the same is changed again, or something else is saved', async () => {
  const { server, line } = begin()
  server.next(refused)
  await line.save(addLuna)
  server.next(refused)
  await line.save(useAsSpare('review'), () => true)
  expect(line.unsaved.value?.edit).toBe(addLuna)
  const land = server.holds()
  const again = line.save(addLuna)
  await isSent()
  expect(line.unsaved.value).toBeNull()
  land(refused())
  await again
  expect(line.unsaved.value?.edit).toBe(addLuna)
  server.saves(at('r2', undefined, { spareOrder: 'review' }))
  await line.save(useAsSpare('review'))
  expect(line.unsaved.value).toBeNull()
})

it('stops waiting for the next read once rereading itself answers', async () => {
  const { server, line } = begin()
  const signals: AbortSignal[] = []
  const nextRead = server.nextRead
  server.nextRead = (signal) => {
    signals.push(signal)
    return nextRead(signal)
  }
  server.next(() => {
    server.now = at('r2', [sol, opus, glm, luna])
    return lost()
  })
  expect((await line.save(addLuna)).kind).toBe('saved')
  expect(signals).toHaveLength(1)
  expect(signals[0]?.aborted).toBe(true)
  expect(server.waitingCount()).toBe(0)
})

it('stops waiting and settles an unheard save and queued account work when the session ends', async () => {
  const { server, line } = begin()
  const signals: AbortSignal[] = []
  const nextRead = server.nextRead
  server.nextRead = (signal) => {
    signals.push(signal)
    return nextRead(signal)
  }
  server.isAway = true
  server.next(lost)
  const saving = line.save(addLuna)
  await isSent()
  expect([isUnheard(line.now.value), signals[0]?.aborted, server.waitingCount()]).toEqual([true, false, 1])

  const send = vi.fn(() => Promise.resolve({ kind: 'done', value: null } as const))
  const queued = line.sendUndrawn(send)
  line.clear()

  expect([signals[0]?.aborted, server.waitingCount()]).toEqual([true, 0])
  expect(await saving).toEqual({ kind: 'failed', message: '' })
  expect(await queued).toEqual({ kind: 'failed', message: '' })
  expect(send).not.toHaveBeenCalled()

  // A later session reading settings that happen to match must not revive the dead save.
  server.now = at('r2', [sol, opus, glm, luna])
  server.comesBack()
  expect([line.now.value, line.told.value, line.unsaved.value]).toEqual([null, null, null])
})

it('stops waiting and settles an unheard account change when the session ends', async () => {
  const { server, line } = begin()
  server.isAway = true
  const sending = line.sendUndrawn(
    () => Promise.resolve({ kind: 'unheard', message: 'network' } as const),
    ({ revision }) => (revision === 'r2' ? revision : null),
  )
  await isSent()
  expect([isUnheard(line.now.value), server.waitingCount()]).toEqual([true, 1])
  line.clear()
  expect(server.waitingCount()).toBe(0)
  expect(await sending).toEqual({ kind: 'unconfirmed' })
})

it('does not treat a later session reread as saving a change from an ended session', async () => {
  const { server, line } = begin()
  let finishReread: (read: ModelSettings | null) => void = () => { throw new Error('reread not started') }
  server.reread = () => new Promise<ModelSettings | null>((resolve) => { finishReread = resolve })
  server.next(lost)
  const saving = line.save(addLuna)
  await isSent()
  line.clear()
  finishReread(at('r2', [sol, opus, glm, luna]))
  expect(await saving).toEqual({ kind: 'failed', message: '' })
  expect([server.waitingCount(), line.now.value, line.told.value, line.unsaved.value]).toEqual([0, null, null, null])
})

it('fails cleanly when waiting for the next read ends with no settings', async () => {
  const { server, line } = begin()
  server.isAway = true
  server.nextRead = () => Promise.resolve(null)
  server.next(lost)
  expect(await line.save(addLuna)).toEqual({ kind: 'failed', message: '' })
  expect(line.now.value).toBeNull()
})
