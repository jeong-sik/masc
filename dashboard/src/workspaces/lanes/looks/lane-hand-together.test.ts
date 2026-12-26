import { describe, expect, it, vi } from 'vitest'
import { ok } from '../../../lib/result'
import { DESK, desk, DRAFT, FILED, flow, inbox, line } from './lane-desk.test-fixture'

const A = { kind: 'flow', id: 'a' } as const
const one = (id: string) => flow(id, [line('one', DRAFT, inbox('lee'))])

describe('two flows that change at once', () => {
  it('each keep what came of them: a refusal stays beside a success, and a way back beside a refusal', async () => {
    const { moves, savePatch, holdSave } = desk([one('a'), one('b')])
    const letGo = holdSave()
    moves.switchFlow('a', false)
    savePatch.mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'full' }))
    moves.connect({ kind: 'flow', id: 'b' }, 'kim')
    await vi.waitFor(() => { expect(moves.words.peek().map(({ flow: about, tone }) => [about?.id, tone])).toEqual([['b', 'refused']]) })
    letGo()
    await vi.waitFor(() => {
      expect(moves.words.peek().map(({ flow: about, tone }) => [about?.id, tone])).toEqual([['b', 'refused'], ['a', 'done']])
    })
    moves.connect({ kind: 'flow', id: 'b' }, 'nobody')
    expect(moves.words.peek().find(({ flow: about }) => about?.id === 'a')?.undo).not.toBeNull()
  })
})

describe('a switch that is pressed again before the server answered', () => {
  it('ends where the hand left it', async () => {
    const { moves, stored, holdSave, savePatch } = desk([one('a')])
    const letGo = holdSave()
    moves.switchFlow('a', false)
    moves.switchFlow('a', true)
    expect(moves.switching.peek().get('a')).toBe(true)
    expect(moves.words.peek()).toEqual([])
    letGo()
    await vi.waitFor(() => { expect(moves.switching.peek().size).toBe(0) })
    expect(stored.get('a')?.enabled).toBe(true)
    expect(savePatch).toHaveBeenCalledTimes(2)
  })

  it('saves once when it comes back to where the save puts it', async () => {
    const { moves, stored, holdSave, savePatch, settled } = desk([one('a')])
    const letGo = holdSave()
    for (const on of [false, true, false]) moves.switchFlow('a', on)
    letGo()
    await settled()
    expect(moves.switching.peek().size).toBe(0)
    expect(stored.get('a')?.enabled).toBe(false)
    expect(savePatch).toHaveBeenCalledTimes(1)
  })

  it('goes back when the server did not take it, and is not tried again', async () => {
    const { moves, savePatch, settled, said } = desk([one('a')])
    savePatch.mockImplementationOnce(async () => ok({ kind: 'authority_denied', reason: 'no' }))
    for (const on of [false, true]) moves.switchFlow('a', on)
    await settled()
    expect(said()?.tone).toBe('refused')
    expect(moves.switching.peek().size).toBe(0)
    expect(savePatch).toHaveBeenCalledTimes(1)
  })
})

describe('a Keeper that went away', () => {
  it('gets no line, also when its question was open', async () => {
    const { moves, keepers, reread, answer, said, savePatch } = desk([flow('a', [line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee'))])])
    moves.connect(A, 'kim')
    keepers.delete('kim')
    await reread()
    answer(DRAFT)
    expect(said()?.tone).toBe('refused')
    expect(moves.refusal(A, 'kim')).not.toBeNull()
    expect(savePatch).not.toHaveBeenCalled()
  })
})

describe('two senders of one Keeper', () => {
  it('are taken out one by one', async () => {
    const other = 'domain:tasks'
    const { moves, lines, settled } = desk([flow('a', [
      line('one', DRAFT, inbox('lee')), line('two', FILED, inbox('lee')), line('three', `${other}.out.task_done`, inbox('lee')),
    ])])
    moves.unplug('a', other, 'keeper:lee')
    expect(moves.question.peek()).toBeNull()
    await settled()
    expect(lines('a')?.map(([id]) => id)).toEqual(['one', 'two'])
    moves.unplug('a', DESK, 'keeper:lee')
    expect(moves.question.peek()?.options.map(({ id }) => id)).toEqual(['one', 'two'])
  })
})

describe('the version a move goes over', () => {
  it('is the one that was saved, also where the flows could not be read again', async () => {
    const { moves, cutOff, lines, settled, said } = desk([one('a')])
    cutOff()
    moves.connect(A, 'kim')
    await settled()
    moves.dismissWords(said()?.id ?? 0)
    moves.connect(A, 'park')
    await settled()
    expect(said()?.tone).toBe('done')
    expect(lines('a')?.map((cable) => cable[2])).toEqual([inbox('lee'), inbox('kim'), inbox('park')])
  })

  it('is nothing to go back over once the flow was deleted elsewhere', async () => {
    const { moves, stored, reread, settled, said } = desk([one('a')])
    moves.connect(A, 'kim')
    await settled()
    expect(said()?.undo).not.toBeNull()
    stored.delete('a')
    await reread()
    expect(said()?.undo).toBeNull()
  })
})
