import { describe, expect, it } from 'vitest'
import { fakeLineServer } from '../../test-support/model-line'
import { glm, makeExample, makeKeeper, makeOrder, makeStep, opus, sol } from '../../test-support/model-settings'
import { moveStep, stepAt } from './chain-edits'
import type { Edit } from './edit'
import { createEditLine, type EditLine } from './edit-line'
import { withEdits } from './entries'
import type { ModelSettings } from './model-types'
import { removeOrder, setContextCap } from './order-edits'
import { replaceModel } from './replace-edit'
import { draftOf } from './step-draft'

const start = makeExample
const moveSol = moveStep({ kind: 'order', name: 'main' }, stepAt([sol, opus, glm], 0)!, sol, 1)

function takeBack(line: EditLine): void {
  if (line.undo.value === null) throw new Error('nothing to take back')
  line.takeBack(line.undo.value.id)
}

describe('taking a save back', () => {
  const moved = start({ revision: 'r2', orders: [makeOrder('main', [opus, sol, glm])] })

  it('sends what the server gave for it, on the newest settings', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    const undo = [{ change: 'set_order', order: 'main' }]
    server.saves(moved, undo)
    await line.add(moveSol)
    server.now = { ...moved, revision: 'r3', contextCap: null }
    server.next(() => ({ kind: 'moved_on' }))
    server.saves(start({ revision: 'r4' }))
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
    expect(server.sent.slice(1)).toEqual([{ revision: 'r2', changes: undo }, { revision: 'r3', changes: undo }])
  })

  it('does not draw a save again when taking it back brings the same revision again', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.saves(start({ revision: 'r2', contextCap: 200_000 }), ['back'])
    await line.add(setContextCap(200_000))
    // The revision is a digest of what is saved.
    server.saves(start({ revision: 'r1' }))
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
    expect(withEdits(server.held, line.entries.value).contextCap).toBe(400_000)
  })

  it('is done once when it is pressed twice', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.saves(moved, ['back'])
    await line.add(moveSol)
    server.saves(start({ revision: 'r3' }))
    takeBack(line)
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
    takeBack(line)
    expect(line.undo.value?.state.kind).toBe('done')
    expect(server.sent).toHaveLength(2)
  })

  it('waits while the settings file was changed outside, and goes on once that is read in', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.saves(moved, ['back'])
    await line.add(moveSol)
    server.next(() => { server.now = { ...moved, changedRevision: 'r2-outside' }; return { kind: 'moved_on' } })
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('held')
    expect(server.sent).toHaveLength(2)

    server.saves({ ...moved, revision: 'r3' })
    server.saves(start({ revision: 'r4' }))
    await line.readFile()
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
    expect(server.sent.at(-1)).toEqual({ revision: 'r3', changes: ['back'] })
  })

  it('asks before it writes over what somebody did to the same part since', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.saves(moved, ['back'])
    await line.add(moveSol)
    server.now = start({ revision: 'r3', orders: [makeOrder('main', [glm])] })
    server.held = server.now
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
    server.saves(start({ revision: 'r4' }))
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('done')
  })

  it('asks first as well when somebody did it before the save was read back', async () => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.next(() => {
      server.now = start({ revision: 'r3', orders: [makeOrder('main', [glm])] })
      return { kind: 'saved', revision: 'r2', undo: ['back'], warnings: [] }
    })
    await line.add(moveSol)
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
  })

  const sonnet = makeStep('claude', 'sonnet', { effort: 'high' })
  const replaced = start({ revision: 'r2', orders: [makeOrder('main', [sol, sonnet, glm]), makeOrder('review', [sonnet])] })
  const gone = start({ revision: 'r2', orders: [makeOrder('main', [sol, opus, glm])], keepers: [makeKeeper('planner', 'main', { followsDefault: true }), makeKeeper('reviewer', 'main', { followsDefault: true })] })
  it.each<[string, Edit, ModelSettings, ModelSettings]>([
    [
      'the other steps of a list a model was replaced in',
      replaceModel({ service: 'claude', model: 'opus' }, draftOf(start(), sonnet), {}),
      replaced,
      { ...replaced, revision: 'r3', orders: [makeOrder('main', [sol, sonnet]), makeOrder('review', [sonnet])] },
    ],
    [
      'the Keeper of an order that was removed',
      removeOrder('review', 'main'),
      gone,
      { ...gone, revision: 'r3', orders: [...gone.orders, makeOrder('quick', [glm])], keepers: [makeKeeper('planner', 'main', { followsDefault: true }), makeKeeper('reviewer', 'quick')] },
    ],
  ])('asks first when somebody changed %s', async (_, edit, saved, theirs) => {
    const server = fakeLineServer(start())
    const line = createEditLine(server)
    server.saves(saved, ['back'])
    await line.add(edit)
    server.now = theirs
    server.held = theirs
    takeBack(line)
    await expect.poll(() => line.undo.value?.state.kind).toBe('overtaken')
    expect(server.sent).toHaveLength(1)
  })
})
