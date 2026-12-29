import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { err, ok } from '../../lib/result'
import {
  CABLE_PASSAGES_SHOWN,
  CABLE_PASSAGES_TEXT,
  cablePassagesCountText,
  cablePassagesFailedText,
  passageOutcomeLabel,
} from '../../components/patchbay/patchbay-cable-passages'
import {
  renderPatchToml,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import { keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  connectByDrag,
  container,
  makeMockTransport,
  mountListening,
  mountRack,
  patchbayChanged,
  setUpRack,
  startEditing,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('the signals of a saved cable', () => {
  setUpRack()

  it('cancels a trace when the selected saved route or its visible scope changes', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    const [previous, next] = patch.cables
    const outsideGoal = 'g-unrelated'
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockImplementation(() => new Promise(() => {}))
    await mountRack({ ...snapshot, goalThroughput: { linkedGoalIds: [outsideGoal] } }, {
      transport: { ...makeMockTransport([]), cablePassages: read },
    })
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByRole('button', { name: '신호 추적' })) })
    const picker = rack.getByRole('combobox', { name: '통과 기록을 읽을 저장된 연결' })
    const pick = (id: string) => act(async () => { fireEvent.change(picker, { target: { value: id } }) })
    expect(read).not.toHaveBeenCalled()
    await pick(previous!.id)
    expect(read.mock.calls[0]!.slice(0, 4)).toEqual([patch.id, previous!.id, previous!.fromJack, previous!.toJack])
    await pick(next!.id)
    expect(read.mock.calls[0]![5]?.aborted).toBe(true)
    expect(read.mock.calls[1]!.slice(0, 4)).toEqual([patch.id, next!.id, next!.fromJack, next!.toJack])
    await act(async () => { fireEvent.click(rack.getByTestId('pb-filter-menu-btn')) })
    await act(async () => { fireEvent.click(rack.getByTestId(`pb-goal-chip-${outsideGoal}`)) })
    expect(read.mock.calls[1]![5]?.aborted).toBe(true)
    expect(rack.queryByTestId('pb-cable-passages')).toBeNull()
  })

  it('opens the new draft cable for editing if a wire is connected while tracing', async () => {
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>(() => new Promise(() => {}))
    const snapshot = makeFixtureSnapshot()
    await mountRack(snapshot, { transport: { ...makeMockTransport([]), cablePassages: read } })
    const rack = within(container)
    const trace = rack.getByRole('button', { name: '신호 추적' })
    await act(async () => { fireEvent.click(trace) })
    const picker = rack.getByRole('combobox', { name: '통과 기록을 읽을 저장된 연결' })
    await act(async () => { fireEvent.change(picker, { target: { value: snapshot.patches[0]!.cables[0]!.id } }) })
    await startEditing(container, 'all')
    await connectByDrag()
    expect(read.mock.calls[0]![5]?.aborted).toBe(true)
    expect(trace.getAttribute('aria-expanded')).toBe('false')
    expect(within(rack.getByTestId('patchbay-cable-strip')).getByTestId('pb-cable-gate-kind')).toHaveProperty('disabled', false)
  })

  it('preserves focus and a closed passage log when a background read recovers', async () => {
    const snapshot = makeFixtureSnapshot()
    const read = vi.fn<NonNullable<PatchbayTransport['cablePassages']>>()
      .mockResolvedValue(ok({ kind: 'lines', total: 0, waiting: null, unreadQueues: [], newest: [] }))
    const { transport, send } = await mountListening(snapshot, { current: snapshot }, undefined, { cablePassages: read })
    const rack = within(container)
    await startEditing(container)
    const trace = rack.getByRole('button', { name: '신호 추적' })
    await act(async () => { fireEvent.click(trace) })
    const picker = rack.getByRole('combobox', { name: '통과 기록을 읽을 저장된 연결' })
    expect(document.activeElement).toBe(picker)
    const id = snapshot.patches[0]!.cables[0]!.id
    await act(async () => { fireEvent.change(picker, { target: { value: id } }) })
    await waitFor(() => expect(rack.getByTestId('pb-cable-passages').textContent).toContain(CABLE_PASSAGES_TEXT.none))
    await act(async () => { fireEvent.click(rack.getByTestId('pb-cable-passages-btn')) })
    const gate = rack.getByTestId('pb-cable-gate-kind')
    gate.focus()

    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(
      err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true }))
    await send(patchbayChanged())
    await waitFor(() => expect(rack.getByTestId('patchbay-error').textContent).toContain('offline'))
    await send(patchbayChanged())
    await waitFor(() => expect(rack.queryByTestId('patchbay-error')).toBeNull())

    expect(trace.getAttribute('aria-expanded')).toBe('true')
    expect(picker).toHaveProperty('value', id)
    expect(document.activeElement).toBe(gate)
    expect(rack.queryByTestId('pb-cable-passages')).toBeNull()
    expect(read).toHaveBeenCalledTimes(1)
  })

  it('lights a cable from the turn that took its row until a read says the turn ended', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    const withTurns = (turns: PatchbayPatch['cables'][number]['turns']): PatchbaySnapshot => ({
      ...snapshot,
      patches: [{
        ...patch,
        cables: patch.cables.map((cable) => ({ ...cable, turns: cable.id === 'gate-to-review' ? turns : [] })),
      }],
    })
    const next = { current: withTurns([]) }
    const { transport, send } = await mountListening(
      withTurns([{ keeperName: 'reviewer-1', startedAt: Date.now() / 1000 - 150 }]), next)
    const lit = () => [...container.querySelectorAll<SVGGElement>('[data-at-work="true"]')].map((el) => el.dataset.cableId)
    const sayChanged = () => send(patchbayChanged())
    expect(lit()).toEqual(['gate-to-review'])
    expect(container.querySelector('[data-testid="patchbay-cable-gate-to-review"] .pb-cable-hit')?.getAttribute('aria-label'))
      .toContain('지금 작업 중: reviewer-1(2분째)')

    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual([]) })

    // Whether that turn still runs is not known while the server does not answer.
    next.current = withTurns([{ keeperName: 'reviewer-1', startedAt: Date.now() / 1000 }])
    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual(['gate-to-review']) })
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(
      err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true }))
    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual([]) })
  })

  it('takes the saved cable’s answer inside its patch over the snapshot’s for the same jack', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'done-to-r1',
      fromJack: 'addon:run1/wkbl.out.action_completed:publish_card',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
      fromJackProduced: false,
    }
    await mountRack({
      ...snap,
      outJacks: [{ jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: true }],
      patches: [{ ...snap.patches[0]!, cables: [cable] }],
    })
    expect(container.querySelector('[data-testid="patchbay-cable-done-to-r1"]')?.getAttribute('data-flow-state')).toBe('silent')
  })

  it.each(['sender', 'receiver', 'filter'] as const)('keeps a restored draft’s passage log tied to both saved jacks after a %s edit', async (edit) => {
    const snapshot = makeFixtureSnapshot()
    const draft = snapshot.patches[0]!
    const picked = draft.cables.find((c) => c.id === 'gate-to-review')!
    const change = edit === 'sender' ? { fromJack: 'utility:release-gate.out.fire' }
      : edit === 'receiver' ? { toJack: 'keeper:r-1.in.inbox' } : { whenFilter: 'has_ref:task' }
    const saved = { ...draft, cables: draft.cables.map((c) => c.id === picked.id ? { ...c, ...change } : c) }
    keepUnsavedPatch({ ...draft, toml: renderPatchToml(draft) }, false)
    const read = vi.fn(async () => ok({
      kind: 'lines' as const, total: 0, newest: [], waiting: null, unreadQueues: [],
    }))
    await mountRack({ ...snapshot, patches: [{ ...saved, toml: renderPatchToml(saved) }] }, {
      transport: { ...makeMockTransport([]), cablePassages: read },
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-cable-gate-to-review"] .pb-cable-hit')!)
    })
    const strip = within(within(container).getByTestId('patchbay-cable-strip'))
    const open = strip.queryByTestId('pb-cable-passages-btn')
    if (edit === 'filter') {
      expect(open).not.toBeNull()
      await act(async () => { fireEvent.click(open!) })
      expect(read).toHaveBeenCalledWith(draft.id, picked.id, picked.fromJack, picked.toJack,
        CABLE_PASSAGES_SHOWN, expect.anything())
    } else {
      expect(open).toBeNull()
      expect(read).not.toHaveBeenCalled()
    }
  })

  it('reads a saved cable’s passage lines only when its log is opened, and says why the log is empty', async () => {
    const asked: Array<{
      readonly patchId: string
      readonly cableId: string
      readonly fromJack: string
      readonly toJack: string
      readonly limit: number
    }> = []
    const nowSec = Date.now() / 1000
    type Answer = Awaited<ReturnType<NonNullable<PatchbayTransport['cablePassages']>>>
    let answer: Answer = ok({
      kind: 'lines',
      total: 12,
      newest: [
        { at: nowSec - 125, subjectKey: 'task-7', channelId: null, keeperName: 'reviewer-1', outcome: { kind: 'delivered' }, inQueue: false },
        {
          at: nowSec - 3700,
          subjectKey: 'task-6',
          channelId: null,
          keeperName: null,
          outcome: { kind: 'undelivered', reason: 'keeper_absent', detail: null },
          inQueue: null,
        },
      ],
      waiting: { rowCount: 0, oldestAt: null },
      unreadQueues: [],
    })
    let held: ((value: Answer) => void) | null = null
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      cablePassages: vi.fn((patchId: string, cableId: string, fromJack: string, toJack: string, limit: number) => {
        asked.push({ patchId, cableId, fromJack, toJack, limit })
        if (held === null) return Promise.resolve(answer)
        return new Promise<Answer>((resolve) => {
          held = resolve
        })
      }),
    }
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    await mountRack(snapshot, { transport })
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }
    const pickCable = async (id: string) => {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${id}"] .pb-cable-hit`)!)
      })
      expect(onRack('patchbay-cable-strip')).not.toBeNull()
    }
    const logText = () => onRack('pb-cable-passages')?.textContent ?? ''

    // Every saved cable has the log: the record holds a line for a cable into a utility too.
    await pickCable('submit-to-gate')
    expect(onRack('pb-cable-passages-btn')).not.toBeNull()

    await pickCable('gate-to-review')
    expect(onRack('pb-cable-passages')).toBeNull()
    expect(asked).toEqual([])
    await press('pb-cable-passages-btn')
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="pb-cable-passage"]')).toHaveLength(2)
    })
    const gateToReview = patch.cables.find((c) => c.id === 'gate-to-review')!
    expect(asked).toEqual([{
      patchId: patch.id,
      cableId: 'gate-to-review',
      fromJack: gateToReview.fromJack,
      toJack: gateToReview.toJack,
      limit: CABLE_PASSAGES_SHOWN,
    }])
    const rows = [...container.querySelectorAll('[data-testid="pb-cable-passage"]')].map((row) => row.textContent ?? '')
    expect(rows[0]).toContain('task-7')
    expect(rows[0]).toContain('reviewer-1')
    expect(rows[0]).toContain(passageOutcomeLabel({ kind: 'delivered' }, 'receiver')[0])
    expect(rows[0]).toContain('2분 전')
    expect(rows[1]).toContain(passageOutcomeLabel({ kind: 'undelivered', reason: 'keeper_absent', detail: null }, 'receiver')[0])
    expect(logText()).toContain(cablePassagesCountText(2, 12))

    answer = ok({ kind: 'lines', total: 0, newest: [], waiting: { rowCount: 0, oldestAt: null }, unreadQueues: [] })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(CABLE_PASSAGES_TEXT.none)
    })

    answer = ok({ kind: 'unreadable', detail: '2026-12/11.jsonl: bad json' })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(cablePassagesFailedText('2026-12/11.jsonl: bad json'))
    })

    answer = err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(cablePassagesFailedText('offline'))
    })

    // An answer that comes after the log was closed does not open it again.
    held = () => undefined
    await press('pb-cable-passages-reread')
    expect(logText()).toContain(CABLE_PASSAGES_TEXT.reading)
    const late = held
    await press('pb-cable-passages-btn')
    expect(onRack('pb-cable-passages')).toBeNull()
    await act(async () => {
      late(ok({
        kind: 'lines',
        total: 1,
        newest: [{ at: nowSec, subjectKey: 'task-9', channelId: null, keeperName: 'late', outcome: { kind: 'delivered' }, inQueue: false }],
        waiting: { rowCount: 0, oldestAt: null },
        unreadQueues: [],
      }))
      await Promise.resolve()
    })
    expect(onRack('pb-cable-passages')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-passage"]')).toBeNull()
    held = null
  })
})
