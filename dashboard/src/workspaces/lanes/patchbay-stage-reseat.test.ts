// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import type { ApiError } from '../../core/transport'
import { h } from '../../lib/html'
import { ok, type Result } from '../../lib/result'
import { renderPatchToml, type PatchbayCable, type PatchbayPatch, type PatchbayRackLayout } from '../../patchbay/patchbay-model'
import type { DraftViewOutcome, PatchbayDraftDocument } from '../../patchbay/patchbay-relay'
import type { SeatOccupant } from './patchbay-stage-reseat'
import { PatchbayStageView, type PatchbayStageViewProps } from './patchbay-stage-view'

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null }
}

function patchOf(id: string, cables: readonly PatchbayCable[], layout: PatchbayRackLayout): PatchbayPatch {
  const base: PatchbayPatch = {
    id,
    name: id,
    description: '',
    enabled: false,
    operatorAuthority: false,
    archetype: null,
    cover: null,
    toml: '',
    walks: [],
    utilities: [],
    cables,
    layout,
  }
  return { ...base, toml: renderPatchToml(base) }
}

/** The shape of a template: tasks go to the workers, who hand approved work to
 *  a coordinator. `workers` and `coordinator` are role seats; alice is a
 *  Keeper the rack knows. */
const SEATS = patchOf(
  'make-and-review',
  [
    cable('hand-out', 'domain:tasks.out.task_submitted', 'group:workers.in.dispatch_one'),
    cable('approved', 'group:workers.out.verdict_approved', 'keeper:coordinator.in.inbox'),
    cable('copy', 'group:workers.out.verdict_approved', 'keeper:alice.in.inbox'),
  ],
  {
    bays: [
      { index: 0, bayId: 'intake', title: '입구', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
      { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:workers', kind: 'GROUP', slotIndex: 0 }] },
      {
        index: 2,
        bayId: 'stage-3',
        title: '3단',
        pinned: false,
        modules: [
          { address: 'keeper:coordinator', kind: 'KEEPER', slotIndex: 0 },
          { address: 'keeper:alice', kind: 'KEEPER', slotIndex: 1 },
        ],
      },
    ],
    cables: [
      { cableId: 'hand-out', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
      { cableId: 'approved', geometry: 'FORWARD', fromBay: 1, fromSlot: 0, toBay: 2, toSlot: 0 },
      { cableId: 'copy', geometry: 'FORWARD', fromBay: 1, fromSlot: 0, toBay: 2, toSlot: 1 },
    ],
  },
)

const OCCUPANTS: readonly SeatOccupant[] = [
  { address: 'keeper:alice', label: 'alice', kind: 'keeper' },
  { address: 'keeper:bob', label: 'bob', kind: 'keeper' },
  { address: 'group:builders', label: 'App Builders', kind: 'group' },
]

describe('another module in a card\'s seat on the stages', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.dataset.pbStageJack !== undefined) return new DOMRect(40, 40, 10, 10)
      if (this.dataset.pbStageCard !== undefined) return new DOMRect(20, 20, 200, 60)
      return new DOMRect(0, 0, 900, 400)
    })
  })

  afterEach(() => {
    cleanup()
    container.remove()
    vi.restoreAllMocks()
  })

  type Reseat = NonNullable<PatchbayStageViewProps['reseat']>
  /** Takes the stages mounted last off the screen. */
  let leave: () => void = () => {}

  function deferredReseat() {
    const calls: Array<{
      draft: PatchbayDraftDocument
      seat: string
      occupant: string
      signal: AbortSignal
      answer: (res: Result<DraftViewOutcome, ApiError>) => Promise<void>
    }> = []
    const reseat: Reseat = (draft, seat, occupant, signal) =>
      new Promise((resolve) => {
        calls.push({ draft, seat, occupant, signal, answer: async (res) => { await act(async () => { resolve(res) }) } })
      })
    return { calls, reseat }
  }

  async function mount(props: Partial<PatchbayStageViewProps>) {
    const full: PatchbayStageViewProps = {
      patch: SEATS,
      edited: false,
      viewDraft: undefined,
      groupNameById: new Map(),
      selectedCableId: null,
      onSelectCable: () => {},
      // The stages change nothing without the docking transport, and so offer no seat.
      dock: async () => ok({ kind: 'refused', code: 'INVALID_PAIR', detail: 'not asked in these tests' }),
      dockTargets: async () => ok({ kind: 'checked', checks: [] }),
      onDocked: () => {},
      seatOccupants: OCCUPANTS,
      ...props,
    }
    let show: (ui: ReturnType<typeof h>) => void = () => {}
    await act(async () => {
      const view = render(h(PatchbayStageView, full), { container })
      show = view.rerender
      leave = view.unmount
    })
    return async (next: Partial<PatchbayStageViewProps>) => {
      await act(async () => {
        show(h(PatchbayStageView, { ...full, ...next }))
      })
    }
  }

  const q = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
  const click = async (testId: string) => {
    await act(async () => {
      fireEvent.click(q(testId)!)
    })
  }
  const choose = async (seat: string, occupant: string) => {
    await act(async () => {
      fireEvent.change(q(`pb-stage-reseat-select-${seat}`)!, { target: { value: occupant } })
    })
  }
  const submitButton = (seat: string) => q(`pb-stage-reseat-submit-${seat}`) as HTMLButtonElement
  const reseatButtons = () =>
    [...container.querySelectorAll<HTMLElement>('[data-testid^="pb-stage-reseat-btn-"]')].map((el) => el.dataset.testid)

  it('offers a seat on Keeper and group cards, and only when the server can be asked', async () => {
    const { reseat } = deferredReseat()
    const show = await mount({ reseat })
    expect(reseatButtons()).toEqual([
      'pb-stage-reseat-btn-group:workers',
      'pb-stage-reseat-btn-keeper:coordinator',
      'pb-stage-reseat-btn-keeper:alice',
    ])

    await show({ reseat: undefined })
    expect(reseatButtons()).toEqual([])
    await show({ reseat, seatOccupants: undefined })
    expect(reseatButtons()).toEqual([])
    // A rack with nobody else to seat offers nothing.
    await show({ reseat, seatOccupants: [OCCUPANTS[0]!] })
    expect(reseatButtons()).toEqual(['pb-stage-reseat-btn-group:workers', 'pb-stage-reseat-btn-keeper:coordinator'])
    await show({ reseat, connectBlockedReason: '읽기 전용입니다.' })
    expect(reseatButtons()).toEqual([])
  })

  it('marks a Keeper or group card whose name the rack does not know as an empty seat', async () => {
    const show = await mount({})
    expect(q('pb-stage-seat-keeper:coordinator')?.textContent?.trim()).toBe('빈 자리')
    expect(q('pb-stage-seat-group:workers')?.textContent?.trim()).toBe('빈 자리')
    // A Keeper the rack knows, and a card that is neither a Keeper nor a group.
    expect(q('pb-stage-seat-keeper:alice')).toBeNull()
    expect(q('pb-stage-seat-domain:tasks')).toBeNull()

    await show({ seatOccupants: undefined })
    expect(container.querySelector('[data-testid^="pb-stage-seat-"]')).toBeNull()
  })

  it('points an empty seat at 「바꾸기」 only where 「바꾸기」 is offered', async () => {
    const { reseat } = deferredReseat()
    const show = await mount({ reseat })
    expect(q('pb-stage-seat-keeper:coordinator')?.title).toBe(
      '읽어 온 Keeper·그룹 가운데 이 이름이 없습니다. 「바꾸기」로 실제 Keeper·그룹을 배치하세요',
    )
    // Read-only, with no server to ask, or with nobody to seat: the mark stays and promises no button.
    for (const without of [{ reseat, connectBlockedReason: '읽기 전용입니다.' }, { reseat: undefined }, { reseat, seatOccupants: [] }]) {
      await show(without)
      expect(q('pb-stage-seat-keeper:coordinator')?.title).toBe('읽어 온 Keeper·그룹 가운데 이 이름이 없습니다')
      expect(q('pb-stage-reseat-btn-keeper:coordinator')).toBeNull()
    }
  })

  it('lists who can take the seat, less the module that is in it', async () => {
    const { calls, reseat } = deferredReseat()
    await mount({ reseat })
    await click('pb-stage-reseat-btn-keeper:alice')
    expect(q('pb-stage-reseat-btn-keeper:alice')?.getAttribute('aria-expanded')).toBe('true')
    const form = q('pb-stage-reseat-keeper:alice')!
    expect(q('pb-stage-card-keeper:alice')?.contains(form)).toBe(true)
    expect(form.textContent).toContain('alice 자리에 앉힐 모듈')
    expect([...form.querySelectorAll('optgroup')].map((group) => [group.label, [...group.querySelectorAll('option')].map((o) => [o.value, o.textContent])])).toEqual([
      ['Keeper', [['keeper:bob', 'bob']]],
      ['그룹', [['group:builders', 'App Builders']]],
    ])
    // Nothing is sent until someone is chosen.
    expect(submitButton('keeper:alice').disabled).toBe(true)
    await act(async () => {
      fireEvent.submit(form)
    })
    expect(calls).toEqual([])

    // Pressing 「바꾸기」 again closes the form; opening another card's moves it.
    await click('pb-stage-reseat-btn-keeper:alice')
    expect(q('pb-stage-reseat-keeper:alice')).toBeNull()
    await click('pb-stage-reseat-btn-keeper:alice')
    await click('pb-stage-reseat-btn-group:workers')
    expect(q('pb-stage-reseat-keeper:alice')).toBeNull()
    expect(q('pb-stage-reseat-group:workers')).not.toBeNull()
  })

  it('asks the server to seat the chosen module and hands the patch after it to the rack', async () => {
    const { calls, reseat } = deferredReseat()
    const onDocked = vi.fn()
    const show = await mount({ reseat, onDocked })
    await click('pb-stage-reseat-btn-keeper:coordinator')
    await choose('keeper:coordinator', 'keeper:bob')
    expect(submitButton('keeper:coordinator').textContent?.trim()).toBe('배치하기')
    await click('pb-stage-reseat-submit-keeper:coordinator')

    expect(calls).toHaveLength(1)
    expect(calls[0]!.draft).toEqual({ id: 'make-and-review', toml: renderPatchToml(SEATS) })
    expect([calls[0]!.seat, calls[0]!.occupant]).toEqual(['keeper:coordinator', 'keeper:bob'])
    // While the server is asked, the form waits and takes no second press.
    expect(submitButton('keeper:coordinator').textContent?.trim()).toBe('바꾸는 중…')
    expect(submitButton('keeper:coordinator').disabled).toBe(true)
    expect((q('pb-stage-reseat-select-keeper:coordinator') as HTMLSelectElement).disabled).toBe(true)
    await click('pb-stage-reseat-submit-keeper:coordinator')
    await act(async () => {
      fireEvent.submit(q('pb-stage-reseat-keeper:coordinator')!)
    })
    expect(calls).toHaveLength(1)

    const layout = SEATS.layout!
    const after = patchOf(
      'make-and-review',
      [SEATS.cables[0]!, cable('approved', 'group:workers.out.verdict_approved', 'keeper:bob.in.inbox'), SEATS.cables[2]!],
      {
        ...layout,
        bays: layout.bays.map((bay) => ({
          ...bay,
          modules: bay.modules.map((m) => (m.address === 'keeper:coordinator' ? { ...m, address: 'keeper:bob' } : m)),
        })),
      },
    )
    await calls[0]!.answer(ok({ kind: 'viewed', patch: after }))
    expect(onDocked.mock.calls).toEqual([[after, '자리를 바꿨습니다: coordinator → bob']])
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()

    // The rack takes the patch: the card that took the seat is marked, and is no empty seat.
    await show({ reseat, onDocked, patch: after })
    expect(q('pb-stage-card-keeper:bob')?.getAttribute('data-arrived')).toBe('true')
    expect(q('pb-stage-seat-keeper:bob')).toBeNull()
  })

  it('says why the server did not seat the module, and lets another be chosen', async () => {
    const { calls, reseat } = deferredReseat()
    const onDocked = vi.fn()
    await mount({ reseat, onDocked })
    await click('pb-stage-reseat-btn-keeper:coordinator')
    await choose('keeper:coordinator', 'group:builders')
    await click('pb-stage-reseat-submit-keeper:coordinator')
    await calls[0]!.answer(ok({ kind: 'validation_failure', reason: '[[cables]][1].to: group does not expose in.inbox' }))
    expect(q('pb-stage-reseat-refusal-keeper:coordinator')?.textContent?.trim()).toBe(
      '배치하지 못했습니다: [[cables]][1].to: group does not expose in.inbox',
    )
    expect(onDocked).not.toHaveBeenCalled()
    // The form is still open with the choice, and takes another.
    expect((q('pb-stage-reseat-select-keeper:coordinator') as HTMLSelectElement).value).toBe('group:builders')
    expect(submitButton('keeper:coordinator').disabled).toBe(false)
    await choose('keeper:coordinator', 'keeper:bob')
    await click('pb-stage-reseat-submit-keeper:coordinator')
    expect(calls.map((call) => call.occupant)).toEqual(['group:builders', 'keeper:bob'])
    // The reason of the earlier try is gone while the new one is asked.
    expect(q('pb-stage-reseat-refusal-keeper:coordinator')).toBeNull()

    await calls[1]!.answer({ ok: false, error: { kind: 'network', status: null, code: null, message: 'offline', retryable: true } })
    expect(q('pb-stage-reseat-refusal-keeper:coordinator')?.textContent?.trim()).toBe('배치하지 못했습니다: 서버에 묻지 못했습니다: offline')
    expect(submitButton('keeper:coordinator').disabled).toBe(false)
  })

  it('closes the form with Escape or 「취소」, and puts the focus back on 「바꾸기」', async () => {
    const { reseat } = deferredReseat()
    await mount({ reseat })
    const button = () => q('pb-stage-reseat-btn-keeper:coordinator') as HTMLButtonElement
    await click('pb-stage-reseat-btn-keeper:coordinator')
    ;(q('pb-stage-reseat-select-keeper:coordinator') as HTMLSelectElement).focus()
    const heard = vi.fn()
    window.addEventListener('keydown', heard)
    await act(async () => {
      fireEvent.keyDown(q('pb-stage-reseat-select-keeper:coordinator')!, { key: 'Escape' })
    })
    window.removeEventListener('keydown', heard)
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    expect(document.activeElement).toBe(button())
    // The key closed this form only: the rack does not hear it.
    expect(heard).not.toHaveBeenCalled()

    await click('pb-stage-reseat-btn-keeper:coordinator')
    // Another key is the form's own business.
    await act(async () => {
      fireEvent.keyDown(q('pb-stage-reseat-select-keeper:coordinator')!, { key: 'ArrowDown' })
    })
    expect(q('pb-stage-reseat-keeper:coordinator')).not.toBeNull()
    ;(q('pb-stage-reseat-cancel-keeper:coordinator') as HTMLButtonElement).focus()
    await click('pb-stage-reseat-cancel-keeper:coordinator')
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    expect(document.activeElement).toBe(button())
  })

  it('takes no answer after the form is closed, the patch changes, or the stages leave the screen', async () => {
    const { calls, reseat } = deferredReseat()
    const onDocked = vi.fn()
    const show = await mount({ reseat, onDocked })
    const ask = async () => {
      await click('pb-stage-reseat-btn-keeper:coordinator')
      await choose('keeper:coordinator', 'keeper:bob')
      await click('pb-stage-reseat-submit-keeper:coordinator')
    }

    await ask()
    await click('pb-stage-reseat-cancel-keeper:coordinator')
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    expect(calls[0]!.signal.aborted).toBe(true)
    await calls[0]!.answer(ok({ kind: 'viewed', patch: SEATS }))
    expect(onDocked).not.toHaveBeenCalled()

    // The patch under the form changes: the form is about another document.
    await ask()
    const edited = patchOf('make-and-review', SEATS.cables.slice(0, 2), {
      bays: SEATS.layout!.bays,
      cables: SEATS.layout!.cables.slice(0, 2),
    })
    await show({ reseat, onDocked, patch: edited })
    // The card is still there, and its form is gone.
    expect(q('pb-stage-reseat-btn-keeper:coordinator')).not.toBeNull()
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    await calls[1]!.answer(ok({ kind: 'viewed', patch: SEATS }))
    expect(onDocked).not.toHaveBeenCalled()

    // The first patch comes back as the same object, as when a preview ends:
    // its form does not come back with it, and the answer that was on its way is not taken.
    await show({ reseat, onDocked, patch: SEATS })
    await ask()
    await show({ reseat, onDocked, patch: edited })
    await show({ reseat, onDocked, patch: SEATS })
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    expect(q('pb-stage-reseat-btn-keeper:coordinator')?.getAttribute('aria-expanded')).toBe('false')
    expect(calls[2]!.signal.aborted).toBe(true)
    await calls[2]!.answer(ok({ kind: 'viewed', patch: SEATS }))
    expect(onDocked).not.toHaveBeenCalled()

    await ask()
    leave()
    expect(calls[3]!.signal.aborted).toBe(true)
    await calls[3]!.answer(ok({ kind: 'viewed', patch: SEATS }))
    expect(onDocked).not.toHaveBeenCalled()
  })

  it('shows no form once the patch cannot be edited here', async () => {
    const { reseat } = deferredReseat()
    const show = await mount({ reseat })
    await click('pb-stage-reseat-btn-keeper:coordinator')
    expect(q('pb-stage-reseat-keeper:coordinator')).not.toBeNull()
    await show({ reseat, connectBlockedReason: '읽기 전용입니다.' })
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    // It was closed, not hidden: it does not come back when editing does.
    await show({ reseat, connectBlockedReason: null })
    expect(q('pb-stage-reseat-btn-keeper:coordinator')?.getAttribute('aria-expanded')).toBe('false')
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
  })

  it('closes the form when a cable or a card is picked up', async () => {
    const { reseat } = deferredReseat()
    await mount({ reseat, dockTargets: () => new Promise(() => {}) })
    await click('pb-stage-reseat-btn-keeper:coordinator')
    expect(q('pb-stage-reseat-keeper:coordinator')).not.toBeNull()
    await click('pb-stage-link-group:workers')
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    await click('pb-stage-held-cancel')
    // Put down again, the form does not come back by itself.
    expect(q('pb-stage-reseat-keeper:coordinator')).toBeNull()
    expect(q('pb-stage-reseat-btn-keeper:coordinator')?.getAttribute('aria-expanded')).toBe('false')
  })
})
