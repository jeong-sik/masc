import { afterEach, describe, expect, it, vi } from 'vitest'
import { sessionEpoch } from '../../../core/auth'
import { ok } from '../../../lib/result'
import { shellToasts } from '../../../shell/shell-state'
import { forgetUnsavedPatch, keepUnsavedPatch } from '../../../patchbay/patchbay-drafts'
import { DESK, desk, DRAFT, FILED, flow, inbox, line, ownedBy, readDocument, TEAM_ALL } from './lane-desk.test-fixture'
import { laneMovesFor } from './lane-hand'

afterEach(() => { forgetUnsavedPatch() })

describe('connect from a flow', () => {
  it('saves one more line that wakes and filters like the line beside it', async () => {
    const beside = line('one', DRAFT, inbox('lee'), { wake: 'CARRY', whenFilter: 'has_ref:task', gate: 'approval_clear' })
    const { moves, said, stored, savePatch, settled } = desk([flow('a', [beside])])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    expect(moves.laying.peek()).toEqual([{ flow: 'a', keeper: 'kim' }])
    await settled()
    expect(savePatch.mock.calls[0]?.slice(2)).toEqual([false, 'a@1'])
    expect(stored.get('a')?.cables[0]).toMatchObject({ id: 'one', toJack: inbox('lee') })
    expect(stored.get('a')?.cables[1]).toMatchObject({
      fromJack: DRAFT, toJack: inbox('kim'), wake: 'CARRY', whenFilter: 'has_ref:task', gate: 'approval_clear',
    })
    expect(moves.laying.peek()).toEqual([])
    expect(said()?.tone).toBe('done')
  })

  it('asks which event, and saves nothing before the answer', async () => {
    const { moves, lines, savePatch, answer, optionIds, settled } = desk([
      flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))]),
    ])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    expect(optionIds()).toEqual([DRAFT, FILED])
    expect(savePatch).not.toHaveBeenCalled()
    answer(FILED)
    expect(moves.question.peek()).toBeNull()
    await settled()
    expect(lines('a')?.at(-1)?.slice(1)).toEqual([FILED, inbox('kim'), 'NOW'])
  })

  it('asks how to wake only when the lines of the event disagree', async () => {
    const { moves, lines, answer, optionIds, settled } = desk([
      flow('a', [line('one', DRAFT, inbox('lee')), line('two', DRAFT, inbox('park'), { wake: 'STEER' })]),
    ])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    const ids = optionIds()
    expect(ids).toHaveLength(2)
    answer(ids?.[1] ?? '')
    await settled()
    expect(lines('a')?.at(-1)?.slice(1)).toEqual([DRAFT, inbox('kim'), 'STEER'])
  })

  it.each([true, false])('copies the chosen author exclusion (%s) after the cables change order', async (excludeActor) => {
    const event = 'domain:tasks.out.task_done'
    const first = line('one', event, inbox('lee'), { excludeActor: !excludeActor })
    const next = line('two', event, inbox('park'), { excludeActor })
    const { moves, savePatch, stored, write, reread, answer, settled } = desk([flow('a', [first, next])])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    const [other, chosen] = moves.question.peek()?.options ?? []
    if (!other || !chosen) throw new Error('the two rules need a choice')
    expect(other.detail).not.toEqual(chosen.detail)
    expect(savePatch).not.toHaveBeenCalled()
    write(flow('a', [next, first]))
    await reread()
    answer(chosen.id)
    await settled()
    expect(stored.get('a')?.cables.at(-1)).toMatchObject({ fromJack: event, toJack: inbox('kim'), excludeActor })
  })

  it('refuses a delivery choice removed while the question was open', async () => {
    const one = line('one', DRAFT, inbox('lee'))
    const two = line('two', DRAFT, inbox('park'), { excludeActor: true })
    const { moves, savePatch, write, reread, answer, optionIds, said } = desk([flow('a', [one, two])])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    const chosen = optionIds()?.[1]
    if (!chosen) throw new Error('no second rule')
    write(flow('a', [one, { ...two, excludeActor: false }]))
    await reread()
    answer(chosen)
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('uses one rule for equivalent always-open gates and unfiltered events', async () => {
    const { moves, stored, settled } = desk([flow('a', [
      line('one', DRAFT, inbox('lee')),
      line('two', DRAFT, inbox('park'), { gate: 'true', whenFilter: '' }),
    ])])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    expect(moves.question.peek()).toBeNull()
    await settled()
    expect(stored.get('a')?.cables.at(-1)).toMatchObject({ fromJack: DRAFT, toJack: inbox('kim') })
  })

  it('leaves from the gate and not from the event before it', async () => {
    const gate = { id: 'pass', kind: 'GATE', gate: 'approval_clear', branches: [], outJacks: [] } as const
    const { moves, savePatch, settled } = desk([
      flow('a', [line('one', DRAFT, 'utility:pass.in.trigger'), line('two', 'utility:pass.out.fire', inbox('lee'))], { utilities: [gate] }),
    ])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    expect(readDocument('a', savePatch.mock.calls[0]?.[1] ?? '').cables.at(-1)?.fromJack).toBe('utility:pass.out.fire')
  })

  it('puts the line away when the question is left', () => {
    const { moves, savePatch } = desk([flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))])])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    const left = moves.question.peek()
    left?.cancel()
    left?.answer([DRAFT])
    expect(moves.question.peek()).toBeNull()
    expect(moves.laying.peek()).toEqual([])
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('does not take the event that is left for the one that was chosen', async () => {
    const { moves, said, write, reread, savePatch, answer } = desk([
      flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))]),
    ])
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    write(flow('a', [line('one', DRAFT, inbox('lee'))]))
    await reread()
    answer(FILED)
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
  })
})

describe('connect from a sender', () => {
  it('goes into the flow that carries the event', async () => {
    const { moves, lines, answer, optionIds, settled } = desk([
      flow('a', [line('one', DRAFT, inbox('lee'))]), flow('b', [line('one', 'domain:tasks.out.task_done', inbox('lee'))]),
    ])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    expect(optionIds()).toEqual([DRAFT, FILED])
    answer(DRAFT)
    await settled()
    expect(lines('a')).toHaveLength(2)
    expect(lines('b')).toHaveLength(1)
  })

  it('asks which flow when several carry the event', async () => {
    const { moves, lines, answer, optionIds, settled } = desk([
      flow('a', [line('one', DRAFT, inbox('lee'))]), flow('b', [line('one', DRAFT, inbox('park'))]),
    ])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    answer(DRAFT)
    expect(optionIds()).toEqual(['a', 'b'])
    answer('b')
    await settled()
    expect(lines('a')).toHaveLength(1)
    expect(lines('b')).toHaveLength(2)
  })

  function choosingDraftFlow() {
    const room = desk([
      flow('a', [line('one', DRAFT, inbox('lee'))]),
      flow('b', [line('two', DRAFT, inbox('park'))]),
      flow('c', [line('three', FILED, inbox('kim'))]),
    ])
    room.moves.connect({ kind: 'sender', key: DESK }, 'kim')
    expect(room.optionIds()).toEqual(['a', 'b'])
    return room
  }

  it('refuses a flow answer when another flow has taken the only available event', async () => {
    const { write, reread, answer, said, savePatch } = choosingDraftFlow()
    write(flow('c', [line('three', DRAFT, inbox('kim'))]))
    await reread()
    answer('a')
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('keeps the original event when another event becomes available during the flow choice', async () => {
    const { write, reread, answer, settled, stored } = choosingDraftFlow()
    write(flow('c', [line('three', FILED, inbox('lee'))]))
    await reread()
    answer('b')
    await settled()
    expect(stored.get('b')?.cables[1]).toMatchObject({ fromJack: DRAFT, toJack: inbox('kim') })
  })

  it('does not replace a disappearing flow choice with a new flow', async () => {
    const { moves, stored, answer, reread, optionIds, savePatch, said } = desk([
      flow('a', [line('one', DRAFT, inbox('lee'))]), flow('b', [line('two', DRAFT, inbox('park'))]),
    ])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    answer(DRAFT)
    expect(optionIds()).toContain('b')
    stored.clear()
    await reread()
    answer('b')
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
    expect(stored.size).toBe(0)
  })

  it('starts a flow that is on for a sender without one, and undo deletes it', async () => {
    const { moves, said, stored, savePatch, deletePatch, answer, settled } = desk([])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    expect(savePatch).not.toHaveBeenCalled()
    answer(FILED)
    await settled()
    const [made] = [...stored.values()]
    expect(made).toMatchObject({ enabled: true, cables: [{ fromJack: FILED, toJack: inbox('kim') }] })
    said()?.undo?.()
    await vi.waitFor(() => { expect(stored.size).toBe(0) })
    expect(deletePatch).toHaveBeenCalledWith(made?.id, made?.revision)
  })

  it('does not confirm an undo from absence alone after losing the delete response', async () => {
    const { moves, said, stored, deletePatch, answer, settled } = desk([])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    answer(FILED)
    await settled()
    const lost = { kind: 'network', status: null, code: null, message: 'offline', retryable: true } as const
    deletePatch.mockImplementationOnce(async id => {
      stored.delete(id)
      return { ok: false, error: lost }
    })
    said()?.undo?.()
    await vi.waitFor(() => expect(deletePatch).toHaveBeenCalled())
    await settled()
    expect(said()).toMatchObject({ tone: 'refused', why: lost.message, undo: null })
  })

  it('takes the next id when somebody took the first one meanwhile', async () => {
    const { moves, said, stored, write, answer, settled } = desk([])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    write(flow('trigger-flow-1', []))
    answer(DRAFT)
    await settled()
    expect(said()?.tone).toBe('done')
    expect(stored.get('trigger-flow-1')?.cables).toEqual([])
    expect(stored.size).toBe(2)
  })
})

describe('move', () => {
  it('moves the ticked lines in one save, each with its id and wake', async () => {
    const { moves, lines, savePatch, answer, optionIds, settled } = desk([flow('a', [
      line('one', DRAFT, inbox('lee'), { wake: 'CARRY' }), line('two', FILED, inbox('lee')), line('three', DRAFT, inbox('park')),
    ])])
    moves.move('a', 'keeper:lee', 'kim')
    expect(moves.question.peek()?.confirm).not.toBeNull()
    expect(optionIds()).toEqual(['one', 'two'])
    answer('one')
    await settled()
    expect(savePatch).toHaveBeenCalledTimes(1)
    expect(lines('a')).toEqual([
      ['one', DRAFT, inbox('kim'), 'CARRY'], ['two', FILED, inbox('lee'), 'NOW'], ['three', DRAFT, inbox('park'), 'NOW'],
    ])
  })

  it('has no line for a member that is reached through its group', () => {
    const { moves, said, savePatch } = desk([flow('a', [line('one', DRAFT, TEAM_ALL)])])
    moves.move('a', 'keeper:kim', 'lee')
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('never moves a line whose event stays with its Keeper', () => {
    const { moves, said, savePatch } = desk([flow('a', [
      line('in', 'keeper:lee.out.connector_message', 'keeper:lee.in.connector_turn'),
      line('out', 'keeper:lee.out.connector_answer', 'keeper:lee.in.connector_reply'),
      line('call', 'keeper:lee.out.owner_mention', inbox('lee')),
      line('tool', 'keeper:lee.out.tool_input', 'keeper:lee.in.tool_run', { judge: 'careful' }),
    ], { operatorAuthority: true })])
    moves.move('a', 'keeper:lee', 'kim')
    expect(said()?.tone).toBe('refused')
    expect(moves.question.peek()).toBeNull()
    expect(savePatch).not.toHaveBeenCalled()
  })
})

describe('move of several lines', () => {
  it('says that a line stayed when the Keeper may not have it', async () => {
    const both = [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))]
    const { moves, said, lines, settled } = desk([flow('a', [...both, line('three', FILED, inbox('kim'))])])
    moves.move('a', 'keeper:lee', 'kim')
    await settled()
    expect(lines('a')?.map((cable) => [cable[0], cable[2]])).toEqual([['one', inbox('kim')], ['two', inbox('lee')], ['three', inbox('kim')]])
    const partly = said()?.text
    const whole = desk([flow('a', both.slice(0, 1))])
    whole.moves.move('a', 'keeper:lee', 'kim')
    await whole.settled()
    expect(partly).not.toBe(whole.said()?.text)
  })
})

describe('unplug', () => {
  it('takes out the ticked lines that end at the module and keeps the others', async () => {
    const { moves, said, lines, savePatch, answer, optionIds, settled } = desk([flow('a', [
      line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee')), line('three', DRAFT, inbox('kim')),
    ])])
    moves.unplug('a', DESK, 'keeper:lee')
    expect(optionIds()).toEqual(['one', 'two'])
    answer('two')
    await settled()
    expect(savePatch).toHaveBeenCalledTimes(1)
    expect(lines('a')?.map(([id]) => id)).toEqual(['one', 'three'])
    expect(said()).toMatchObject({ at: { kind: 'flow', id: 'a' }, tone: 'done' })
  })

  it('takes out an only line without a question, and undo puts it back', async () => {
    const { moves, said, lines, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    moves.unplug('a', DESK, 'keeper:lee')
    expect(moves.question.peek()).toBeNull()
    await settled()
    expect(lines('a')).toEqual([])
    said()?.undo?.()
    await vi.waitFor(() => { expect(lines('a')).toHaveLength(1) })
  })

  it('keeps the gate and the event it lets through, so that the next line goes behind it again', async () => {
    const gate = { id: 'pass', kind: 'GATE', gate: 'approval_clear', branches: [], outJacks: [] } as const
    const { moves, stored, lines, settled } = desk([flow('a', [
      line('one', DRAFT, 'utility:pass.in.trigger'), line('two', 'utility:pass.out.fire', inbox('lee')),
    ], { utilities: [gate] })])
    moves.unplug('a', 'utility:pass', 'keeper:lee')
    await settled()
    // The made-up server keeps the lines only.
    const kept = stored.get('a')
    if (kept !== undefined) stored.set('a', { ...kept, utilities: [gate] })
    const again = desk([...stored.values()])
    again.moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await again.settled()
    expect(lines('a')).toHaveLength(1)
    expect(again.lines('a')?.[1]?.slice(1, 3)).toEqual(['utility:pass.out.fire', inbox('kim')])
  })

  it('leaves the lines as they are when the question is left, and takes none that went meanwhile', async () => {
    const { moves, said, write, reread, savePatch, answer } = desk([flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))])])
    moves.unplug('a', DESK, 'keeper:lee')
    moves.question.peek()?.cancel()
    expect(moves.question.peek()).toBeNull()
    moves.unplug('a', DESK, 'keeper:lee')
    write(flow('a', [line('two', FILED, inbox('lee'))]))
    await reread()
    answer('one')
    expect(said()?.tone).toBe('refused')
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('does not call a member its line leaves out one that the group receives for', () => {
    const refusal = (members: string[] | null) => {
      const { moves, said } = desk([flow('a', [line('one', DRAFT, TEAM_ALL, { members })])])
      moves.unplug('a', DESK, 'keeper:kim')
      expect(said()?.tone).toBe('refused')
      return said()?.text
    }
    const throughGroup = refusal(null)
    expect(refusal(['kim'])).toBe(throughGroup)
    expect(refusal(['min'])).not.toBe(throughGroup)
  })

  it('has no line to take from a member that is reached through its group', () => {
    const { moves, said, savePatch } = desk([flow('a', [line('one', DRAFT, TEAM_ALL)])])
    moves.unplug('a', DESK, 'keeper:kim')
    expect(said()).toMatchObject({ tone: 'refused' })
    expect(savePatch).not.toHaveBeenCalled()
  })
})

describe('undo', () => {
  it('rechecks permission for the actual mutation even if the revision did not change', async () => {
    for (const create of [true, false]) {
      const { moves, said, stored, savePatch, deletePatch, settled, answer, reread } =
        desk(create ? [] : [flow('a', [line('one', DRAFT, inbox('lee'))])])
      if (create) {
        moves.connect({ kind: 'sender', key: DESK }, 'kim')
        answer(FILED)
      } else moves.switchFlow('a', false)
      await settled()
      const undo = said()?.undo
      const [made] = stored.values()
      if (made === undefined || !undo) throw new Error('no saved flow to undo')
      stored.set(made.id, { ...made, access: { editable: create, deletable: !create, owner: null } })
      await reread()
      expect(said()?.undo).toBeNull()
      savePatch.mockClear()
      undo()
      expect(savePatch).not.toHaveBeenCalled()
      expect(deletePatch).not.toHaveBeenCalled()
      expect(stored.get(made.id)?.enabled).toBe(made.enabled)
    }
  })

  it('puts back the flow as it was, over the version the save returned', async () => {
    const { moves, said, lines, savePatch, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    moves.move('a', 'keeper:lee', 'kim')
    await settled()
    said()?.undo?.()
    await vi.waitFor(() => { expect(lines('a')).toEqual([['one', DRAFT, inbox('lee'), 'NOW']]) })
    expect(savePatch.mock.calls[1]?.[3]).toBe('a@2')
    await settled()
    expect(said()).toMatchObject({ tone: 'done', undo: null })
  })

  it('is gone once the flow changed elsewhere', async () => {
    const { moves, said, stored, write, reread, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    moves.switchFlow('a', false)
    await settled()
    expect(stored.get('a')?.enabled).toBe(false)
    expect(said()?.undo).not.toBeNull()
    write(flow('a', []))
    await reread()
    expect(said()?.undo).toBeNull()
  })
})

describe('what stops a save', () => {
  it('draws the newest flow and says so when somebody saved first', async () => {
    const { moves, said, write, read, lines, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    write(flow('a', [line('one', DRAFT, inbox('park'))]))
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    const conflict = said()
    expect(conflict).toMatchObject({ tone: 'refused', undo: null })
    expect(lines('a')).toEqual([['one', DRAFT, inbox('park'), 'NOW']])
    expect(read().patches[0]?.revision).toBe('a@2')
  })

  it('keeps the actual refusal when another write lands before the reread', async () => {
    const { moves, said, savePatch, write, lines, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    savePatch.mockImplementationOnce(async () => {
      write(flow('a', [line('one', DRAFT, inbox('park'))]))
      return ok({ kind: 'validation_failure', reason: 'loop' })
    })
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    expect(lines('a')).toEqual([['one', DRAFT, inbox('park'), 'NOW']])
    expect(said()).toMatchObject({ tone: 'refused', why: 'loop', undo: null })
  })

  it('counts a save whose answer was lost as done when the flow that is read holds it', async () => {
    const { moves, said, savePatch, write, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    savePatch.mockImplementationOnce(async (id, toml) => {
      write(readDocument(id, toml))
      return { ok: false, error: { kind: 'network', status: null, code: null, message: 'lost', retryable: true } }
    })
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    expect(said()?.tone).toBe('done')
    expect(said()?.undo).not.toBeNull()
  })

  it('keeps a transport error separate from an unreadable result', async () => {
    const { moves, said, savePatch, cutOff, settled } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    const lost = { ok: false, error: { kind: 'network', status: null, code: null, message: 'lost', retryable: true } } as const
    savePatch.mockResolvedValue(lost)
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    expect(said()).toMatchObject({ tone: 'refused', why: lost.error.message, undo: null })
    moves.dismissWords(said()?.id ?? 0)
    cutOff()
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await settled()
    expect(said()).toMatchObject({ tone: 'refused', why: null, undo: null })
  })

  it('says nothing to the person who signed in meanwhile', async () => {
    const { moves, said, savePatch } = desk([flow('a', [line('one', DRAFT, inbox('lee'))])])
    savePatch.mockImplementationOnce(async () => {
      sessionEpoch.value += 1
      return ok({ kind: 'authority_denied', reason: 'no' })
    })
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    await vi.waitFor(() => { expect(moves.laying.peek()).toEqual([]) })
    expect(said()).toBeNull()
  })

  it('saves a flow once at a time, and other flows meanwhile', async () => {
    const { moves, said, lines, holdSave, settled } = desk([
      flow('a', [line('one', DRAFT, inbox('lee'))]), flow('b', [line('one', FILED, inbox('lee'))]),
    ])
    const letGo = holdSave()
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    expect(moves.refusal({ kind: 'flow', id: 'a' }, 'park')).not.toBeNull()
    moves.connect({ kind: 'flow', id: 'a' }, 'park')
    expect(said()?.tone).toBe('refused')
    moves.connect({ kind: 'flow', id: 'b' }, 'park')
    await settled()
    expect(lines('b')).toHaveLength(2)
    expect(lines('a')).toHaveLength(1)
    letGo()
    await vi.waitFor(() => { expect(moves.laying.peek()).toEqual([]) })
    expect(lines('a')?.map((cable) => cable[2])).toEqual([inbox('lee'), inbox('kim')])
    expect(moves.refusal({ kind: 'flow', id: 'a' }, 'park')).toBeNull()
  })

  it('saves nothing over unsaved edits on the rack', () => {
    const edited = flow('a', [line('one', DRAFT, inbox('lee'))])
    const { moves, savePatch } = desk([edited])
    keepUnsavedPatch({ ...edited, name: '고치는 중' }, false)
    expect(moves.refusal({ kind: 'flow', id: 'a' }, 'kim')).not.toBeNull()
    moves.connect({ kind: 'flow', id: 'a' }, 'kim')
    moves.switchFlow('a', false)
    expect(savePatch).not.toHaveBeenCalled()
    forgetUnsavedPatch()
    expect(moves.refusal({ kind: 'flow', id: 'a' }, 'kim')).toBeNull()
  })
})

describe('a look that goes while a flow is saved', () => {
  const A = { kind: 'flow', id: 'a' } as const
  const one = () => [flow('a', [line('one', DRAFT, inbox('lee'))])]
  const toasts = () => shellToasts.peek().map(({ tone }) => tone)

  it('is told by the shell what came of it', async () => {
    const { moves, said, holdSave, leave, lines, loadSnapshot } = desk(one())
    const letGo = holdSave()
    const before = toasts().length
    moves.connect(A, 'kim')
    leave()
    letGo()
    await vi.waitFor(() => { expect(toasts()).toHaveLength(before + 1) })
    expect(toasts().at(-1)).toBe('success')
    expect(said()).toBeNull()
    expect(lines('a')).toHaveLength(2)
    // Nobody else on the page reads for it, so it has read the newest flows itself.
    expect(loadSnapshot).toHaveBeenCalledTimes(1)
    expect(moves.refusal(A, 'kim')).not.toBeNull()
  })

  it('lets the tab read again too, so that nobody comes back to the flows from before the save', async () => {
    const { moves, holdSave, leave } = desk(one())
    leave()
    const reread = vi.fn(async () => false)
    const goes = moves.join(reread)
    const letGo = holdSave()
    moves.connect(A, 'kim')
    goes()
    expect(reread).not.toHaveBeenCalled()
    letGo()
    await vi.waitFor(() => { expect(moves.laying.peek()).toEqual([]) })
    expect(reread).toHaveBeenCalledTimes(1)
  })

  it('is told by the shell that it was refused', async () => {
    const { moves, holdSave, leave, write } = desk(one())
    const letGo = holdSave()
    moves.connect(A, 'kim')
    leave()
    write(flow('a', [line('one', DRAFT, inbox('park'))]))
    letGo()
    await vi.waitFor(() => { expect(toasts().at(-1)).toBe('error') })
  })

  it('finds its line on the way and its flow held when it comes back, and then hears the end itself', async () => {
    const { moves, said, holdSave, leave, join, settled, lines } = desk(one())
    const letGo = holdSave()
    const before = shellToasts.peek()
    moves.connect(A, 'kim')
    leave()
    join()
    expect(moves.laying.peek()).toEqual([{ flow: 'a', keeper: 'kim' }])
    expect(moves.refusal(A, 'park')).not.toBeNull()
    letGo()
    await settled()
    expect(said()).toMatchObject({ tone: 'done' })
    expect(shellToasts.peek()).toBe(before)
    moves.dismissWords(said()?.id ?? 0)
    moves.connect(A, 'park')
    await settled()
    expect(said()?.tone).toBe('done')
    expect(lines('a')).toHaveLength(3)
  })

  it('does not wait for a read that its room will never end', async () => {
    const { moves, said, leave, settled, transport } = desk(one())
    leave()
    const goes = moves.join(() => new Promise(() => {}))
    moves.connect(A, 'kim')
    await vi.waitFor(() => { expect(transport.savePatch).toHaveBeenCalled() })
    goes()
    await vi.waitFor(() => { expect(moves.laying.peek()).toEqual([]) })
    moves.join(async () => false)
    moves.connect(A, 'kim')
    await settled()
    expect(said()?.tone).toBe('refused')
  })

  it('takes its open question along', () => {
    const { moves, leave, savePatch } = desk([flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))])])
    moves.connect(A, 'kim')
    const asked = moves.question.peek()
    leave()
    expect([moves.question.peek(), moves.laying.peek()]).toEqual([null, []])
    asked?.answer([DRAFT])
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('leaves its moves to the same person only', () => {
    const { transport } = desk([])
    const mine = laneMovesFor(transport)
    expect(laneMovesFor(transport)).toBe(mine)
    sessionEpoch.value += 1
    expect(laneMovesFor(transport)).not.toBe(mine)
  })
})

describe('a flow that is off and belongs to somebody else', () => {
  it('does not stand in the way of a line from its sender', async () => {
    const { moves, said, stored, settled } = desk([flow('theirs', [line('one', DRAFT, inbox('kim'))], { ...ownedBy('you'), enabled: false })])
    moves.connect({ kind: 'sender', key: DESK }, 'kim')
    moves.question.peek()?.answer([DRAFT])
    await settled()
    expect(said()?.tone).toBe('done')
    expect(stored.size).toBe(2)
  })
})
