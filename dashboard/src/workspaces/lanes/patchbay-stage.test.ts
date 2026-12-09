// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import type { ApiError } from '../../core/transport'
import { h } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import {
  renderPatchToml,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayRackLayout,
  type PatchbayUtility,
} from './patchbay-model'
import type { DraftViewOutcome } from './patchbay-relay'
import { buildStageModel, stageCardName, stageWirePath } from './patchbay-stage-model'
import { PatchbayStageView, type PatchbayStageViewProps } from './patchbay-stage-view'

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null }
}

/** One source fans out to two keepers that stand one above the other, both
 *  hand on to a third, the third answers back to the first, and the first
 *  also hands to the second inside their stage. */
const DIAMOND_CABLES: readonly PatchbayCable[] = [
  cable('f1', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox'),
  cable('f2', 'domain:tasks.out.task_submitted', 'keeper:b.in.inbox'),
  cable('j1', 'keeper:a.out.turn_closed', 'keeper:na.in.inbox'),
  cable('j2', 'keeper:b.out.turn_closed', 'keeper:na.in.inbox'),
  cable('fb', 'keeper:na.out.turn_closed', 'keeper:a.in.inbox'),
  cable('side', 'keeper:a.out.turn_closed', 'keeper:b.in.inbox'),
]

const DIAMOND_LAYOUT: PatchbayRackLayout = {
  bays: [
    { index: 2, bayId: 'stage-3', title: '3단', pinned: false, modules: [{ address: 'keeper:na', kind: 'KEEPER', slotIndex: 0 }] },
    { index: 0, bayId: 'intake', title: '입구', pinned: true, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
    {
      index: 1,
      bayId: 'stage-2',
      title: '2단',
      pinned: false,
      modules: [
        { address: 'keeper:b', kind: 'KEEPER', slotIndex: 1 },
        { address: 'keeper:a', kind: 'KEEPER', slotIndex: 0 },
      ],
    },
  ],
  cables: [
    { cableId: 'f1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
    { cableId: 'f2', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 1 },
    { cableId: 'j1', geometry: 'FORWARD', fromBay: 1, fromSlot: 0, toBay: 2, toSlot: 0 },
    { cableId: 'j2', geometry: 'FORWARD', fromBay: 1, fromSlot: 1, toBay: 2, toSlot: 0 },
    { cableId: 'fb', geometry: 'FEEDBACK', fromBay: 2, fromSlot: 0, toBay: 1, toSlot: 0 },
    { cableId: 'side', geometry: 'INTRA_BAY', fromBay: 1, fromSlot: 0, toBay: 1, toSlot: 1 },
  ],
}

function patchOf(id: string, cables: readonly PatchbayCable[], layout?: PatchbayRackLayout): PatchbayPatch {
  const base: PatchbayPatch = {
    id,
    name: id,
    description: '',
    enabled: true,
    operatorAuthority: false,
    archetype: null,
    cover: null,
    toml: '',
    utilities: [],
    cables,
    inserts: [],
    ...(layout === undefined ? {} : { layout }),
  }
  return { ...base, toml: renderPatchToml(base) }
}

describe('buildStageModel', () => {
  it('puts each module on its stage and each cable end on the card the server placed it at', () => {
    const built = buildStageModel(DIAMOND_CABLES, DIAMOND_LAYOUT)
    expect(built.ok).toBe(true)
    if (!built.ok) return
    const { columns, wires } = built.value
    expect(columns.map((c) => [c.index, c.title, c.pinned, c.cards.map((card) => card.address)])).toEqual([
      [0, '입구', true, ['domain:tasks']],
      [1, '2단', false, ['keeper:a', 'keeper:b']],
      [2, '3단', false, ['keeper:na']],
    ])
    const source = columns[0]!.cards[0]!
    expect(source.inSockets).toEqual([])
    expect(source.outSockets).toEqual([
      { jack: 'domain:tasks.out.task_submitted', port: 'task_submitted', cableIds: ['f1', 'f2'] },
    ])
    const first = columns[1]!.cards[0]!
    expect(first.inSockets).toEqual([{ jack: 'keeper:a.in.inbox', port: 'inbox', cableIds: ['f1', 'fb'] }])
    expect(first.outSockets).toEqual([{ jack: 'keeper:a.out.turn_closed', port: 'turn_closed', cableIds: ['j1', 'side'] }])
    expect(wires.map((w) => [w.cableId, w.geometry, w.toAddress])).toEqual([
      ['f1', 'FORWARD', 'keeper:a'],
      ['f2', 'FORWARD', 'keeper:b'],
      ['j1', 'FORWARD', 'keeper:na'],
      ['j2', 'FORWARD', 'keeper:na'],
      ['fb', 'FEEDBACK', 'keeper:a'],
      ['side', 'INTRA_BAY', 'keeper:b'],
    ])
  })

  it('refuses a layout that was worked out for another document', () => {
    const withoutOne = DIAMOND_CABLES.filter((c) => c.id !== 'j2')
    const missingCable = buildStageModel(withoutOne, DIAMOND_LAYOUT)
    expect(missingCable.ok).toBe(false)
    if (!missingCable.ok) expect(missingCable.error).toContain('j2')

    const noCardThere = buildStageModel(DIAMOND_CABLES, {
      ...DIAMOND_LAYOUT,
      cables: DIAMOND_LAYOUT.cables.map((r) => (r.cableId === 'j1' ? { ...r, toSlot: 5 } : r)),
    })
    expect(noCardThere.ok).toBe(false)

    const otherCard = buildStageModel(DIAMOND_CABLES, {
      ...DIAMOND_LAYOUT,
      cables: DIAMOND_LAYOUT.cables.map((r) => (r.cableId === 'f1' ? { ...r, toSlot: 1 } : r)),
    })
    expect(otherCard.ok).toBe(false)
    if (!otherCard.ok) expect(otherCard.error).toContain('f1')
  })
})

describe('stageCardName', () => {
  const utilities: readonly PatchbayUtility[] = [
    { id: 'wait-both', kind: 'JOIN', slots: ['a', 'b'], gate: null, branches: [], joinProgress: [] },
  ]
  const groups = new Map([['builders', 'App Builders']])

  it('names a card by its object, and a whole-domain card by its kind', () => {
    expect(stageCardName({ address: 'keeper:scout', kind: 'KEEPER' }, groups, utilities)).toEqual({ title: 'scout', sub: null })
    expect(stageCardName({ address: 'domain:tasks', kind: 'TASKS' }, groups, utilities)).toEqual({ title: '작업 전체', sub: null })
    expect(stageCardName({ address: 'domain:goals', kind: 'GOAL' }, groups, utilities)).toEqual({ title: '목표 전체', sub: null })
    expect(stageCardName({ address: 'goal:g-1', kind: 'GOAL' }, groups, utilities)).toEqual({ title: 'g-1', sub: null })
  })

  it('keeps the id beside a name that is not the id', () => {
    expect(stageCardName({ address: 'group:builders', kind: 'GROUP' }, groups, utilities)).toEqual({ title: 'App Builders', sub: 'builders' })
    expect(stageCardName({ address: 'group:unnamed', kind: 'GROUP' }, groups, utilities)).toEqual({ title: 'unnamed', sub: null })
    expect(stageCardName({ address: 'utility:wait-both', kind: 'UTILITY' }, groups, utilities)).toEqual({ title: '합류 대기', sub: 'wait-both' })
    expect(stageCardName({ address: 'addon:run1/policy', kind: 'ADDON' }, groups, utilities)).toEqual({ title: 'policy', sub: 'run1' })
  })
})

describe('stageWirePath', () => {
  const frame = { toCardTop: 130, toCardBottom: 170, rowGap: 14, floorY: 200, lane: 0 }

  it('runs on to a later stage as one curve', () => {
    expect(stageWirePath('FORWARD', { x: 100, y: 50 }, { x: 300, y: 90 }, frame)).toBe('M 100 50 C 200 50, 200 90, 300 90')
  })

  it('crosses inside a stage in the free row next to the card it arrives at', () => {
    // Downward: the row above the card. Upward: the row below it.
    expect(stageWirePath('INTRA_BAY', { x: 300, y: 50 }, { x: 100, y: 150 }, frame)).toBe('M 300 50 H 310 V 123 H 90 V 150 H 100')
    expect(
      stageWirePath('INTRA_BAY', { x: 300, y: 150 }, { x: 100, y: 50 }, { ...frame, toCardTop: 30, toCardBottom: 70 }),
    ).toBe('M 300 150 H 310 V 77 H 90 V 50 H 100')
  })

  it('returns to an earlier stage below every card, outside the lanes of the wires that stay in a stage', () => {
    expect(stageWirePath('FEEDBACK', { x: 500, y: 50 }, { x: 100, y: 60 }, frame)).toBe('M 500 50 H 525 V 200 H 75 V 60 H 100')
    expect(stageWirePath('FEEDBACK', { x: 500, y: 50 }, { x: 100, y: 60 }, { ...frame, lane: 1 })).toBe(
      'M 500 50 H 530 V 205 H 70 V 60 H 100',
    )
    // The last lane of a wire that stays is still inside the first lane of one that returns.
    expect(stageWirePath('INTRA_BAY', { x: 300, y: 50 }, { x: 100, y: 150 }, { ...frame, lane: 2 })).toBe(
      'M 300 50 H 320 V 123 H 80 V 150 H 100',
    )
  })
})

describe('PatchbayStageView', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // happy-dom lays nothing out. Give each socket and card a place so that
    // the wires between them are drawn.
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

  type ViewDraft = NonNullable<PatchbayStageViewProps['viewDraft']>

  async function mount(props: Partial<PatchbayStageViewProps> & Pick<PatchbayStageViewProps, 'patch'>) {
    const full: PatchbayStageViewProps = {
      edited: false,
      viewDraft: undefined,
      groupNameById: new Map(),
      selectedCableId: null,
      onSelectCable: () => {},
      ...props,
    }
    let show: (ui: ReturnType<typeof h>) => void = () => {}
    let unmount: () => void = () => {}
    await act(async () => {
      const view = render(h(PatchbayStageView, full), { container })
      show = view.rerender
      unmount = view.unmount
    })
    return {
      rerender: async (next: Partial<PatchbayStageViewProps>) => {
        await act(async () => {
          show(h(PatchbayStageView, { ...full, ...next }))
        })
      },
      unmount: () => unmount(),
    }
  }

  const q = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
  const cardIds = () =>
    [...container.querySelectorAll<HTMLElement>('[data-pb-stage-card]')].map((el) => el.dataset.pbStageCard)

  /** A `viewDraft` whose answers the test gives one at a time. */
  function deferredViewDraft() {
    const calls: Array<{
      id: string
      toml: string
      signal: AbortSignal
      answer: (res: Result<DraftViewOutcome, ApiError>) => Promise<void>
    }> = []
    const viewDraft: ViewDraft = (id, toml, signal) =>
      new Promise((resolve) => {
        calls.push({
          id,
          toml,
          signal,
          answer: async (res) => {
            await act(async () => {
              resolve(res)
            })
          },
        })
      })
    return { calls, viewDraft }
  }

  it('draws a patch the reader has not edited from the layout it came with', async () => {
    const viewDraft = vi.fn<ViewDraft>()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), viewDraft })

    expect(viewDraft).not.toHaveBeenCalled()
    expect(q('pb-stage-bay-0')?.getAttribute('data-pinned')).toBe('true')
    expect(q('pb-stage-bay-0')?.textContent).toContain('입구')
    expect(q('pb-stage-bay-0')?.textContent).toContain('고정')
    expect(q('pb-stage-bay-1')?.getAttribute('data-pinned')).toBe('false')
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a', 'keeper:b', 'keeper:na'])
    // Only the jacks a cable uses are on a card, each once.
    expect(q('pb-stage-card-keeper:a')?.querySelectorAll('.pb-stage-socket')).toHaveLength(2)
    expect(q('pb-stage-jack-domain:tasks.out.task_submitted')?.textContent).toContain('작업 제출')
    expect(q('pb-stage-jack-keeper:na.in.inbox')?.textContent).toContain('받은함')
    expect(q('pb-stage-wire-f1')?.getAttribute('data-geometry')).toBe('FORWARD')
    expect(q('pb-stage-wire-fb')?.getAttribute('data-geometry')).toBe('FEEDBACK')
    expect(q('pb-stage-wire-side')?.getAttribute('data-geometry')).toBe('INTRA_BAY')
    expect(container.querySelectorAll('.pb-stage-wire')).toHaveLength(6)
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('selects a cable by a click or by the keyboard, and marks the selected one', async () => {
    const onSelectCable = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), onSelectCable, selectedCableId: 'j1' })

    expect(q('pb-stage-wire-j1')?.getAttribute('data-selected')).toBe('true')
    expect(q('pb-stage-wire-f1')?.getAttribute('data-selected')).toBe('false')
    fireEvent.click(q('pb-stage-wire-f1')!)
    fireEvent.keyDown(q('pb-stage-wire-fb')!, { key: 'Enter' })
    fireEvent.keyDown(q('pb-stage-wire-fb')!, { key: 'a' })
    expect(onSelectCable.mock.calls).toEqual([['f1'], ['fb']])
  })

  it('asks the server to lay out an edited patch, and draws the answer', async () => {
    const { calls, viewDraft } = deferredViewDraft()
    // The layout the patch came with is for the document before the edit.
    const edited = patchOf('diamond', DIAMOND_CABLES.slice(0, 1), DIAMOND_LAYOUT)
    await mount({ patch: edited, edited: true, viewDraft })

    expect(calls).toHaveLength(1)
    expect(calls[0]!.id).toBe('diamond')
    expect(calls[0]!.toml).toBe(renderPatchToml(edited))
    expect(q('pb-stage-reading')).not.toBeNull()
    expect(cardIds()).toEqual([])

    const answered: PatchbayRackLayout = {
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:a', kind: 'KEEPER', slotIndex: 0 }] },
      ],
      cables: [{ cableId: 'f1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
    }
    await calls[0]!.answer(ok({ kind: 'viewed', patch: patchOf('diamond', DIAMOND_CABLES.slice(0, 1), answered) }))
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a'])
    expect(q('pb-stage-reading')).toBeNull()
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('false')
  })

  it('keeps the last drawing, marked as behind, while a newer edit is read', async () => {
    const { calls, viewDraft } = deferredViewDraft()
    const one = patchOf('diamond', DIAMOND_CABLES.slice(0, 1))
    const view = await mount({ patch: one, edited: true, viewDraft })
    await calls[0]!.answer(
      ok({
        kind: 'viewed',
        patch: patchOf('diamond', one.cables, {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:a', kind: 'KEEPER', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'f1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        }),
      }),
    )

    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES), edited: true, viewDraft })
    expect(calls).toHaveLength(2)
    expect(calls[0]!.signal.aborted).toBe(true)
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('true')
    expect(q('pb-stage-reading')).not.toBeNull()
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a'])

    await calls[1]!.answer(ok({ kind: 'viewed', patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT) }))
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('false')
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a', 'keeper:b', 'keeper:na'])
  })

  it('does not show one patch while another is being read', async () => {
    const { calls, viewDraft } = deferredViewDraft()
    const view = await mount({ patch: patchOf('first', DIAMOND_CABLES), edited: true, viewDraft })
    await calls[0]!.answer(ok({ kind: 'viewed', patch: patchOf('first', DIAMOND_CABLES, DIAMOND_LAYOUT) }))
    expect(cardIds()).toHaveLength(4)

    await view.rerender({ patch: patchOf('second', DIAMOND_CABLES.slice(0, 1)), edited: true, viewDraft })
    expect(cardIds()).toEqual([])
    expect(q('pb-stage-reading')).not.toBeNull()
  })

  it('says why when the server does not read the draft as a patch, or cannot be reached', async () => {
    const refused = deferredViewDraft()
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES), edited: true, viewDraft: refused.viewDraft })
    await refused.calls[0]!.answer(ok({ kind: 'validation_failure', reason: 'cable j9: unknown jack' }))
    expect(q('pb-stage-refused')?.getAttribute('role')).toBe('alert')
    expect(q('pb-stage-refused')?.textContent).toContain('cable j9: unknown jack')
    expect(cardIds()).toEqual([])

    const failing = deferredViewDraft()
    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES), edited: true, viewDraft: failing.viewDraft })
    await failing.calls[0]!.answer(
      err({ kind: 'network', status: null, code: null, message: 'offline', retryable: true }),
    )
    expect(q('pb-stage-failed')?.getAttribute('role')).toBe('alert')
    expect(q('pb-stage-failed')?.textContent).toContain('offline')
  })

  it('does not hold an answer about an older edit against the newer one', async () => {
    const { calls, viewDraft } = deferredViewDraft()
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES), edited: true, viewDraft })
    await calls[0]!.answer(ok({ kind: 'validation_failure', reason: 'cable j9: unknown jack' }))
    expect(q('pb-stage-refused')).not.toBeNull()

    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES.slice(0, 1)), edited: true, viewDraft })
    expect(q('pb-stage-refused')).toBeNull()
    expect(q('pb-stage-reading')).not.toBeNull()

    await calls[1]!.answer(err({ kind: 'network', status: null, code: null, message: 'offline', retryable: true }))
    expect(q('pb-stage-failed')).not.toBeNull()
    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES.slice(0, 2)), edited: true, viewDraft })
    expect(q('pb-stage-failed')).toBeNull()
    expect(q('pb-stage-reading')).not.toBeNull()
  })

  it('does not draw a layout that does not match the cables it came with', async () => {
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES.slice(0, 2), DIAMOND_LAYOUT) })
    expect(q('pb-stage-failed')?.getAttribute('role')).toBe('alert')
    expect(cardIds()).toEqual([])
  })

  it('says so when an edited patch cannot be asked about, and when there is nothing to draw', async () => {
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), edited: true })
    // The layout it came with is for the document before the edit: not drawn.
    expect(q('pb-stage-unreadable')).not.toBeNull()
    expect(cardIds()).toEqual([])

    await view.rerender({ patch: null, edited: false })
    expect(q('pb-stage-empty')?.textContent).toContain('패치를 고르면')

    await view.rerender({ patch: patchOf('blank', [], { bays: [], cables: [] }), edited: false })
    expect(q('pb-stage-empty')?.textContent).toContain('꽂힌 모듈이 없습니다')
  })

  it('stops waiting for an answer when it is taken off the screen', async () => {
    const { calls, viewDraft } = deferredViewDraft()
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES), edited: true, viewDraft })
    expect(calls[0]!.signal.aborted).toBe(false)
    view.unmount()
    await waitFor(() => {
      expect(calls[0]!.signal.aborted).toBe(true)
    })
  })
})
