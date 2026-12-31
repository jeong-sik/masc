// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import type { ApiError } from '../../core/transport'
import { h } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import {
  renderPatchToml,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayRackLayout,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import type { DockAnswer, DockOutcome, DockSubject, DockTarget, DockTargetsOutcome } from '../../patchbay/patchbay-dock'
import type { DraftViewOutcome, PatchbayDraftDocument } from '../../patchbay/patchbay-relay'
import { cablePlaces, dockSubjectOf, dropPlace, modulePlaces } from './patchbay-stage-docking'
import { buildStageModel, stageCardName, stageWirePath } from './patchbay-stage-model'
import type { SeatedKeeper, StageRoster } from './patchbay-stage-keepers'
import { PatchbayStageView, type PatchbayStageViewProps } from './patchbay-stage-view'
import { patchbayMemberLabel, type KeeperNowIndex } from './patchbay-keeper-card'

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null }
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
    walks: [],
    utilities: [],
    cables,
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
    { id: 'when-idle', kind: 'GATE', gate: 'group_has_idle:builders', branches: [] },
  ]
  const groups = new Map([['builders', 'App Builders']])

  it('names a card by its object, and a whole-domain card by its kind', () => {
    expect(stageCardName({ address: 'keeper:scout', kind: 'KEEPER' }, groups, utilities)).toEqual({ title: 'scout', sub: null })
    expect(stageCardName({ address: 'domain:tasks', kind: 'TASKS' }, groups, utilities)).toEqual({ title: '작업 전체', sub: null })
    expect(stageCardName({ address: 'domain:goals', kind: 'GOAL' }, groups, utilities)).toEqual({ title: '목표 전체', sub: null })
    expect(stageCardName({ address: 'goal:g-1', kind: 'GOAL' }, groups, utilities)).toEqual({ title: 'g-1', sub: null })
    expect(stageCardName({ address: 'walk:imp-guest', kind: 'WALK' }, groups, utilities)).toEqual({ title: 'imp-guest', sub: null })
  })

  it('keeps the id beside a name that is not the id', () => {
    expect(stageCardName({ address: 'group:builders', kind: 'GROUP' }, groups, utilities)).toEqual({ title: 'App Builders', sub: 'builders' })
    expect(stageCardName({ address: 'group:unnamed', kind: 'GROUP' }, groups, utilities)).toEqual({ title: 'unnamed', sub: null })
    expect(stageCardName({ address: 'utility:when-idle', kind: 'UTILITY' }, groups, utilities)).toEqual({ title: '통과 조건', sub: 'when-idle' })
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

describe('places on the stages', () => {
  const built = buildStageModel(DIAMOND_CABLES, DIAMOND_LAYOUT)
  const model = built.ok ? built.value : { columns: [], wires: [] }

  it('names what is carried as the server takes it', () => {
    expect(dockSubjectOf({ kind: 'cable', fromAddress: 'keeper:a' })).toEqual({ kind: 'cable_from_card', address: 'keeper:a' })
    expect(dockSubjectOf({ kind: 'module', address: 'keeper:a' })).toEqual({ kind: 'module', address: 'keeper:a' })
    expect(dockSubjectOf({ kind: 'template', template: 'GROUP' })).toEqual({ kind: 'template', template: 'GROUP' })
  })

  it('gives each kind of place its own key', () => {
    expect([
      dropPlace({ kind: 'in_card', address: 'keeper:a' }).key,
      dropPlace({ kind: 'bay_gap', insertIndex: 2 }).key,
      dropPlace({ kind: 'bay_slot', bayIndex: 1, slotIndex: 2 }).key,
      dropPlace({ kind: 'cable_splice', cableId: 'c-1' }).key,
      dropPlace({ kind: 'in_jack', inJack: 'keeper:a.in.inbox' }).key,
    ]).toEqual(['card:keeper:a', 'gap:2', 'slot:1:2', 'splice:c-1', 'jack:keeper:a.in.inbox'])
  })

  it('offers every card to a cable', () => {
    expect(cablePlaces(model).map((place) => place.target)).toEqual(
      ['domain:tasks', 'keeper:a', 'keeper:b', 'keeper:na'].map((address) => ({ kind: 'in_card', address })),
    )
  })

  it('offers a module a new stage before each stage and after the last, and the foot of each stage', () => {
    expect(modulePlaces(model).map((place) => place.target)).toEqual([
      { kind: 'bay_gap', insertIndex: 0 },
      { kind: 'bay_gap', insertIndex: 1 },
      { kind: 'bay_gap', insertIndex: 2 },
      { kind: 'bay_gap', insertIndex: 3 },
      { kind: 'bay_slot', bayIndex: 0, slotIndex: 1 },
      { kind: 'bay_slot', bayIndex: 1, slotIndex: 2 },
      { kind: 'bay_slot', bayIndex: 2, slotIndex: 1 },
    ])
    // A rack with no stage has one place: the first stage.
    expect(modulePlaces({ columns: [], wires: [] }).map((place) => place.target)).toEqual([
      { kind: 'bay_gap', insertIndex: 0 },
    ])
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


  it('shows on a walk\'s card what it declares and names its ports and a Keeper\'s connector ports in words', async () => {
    const cables = [
      cable('task-in', 'keeper:imp.out.task_created', 'walk:imp-guest.in.run'),
      cable('task-out', 'walk:imp-guest.out.answered', 'keeper:imp.in.inbox'),
      cable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
      { ...cable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'), review: 'imp-guest-check' },
    ]
    const layout: PatchbayRackLayout = {
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'keeper:imp', kind: 'KEEPER', slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'walk:imp-guest', kind: 'WALK', slotIndex: 0 }] },
      ],
      cables: [
        { cableId: 'task-in', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
        { cableId: 'task-out', geometry: 'FEEDBACK', fromBay: 1, fromSlot: 0, toBay: 0, toSlot: 0 },
        { cableId: 'guest-in', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 },
        { cableId: 'guest-out', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 },
      ],
    }
    const patch: PatchbayPatch = {
      ...patchOf('imp-guests', cables, layout),
      walks: [
        { id: 'imp-guest', keeper: 'imp', tools: ['masc_web_search'], memory: 'digest', review: 'imp-guest-check', sites: [], runtime: null, instructions: 'Answer briefly.' },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'none', review: null, sites: [], runtime: null, instructions: '' },
      ],
    }
    await mount({ patch })

    const walk = within(q('pb-stage-card-walk:imp-guest') as HTMLElement)
    expect(walk.getByTestId('pb-walk-card-imp-guest')).toBeTruthy()
    expect(walk.getByTestId('pb-walk-card-memory-warning-imp-guest')).toBeTruthy()
    expect(walk.getByTestId('pb-walk-card-reviewer-imp-guest').textContent).toContain('imp-guest-check')
    expect(walk.getByTestId('pb-stage-jack-walk:imp-guest.in.run').textContent?.trim()).toBe('실행')
    expect(walk.getByTestId('pb-stage-jack-walk:imp-guest.out.answered').textContent?.trim()).toBe('답함')

    const keeper = within(q('pb-stage-card-keeper:imp') as HTMLElement)
    expect(keeper.queryByTestId('pb-walk-card-imp-guest')).toBeNull()
    expect(keeper.getByTestId('pb-stage-jack-keeper:imp.out.connector_message').textContent?.trim()).toBe('채널 메시지')
    expect(keeper.getByTestId('pb-stage-jack-keeper:imp.in.connector_turn').textContent?.trim()).toBe('채널 턴')
    expect(keeper.getByTestId('pb-stage-jack-keeper:imp.out.connector_answer').textContent?.trim()).toBe('채널 답변')
    expect(keeper.getByTestId('pb-stage-jack-keeper:imp.in.connector_reply').textContent?.trim()).toBe('채널로 답장')
  })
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

    const cables = DIAMOND_CABLES.map((entry) =>
      entry.id === 'f1' ? { ...entry, toJack: 'keeper:na.in.inbox' } : entry)
    const layout: PatchbayRackLayout = {
      ...DIAMOND_LAYOUT,
      cables: DIAMOND_LAYOUT.cables.map((entry) =>
        entry.cableId === 'f1' ? { ...entry, toBay: 2 } : entry),
    }
    await view.rerender({
      patch: patchOf('diamond', cables),
      edited: true,
      viewDraft,
      previewStops: new Map([['f1', 'dynamic']]),
    })
    expect(calls).toHaveLength(2)
    expect(calls[0]!.signal.aborted).toBe(true)
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('true')
    expect(q('pb-stage-reading')).not.toBeNull()
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a'])
    expect(q('pb-stage-wire-f1')).not.toBeNull()
    expect(q('pb-stage-wire-f1')?.querySelector('.pb-preview-stop')).toBeNull()

    await calls[1]!.answer(ok({ kind: 'viewed', patch: patchOf('diamond', cables, layout) }))
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('false')
    expect(cardIds()).toEqual(['domain:tasks', 'keeper:a', 'keeper:b', 'keeper:na'])
    expect(q('pb-stage-wire-f1')?.querySelector('.pb-preview-stop')).not.toBeNull()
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

  /* ── A cable from one card to another ──────────────────────────── */

  type Dock = NonNullable<PatchbayStageViewProps['dock']>
  type DockTargets = NonNullable<PatchbayStageViewProps['dockTargets']>

  /** `dock` and `dockTargets` whose answers the test gives one at a time. */
  function deferredDocking() {
    const targetCalls: Array<{
      draft: PatchbayDraftDocument
      subject: DockSubject
      targets: readonly DockTarget[]
      signal: AbortSignal
      answer: (res: Result<DockTargetsOutcome, ApiError>) => Promise<void>
    }> = []
    const dockCalls: Array<{
      draft: PatchbayDraftDocument
      subject: DockSubject
      target: DockTarget
      answers: readonly DockAnswer[]
      signal: AbortSignal
      answer: (res: Result<DockOutcome, ApiError>) => Promise<void>
    }> = []
    const dockTargets: DockTargets = (draft, subject, targets, signal) =>
      new Promise((resolve) => {
        targetCalls.push({ draft, subject, targets, signal, answer: async (res) => { await act(async () => { resolve(res) }) } })
      })
    const dock: Dock = (draft, subject, target, answers, signal) =>
      new Promise((resolve) => {
        dockCalls.push({ draft, subject, target, answers, signal, answer: async (res) => { await act(async () => { resolve(res) }) } })
      })
    return { targetCalls, dockCalls, dockTargets, dock }
  }

  const click = async (testId: string) => {
    await act(async () => {
      fireEvent.click(q(testId)!)
    })
  }
  const TAKES = { takes: true } as const
  /** The diamond's cards in the order the stages list them. */
  const DIAMOND_CARDS = ['domain:tasks', 'keeper:a', 'keeper:b', 'keeper:na']

  it('offers no cable when the server cannot be asked, or when the patch cannot be edited here', async () => {
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    const view = await mount({ patch })
    expect(container.querySelector('[data-testid^="pb-stage-link-"]')).toBeNull()

    const { dock, dockTargets } = deferredDocking()
    await view.rerender({ patch, dock, dockTargets, onDocked: () => {}, connectBlockedReason: '읽기 전용입니다.' })
    expect(container.querySelector('[data-testid^="pb-stage-link-"]')).toBeNull()

    await view.rerender({ patch, dock, dockTargets, onDocked: () => {}, connectBlockedReason: null })
    expect(container.querySelectorAll('[data-testid^="pb-stage-link-"]')).toHaveLength(4)
  })

  it('offers no cable while the drawing is behind the patch', async () => {
    const drawing = deferredViewDraft()
    const { dock, dockTargets } = deferredDocking()
    const docking = { dock, dockTargets, onDocked: () => {}, viewDraft: drawing.viewDraft, edited: true }
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES), ...docking })
    await drawing.calls[0]!.answer(ok({ kind: 'viewed', patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT) }))
    expect(container.querySelectorAll('[data-testid^="pb-stage-link-"]')).toHaveLength(4)

    // A newer edit is being read: the cards on screen are the older patch's.
    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES.slice(0, 5)), ...docking })
    expect(q('pb-stage')?.getAttribute('data-behind')).toBe('true')
    expect(container.querySelector('[data-testid^="pb-stage-link-"]')).toBeNull()
  })

  it('asks which cards take a cable drawn from a card, and marks them', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await mount({ patch, dock, dockTargets, onDocked: () => {} })

    await click('pb-stage-link-keeper:a')
    expect(targetCalls).toHaveLength(1)
    expect(targetCalls[0]!.draft).toEqual({ id: 'diamond', toml: renderPatchToml(patch) })
    expect(targetCalls[0]!.subject).toEqual({ kind: 'cable_from_card', address: 'keeper:a' })
    expect(targetCalls[0]!.targets).toEqual(DIAMOND_CARDS.map((address) => ({ kind: 'in_card', address })))
    // Until the answer comes the cable is held and nothing can be dropped on.
    expect(q('pb-stage-held')?.textContent).toContain('a에서 꺼낸 케이블: 놓을 수 있는 자리를 읽는 중')
    expect(q('pb-stage-card-keeper:a')?.getAttribute('data-held')).toBe('true')
    expect(container.querySelector('button[data-testid^="pb-stage-drop-"]')).toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-link-"]')).toBeNull()

    await targetCalls[0]!.answer(
      ok({
        kind: 'checked',
        checks: [
          { takes: false, code: 'OUTPUT_ONLY_TARGET', detail: '작업은 내보내기만 합니다' },
          TAKES,
          TAKES,
          { takes: false, code: 'DUPLICATE_CABLE', detail: '이미 이어져 있습니다' },
        ],
      }),
    )
    expect(q('pb-stage-held')?.textContent).toContain('이을 카드를 고르세요: a에서 꺼낸 케이블')
    expect(DIAMOND_CARDS.map((address) => q(`pb-stage-card-${address}`)?.getAttribute('data-takes'))).toEqual([
      'false', 'true', 'true', 'false',
    ])
    expect((q('pb-stage-drop-domain:tasks') as HTMLButtonElement).disabled).toBe(true)
    expect((q('pb-stage-drop-keeper:b') as HTMLButtonElement).disabled).toBe(false)
    expect(q('pb-stage-refusal-domain:tasks')?.textContent).toBe('작업은 내보내기만 합니다')
    expect(q('pb-stage-refusal-keeper:b')).toBeNull()

    // A card that does not take the cable sends nothing.
    await click('pb-stage-drop-domain:tasks')
    expect(dockCalls).toEqual([])
  })

  it('drops the cable on a card that takes it and hands the patch after the drop to the rack', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await mount({ patch, dock, dockTargets, onDocked, groupNameById: new Map() })
    await click('pb-stage-link-keeper:a')
    await targetCalls[0]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))

    await click('pb-stage-drop-keeper:b')
    expect(dockCalls).toHaveLength(1)
    expect(dockCalls[0]!.draft).toEqual({ id: 'diamond', toml: renderPatchToml(patch) })
    expect(dockCalls[0]!.subject).toEqual({ kind: 'cable_from_card', address: 'keeper:a' })
    expect(dockCalls[0]!.target).toEqual({ kind: 'in_card', address: 'keeper:b' })
    expect(dockCalls[0]!.answers).toEqual([])

    const after = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: after, focusModule: 'keeper:b' }))
    expect(onDocked.mock.calls).toEqual([[after, '연결을 더했습니다: a → b']])
    expect(q('pb-stage-held')).toBeNull()
    expect(container.querySelectorAll('[data-testid^="pb-stage-link-"]')).toHaveLength(4)
  })

  it('takes no second press while a drop is on its way, and takes one again when it did not arrive', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await mount({ patch, dock, dockTargets, onDocked: () => {}, groupNameById: new Map() })
    await click('pb-stage-link-keeper:a')
    await targetCalls[0]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
    const drop = (address: string) => q(`pb-stage-drop-${address}`) as HTMLButtonElement
    expect(drop('keeper:b').textContent?.trim()).toBe('여기에 잇기')

    await click('pb-stage-drop-keeper:b')
    // The pressed card says so, and no card takes a press until the answer comes.
    expect(drop('keeper:b').textContent?.trim()).toBe('잇는 중…')
    expect(drop('keeper:b').getAttribute('aria-busy')).toBe('true')
    expect(drop('keeper:na').textContent?.trim()).toBe('여기에 잇기')
    expect(drop('keeper:na').getAttribute('aria-busy')).toBe('false')
    expect(DIAMOND_CARDS.map((address) => drop(address).disabled)).toEqual([true, true, true, true])
    await click('pb-stage-drop-keeper:b')
    await click('pb-stage-drop-keeper:na')
    expect(dockCalls).toHaveLength(1)
    // The cable can still be put down.
    expect((q('pb-stage-held-cancel') as HTMLButtonElement).disabled).toBe(false)

    await dockCalls[0]!.answer({ ok: false, error: { kind: 'network', status: null, code: null, message: 'offline', retryable: true } })
    expect(q('pb-stage-drop-notice')?.textContent).toContain('offline')
    expect(drop('keeper:b').textContent?.trim()).toBe('여기에 잇기')
    expect(DIAMOND_CARDS.map((address) => drop(address).disabled)).toEqual([false, false, false, false])
    await click('pb-stage-drop-keeper:na')
    expect(dockCalls).toHaveLength(2)
    expect(dockCalls[1]!.target).toEqual({ kind: 'in_card', address: 'keeper:na' })
  })

  it('shows the questions a drop raises and sends the answers with the same drop', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked })
    await click('pb-stage-link-keeper:na')
    await targetCalls[0]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
    await click('pb-stage-drop-keeper:b')
    await dockCalls[0]!.answer(
      ok({
        kind: 'needs_answers',
        questions: [{ kind: 'flag', fieldId: 'exclude_actor', prompt: '보낸 쪽은 빼기', required: false, defaultFlag: true }],
        rejected: null,
      }),
    )
    const form = q('pb-dock-questions')!
    expect(form.getAttribute('aria-label')).toBe('na에서 꺼낸 케이블 → b')
    // Only the two cards of the drop stay marked.
    expect(DIAMOND_CARDS.map((address) => q(`pb-stage-card-${address}`)?.getAttribute('data-held'))).toEqual([
      'false', 'false', 'false', 'true',
    ])
    expect(DIAMOND_CARDS.map((address) => q(`pb-stage-card-${address}`)?.getAttribute('data-takes'))).toEqual([
      null, null, 'true', null,
    ])
    // While the questions are open the cards offer nothing else.
    expect(container.querySelector('button[data-testid^="pb-stage-drop-"]')).toBeNull()
    expect(q('pb-stage-held')).toBeNull()

    await act(async () => {
      fireEvent.submit(form)
    })
    expect(dockCalls).toHaveLength(2)
    expect(dockCalls[1]!.target).toEqual({ kind: 'in_card', address: 'keeper:b' })
    expect(dockCalls[1]!.answers).toEqual([{ kind: 'flag', fieldId: 'exclude_actor', flag: true }])
    expect((q('pb-dockq-submit') as HTMLButtonElement).disabled).toBe(true)

    // Answers that are not enough come back with more to answer.
    await dockCalls[1]!.answer(
      ok({
        kind: 'needs_answers',
        questions: [
          { kind: 'flag', fieldId: 'exclude_actor', prompt: '보낸 쪽은 빼기', required: false, defaultFlag: true },
          { kind: 'select', fieldId: 'wake', prompt: '언제 깨울까요', required: true, options: [{ key: 'now', label: '바로' }], defaultKey: null },
        ],
        rejected: { fieldId: 'wake', refusal: null, detail: 'missing answer: wake' },
      }),
    )
    expect(q('pb-dockq-wake')?.getAttribute('data-wrong')).toBe('true')
    expect((q('pb-dockq-submit') as HTMLButtonElement).disabled).toBe(false)

    await act(async () => {
      fireEvent.submit(q('pb-dock-questions')!)
    })
    const after = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await dockCalls[2]!.answer(ok({ kind: 'docked', patch: after, focusModule: null }))
    expect(onDocked.mock.calls).toEqual([[after, '연결을 더했습니다: na → b']])
    expect(q('pb-dock-questions')).toBeNull()
  })

  it('says why a drop did not go through, and lets the reader start again', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked })
    const dropFromAToB = async () => {
      await click('pb-stage-link-keeper:a')
      await targetCalls.at(-1)!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
      await click('pb-stage-drop-keeper:b')
    }

    await dropFromAToB()
    await dockCalls.at(-1)!.answer(ok({ kind: 'refused', code: 'TURNLESS_CYCLE', detail: 'Keeper 턴 없이 도는 고리입니다' }))
    expect(q('pb-stage-drop-notice')?.getAttribute('role')).toBe('alert')
    expect(q('pb-stage-drop-notice')?.textContent).toContain('Keeper 턴 없이 도는 고리')
    expect(q('pb-stage-held')).toBeNull()

    await dropFromAToB()
    // Starting again clears what the last drop said.
    expect(q('pb-stage-drop-notice')).toBeNull()
    await dockCalls.at(-1)!.answer(ok({ kind: 'invalid_draft', reason: 'cable c-9: unknown jack' }))
    expect(q('pb-stage-drop-notice')?.textContent).toContain('unknown jack')

    await dropFromAToB()
    await dockCalls.at(-1)!.answer(err({ kind: 'network', status: null, code: null, message: 'offline', retryable: true }))
    expect(q('pb-stage-drop-notice')?.textContent).toContain('offline')

    await click('pb-stage-held-cancel')
    await click('pb-stage-link-keeper:a')
    await targetCalls.at(-1)!.answer(ok({ kind: 'invalid_draft', reason: 'missing [patch]' }))
    expect(q('pb-stage-drop-notice')?.textContent).toContain('missing [patch]')
    expect(q('pb-stage-held')).toBeNull()

    // An answer for another number of cards cannot be matched to the cards.
    await click('pb-stage-link-keeper:a')
    await targetCalls.at(-1)!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES] }))
    expect(q('pb-stage-drop-notice')?.textContent).toContain('자리 수와 다른 답')
    expect(q('pb-stage-held')).toBeNull()
    expect(container.querySelector('button[data-testid^="pb-stage-drop-"]')).toBeNull()
    expect(onDocked).not.toHaveBeenCalled()
  })

  it('puts the cable down, and takes no answer that comes after', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked })
    await click('pb-stage-link-keeper:a')
    await targetCalls[0]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
    await click('pb-stage-drop-keeper:b')
    await click('pb-stage-held-cancel')
    expect(dockCalls[0]!.signal.aborted).toBe(true)
    expect(q('pb-stage-held')).toBeNull()

    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), focusModule: null }))
    expect(onDocked).not.toHaveBeenCalled()
  })

  it('lets go of a cable when the patch under it changes', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    const docking = { dock, dockTargets, onDocked }
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), ...docking })
    await click('pb-stage-link-keeper:a')
    await targetCalls[0]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
    await click('pb-stage-drop-keeper:b')

    // The same cables, another document object: the rack replaced its patch.
    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), ...docking })
    expect(q('pb-stage-held')).toBeNull()
    expect(container.querySelector('button[data-testid^="pb-stage-drop-"]')).toBeNull()
    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), focusModule: null }))
    expect(onDocked).not.toHaveBeenCalled()

    // The first document comes back as the same object, as when a preview
    // ends: what was held over it is not held again, and its drop is not taken.
    const first = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await view.rerender({ patch: first, ...docking })
    await click('pb-stage-link-keeper:a')
    await targetCalls[1]!.answer(ok({ kind: 'checked', checks: [TAKES, TAKES, TAKES, TAKES] }))
    await click('pb-stage-drop-keeper:b')
    await view.rerender({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), ...docking })
    await view.rerender({ patch: first, ...docking })
    expect(q('pb-stage-held')).toBeNull()
    expect(container.querySelectorAll('[data-testid^="pb-stage-link-"]')).toHaveLength(4)
    expect(dockCalls[1]!.signal.aborted).toBe(true)
    await dockCalls[1]!.answer(ok({ kind: 'docked', patch: first, focusModule: null }))
    expect(onDocked).not.toHaveBeenCalled()
  })

  /* ── Putting a module on the rack, and moving a card ─────────────── */

  /** The seven places a module has on the diamond: four new stages, three stage feet. */
  const allTake = (count: number) => ok({ kind: 'checked' as const, checks: Array.from({ length: count }, () => TAKES) })

  it('lists the modules a reader can put on the rack, and asks where the chosen one can go', async () => {
    const { targetCalls, dock, dockTargets } = deferredDocking()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked: () => {} })
    expect(q('pb-stage-templates')).toBeNull()
    await click('pb-stage-add')
    expect([...q('pb-stage-templates')!.querySelectorAll('.pb-stage-drawer-label')].map((el) => el.textContent)).toEqual([
      'Keeper', '그룹', '도구', 'Add-on', '예약', '조건', '분기',
    ])

    await click('pb-stage-template-GROUP')
    expect(q('pb-stage-templates')).toBeNull()
    expect(q('pb-stage-add')).toBeNull()
    expect(targetCalls).toHaveLength(1)
    expect(targetCalls[0]!.subject).toEqual({ kind: 'template', template: 'GROUP' })
    expect(targetCalls[0]!.targets).toHaveLength(7)
    expect(q('pb-stage-held')?.textContent).toContain('새 그룹 모듈: 놓을 수 있는 자리를 읽는 중')
    // No place is offered until the server has answered.
    expect(container.querySelector('[data-testid^="pb-stage-gap-"]')).toBeNull()

    await targetCalls[0]!.answer(
      ok({
        kind: 'checked',
        checks: [TAKES, TAKES, TAKES, TAKES, { takes: false, code: 'OUT_OF_BOUNDS', detail: '고정한 단에는 더 놓을 수 없습니다' }, TAKES, TAKES],
      }),
    )
    expect(q('pb-stage-held')?.textContent).toContain('놓을 자리를 고르세요: 새 그룹 모듈')
    expect([0, 1, 2, 3].map((i) => (q(`pb-stage-gap-${i}`) as HTMLButtonElement).disabled)).toEqual([false, false, false, false])
    expect((q('pb-stage-slot-0') as HTMLButtonElement).disabled).toBe(true)
    expect((q('pb-stage-slot-0') as HTMLButtonElement).title).toBe('고정한 단에는 더 놓을 수 없습니다')
    expect((q('pb-stage-slot-1') as HTMLButtonElement).disabled).toBe(false)
    // A module is not dropped on a card: the cards offer nothing while one is carried.
    expect(container.querySelector('button[data-testid^="pb-stage-drop-"]')).toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-link-"]')).toBeNull()

    // Put down, the list is closed again and can be opened anew.
    await click('pb-stage-held-cancel')
    expect(q('pb-stage-add')).not.toBeNull()
    expect(q('pb-stage-templates')).toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-gap-"]')).toBeNull()
  })

  it('offers a walk that has no card yet, and asks the server where it can stand', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    const walks: PatchbayPatch['walks'] = [
      { id: 'guest', keeper: 'a', tools: [], memory: 'none', review: 'guest-check', sites: [], runtime: null, instructions: '' },
      { id: 'guest-check', keeper: 'a', tools: [], memory: 'none', review: null, sites: [], runtime: null, instructions: '' },
    ]
    const patch: PatchbayPatch = { ...patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), walks }
    const view = await mount({ patch, dock, dockTargets, onDocked })
    await click('pb-stage-add')
    expect(q('pb-stage-walk-guest')?.textContent).toContain('walk guest')
    // The walk that only reviews takes no cable, so there is no card to put down for it.
    expect(q('pb-stage-walk-guest-check')).toBeNull()

    // The server is asked about the walk by its address, as about a card that is moved.
    await click('pb-stage-walk-guest')
    expect(targetCalls[0]!.subject).toEqual({ kind: 'module', address: 'walk:guest' })
    expect(q('pb-stage-held')?.textContent).toContain('walk guest: 놓을 수 있는 자리를 읽는 중')
    await targetCalls[0]!.answer(allTake(7))
    await click('pb-stage-gap-3')
    expect(dockCalls[0]!.subject).toEqual({ kind: 'module', address: 'walk:guest' })

    const after: PatchbayPatch = {
      ...patchOf('diamond', DIAMOND_CABLES, {
        ...DIAMOND_LAYOUT,
        bays: [
          ...DIAMOND_LAYOUT.bays,
          { index: 3, bayId: 'stage-4', title: '4단', pinned: true, modules: [{ address: 'walk:guest', kind: 'WALK', slotIndex: 0 }] },
        ],
      }),
      walks,
    }
    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: after, focusModule: 'walk:guest' }))
    expect(onDocked).toHaveBeenCalledWith(after, 'walk guest 카드를 꽂았습니다 (맨 뒤 새 단)')

    // With a card on the stages, the walk is drawn from there and the drawer does not list it.
    await view.rerender({ patch: after, dock, dockTargets, onDocked })
    expect(q('pb-stage-link-walk:guest')).not.toBeNull()
    await click('pb-stage-add')
    expect(q('pb-stage-walk-guest')).toBeNull()
  })

  it('offers a way back when the server has no schedule to select', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked })
    await click('pb-stage-add')
    await click('pb-stage-template-SCHEDULE')
    await targetCalls[0]!.answer(allTake(7))
    await click('pb-stage-gap-0')
    await dockCalls[0]!.answer(ok({
      kind: 'needs_answers',
      questions: [{ kind: 'select', fieldId: 'schedule_id', prompt: '예약 ID', required: true, options: [], defaultKey: null }],
      rejected: null,
    }))
    expect((q('pb-dockq-input-schedule_id') as HTMLSelectElement).disabled).toBe(true)
    expect(q('pb-dockq-schedule_id')?.querySelector('[role="status"]')).not.toBeNull()
    expect((q('pb-dockq-submit') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.submit(q('pb-dock-questions')!) })
    expect(dockCalls).toHaveLength(1)
    expect(onDocked).not.toHaveBeenCalled()
    await click('pb-dockq-cancel')
    expect(q('pb-dock-questions')).toBeNull()
    expect(q('pb-stage-add')).not.toBeNull()
  })

  it('asks for a schedule ID and displays the source after the server binds it', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const docking = { dock, dockTargets, onDocked: vi.fn() }
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    const view = await mount({ patch, ...docking })
    await click('pb-stage-add')
    await click('pb-stage-template-SCHEDULE')
    expect(targetCalls[0]!.subject).toEqual({ kind: 'template', template: 'SCHEDULE' })
    await targetCalls[0]!.answer(allTake(7))
    await click('pb-stage-gap-0')
    expect(dockCalls[0]!.subject).toEqual({ kind: 'template', template: 'SCHEDULE' })
    const id = ' DJ.out.밤\n'
    const address = 'schedule:.%20DJ%2Eout%2E%EB%B0%A4%0A'
    await dockCalls[0]!.answer(ok({
      kind: 'needs_answers',
      questions: [{ kind: 'select', fieldId: 'schedule_id', prompt: '예약 ID', required: true, options: [{ key: id, label: id }], defaultKey: null }],
      rejected: null,
    }))
    await act(async () => {
      fireEvent.change(q('pb-dockq-input-schedule_id')!, { target: { value: id } })
      fireEvent.submit(q('pb-dock-questions')!)
    })
    expect(dockCalls[1]!.answers).toEqual([{ kind: 'text', fieldId: 'schedule_id', text: id }])

    const after = patchOf('diamond', DIAMOND_CABLES, {
      ...DIAMOND_LAYOUT,
      bays: [
        ...DIAMOND_LAYOUT.bays,
        { index: 3, bayId: 'stage-4', title: '4단', pinned: true, modules: [{ address, kind: 'SCHEDULE', slotIndex: 0 }] },
      ],
    })
    await dockCalls[1]!.answer(ok({ kind: 'docked', patch: after, focusModule: address }))
    await view.rerender({ patch: after, ...docking })
    expect(q(`pb-stage-card-${address}`)?.textContent).toContain('예약')
    expect(q(`pb-stage-card-${address}`)?.textContent).toContain(id)
  })

  it('puts a new module on a new stage after the server has its name, and marks the card that arrived', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    const docking = { dock, dockTargets, onDocked }
    const view = await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), ...docking })
    await click('pb-stage-add')
    await click('pb-stage-template-KEEPER')
    await targetCalls[0]!.answer(allTake(7))

    await click('pb-stage-gap-3')
    expect(dockCalls[0]!.subject).toEqual({ kind: 'template', template: 'KEEPER' })
    expect(dockCalls[0]!.target).toEqual({ kind: 'bay_gap', insertIndex: 3 })
    expect(dockCalls[0]!.answers).toEqual([])
    await dockCalls[0]!.answer(
      ok({
        kind: 'needs_answers',
        questions: [{ kind: 'text', fieldId: 'keeper_name', prompt: '연결할 Keeper 이름', required: true, placeholder: 'scout', suggestions: ['scout'], slug: false }],
        rejected: null,
      }),
    )
    expect(q('pb-dock-questions')!.getAttribute('aria-label')).toBe('새 Keeper 모듈 → 맨 뒤 새 단')
    // While the questions are open no other place is offered.
    expect(container.querySelector('[data-testid^="pb-stage-gap-"]')).toBeNull()

    await act(async () => {
      fireEvent.input(q('pb-dockq-input-keeper_name')!, { target: { value: 'scout' } })
    })
    await act(async () => {
      fireEvent.submit(q('pb-dock-questions')!)
    })
    expect(dockCalls[1]!.target).toEqual({ kind: 'bay_gap', insertIndex: 3 })
    expect(dockCalls[1]!.answers).toEqual([{ kind: 'text', fieldId: 'keeper_name', text: 'scout' }])

    const withScout: PatchbayRackLayout = {
      ...DIAMOND_LAYOUT,
      bays: [
        ...DIAMOND_LAYOUT.bays,
        { index: 3, bayId: 'stage-4', title: '4단', pinned: true, modules: [{ address: 'keeper:scout', kind: 'KEEPER', slotIndex: 0 }] },
      ],
    }
    const after = patchOf('diamond', DIAMOND_CABLES, withScout)
    await dockCalls[1]!.answer(ok({ kind: 'docked', patch: after, focusModule: 'keeper:scout' }))
    expect(onDocked.mock.calls).toEqual([[after, '새 Keeper 모듈을 꽂았습니다 (맨 뒤 새 단)']])
    expect(q('pb-dock-questions')).toBeNull()

    // The rack takes the patch; the new card is drawn and marked as the one that arrived.
    await view.rerender({ patch: after, ...docking })
    expect(q('pb-stage-card-keeper:scout')?.getAttribute('data-arrived')).toBe('true')
    expect(q('pb-stage-card-keeper:a')?.getAttribute('data-arrived')).toBe('false')
    // Another patch with a card of the same address does not carry the mark.
    await view.rerender({ patch: patchOf('other', DIAMOND_CABLES, withScout), ...docking })
    expect(q('pb-stage-card-keeper:scout')?.getAttribute('data-arrived')).toBe('false')
    await view.rerender({ patch: after, ...docking })
    expect(q('pb-stage-card-keeper:scout')?.getAttribute('data-arrived')).toBe('true')
    // Picking something else up clears the mark.
    await click('pb-stage-link-keeper:a')
    expect(q('pb-stage-card-keeper:scout')?.getAttribute('data-arrived')).toBe('false')
  })

  it('keeps every card as tall as it was while something is carried', async () => {
    const { targetCalls, dock, dockTargets } = deferredDocking()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked: () => {} })
    const rows = () => container.querySelectorAll('.pb-stage-card-actions').length
    expect(rows()).toBe(4)
    // A card: no card is a place for it, and each keeps its row, empty.
    await click('pb-stage-move-keeper:na')
    expect(rows()).toBe(4)
    await targetCalls[0]!.answer(allTake(7))
    expect(rows()).toBe(4)
    expect(q('pb-stage-card-keeper:a')?.querySelector('.pb-stage-card-actions')?.children).toHaveLength(0)
    await click('pb-stage-held-cancel')
    // A cable: the same while the server is asked.
    await click('pb-stage-link-keeper:a')
    expect(rows()).toBe(4)
  })

  it('offers no place once the patch cannot be edited here, and still lets the thing be put down', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const patch = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    const docking = { dock, dockTargets, onDocked: () => {} }
    const view = await mount({ patch, ...docking })
    await click('pb-stage-move-keeper:na')
    await targetCalls[0]!.answer(
      ok({ kind: 'checked', checks: [{ takes: false, code: 'OUT_OF_BOUNDS', detail: '고정한 단 앞에는 놓을 수 없습니다' }, TAKES, TAKES, TAKES, TAKES, TAKES, TAKES] }),
    )
    // A place that does not take the card says why to a reader who does not see the tooltip.
    expect(q('pb-stage-gap-0')?.getAttribute('aria-label')).toBe('맨 앞 새 단: 고정한 단 앞에는 놓을 수 없습니다')
    expect(q('pb-stage-gap-1')?.getAttribute('aria-label')).toBe('입구 뒤 새 단')

    await view.rerender({ patch, ...docking, connectBlockedReason: '읽기 전용입니다.' })
    expect(container.querySelector('[data-testid^="pb-stage-gap-"], [data-testid^="pb-stage-slot-"]')).toBeNull()
    expect(dockCalls).toEqual([])
    await click('pb-stage-held-cancel')
    expect(q('pb-stage-held')).toBeNull()
  })

  it('measures the sockets again when a card changes height', async () => {
    const observed: Element[] = []
    const resized: Array<() => void> = []
    class FakeResizeObserver {
      private readonly callback: () => void
      constructor(callback: () => void) {
        this.callback = callback
        resized.push(() => this.callback())
      }
      observe(el: Element) {
        observed.push(el)
      }
      disconnect() {
        observed.length = 0
      }
    }
    vi.stubGlobal('ResizeObserver', FakeResizeObserver)
    try {
      await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT) })
      // Every card is watched: one that grows moves the sockets below it.
      expect(observed.filter((el) => el instanceof HTMLElement && el.dataset.pbStageCard !== undefined)).toHaveLength(4)
      const path = () => q('pb-stage-wire-f1')?.querySelector('.pb-stage-wire-line')?.getAttribute('d')
      const before = path()

      vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
        if (this.dataset.pbStageJack !== undefined) return new DOMRect(40, 140, 10, 10)
        if (this.dataset.pbStageCard !== undefined) return new DOMRect(20, 120, 200, 60)
        return new DOMRect(0, 0, 900, 400)
      })
      await act(async () => {
        resized.forEach((fire) => fire())
        await new Promise((resolve) => window.requestAnimationFrame(() => resolve(null)))
      })
      expect(path()).not.toBe(before)
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('moves a card to the foot of another stage', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT), dock, dockTargets, onDocked })
    await click('pb-stage-move-keeper:na')
    expect(targetCalls[0]!.subject).toEqual({ kind: 'module', address: 'keeper:na' })
    expect(q('pb-stage-card-keeper:na')?.getAttribute('data-held')).toBe('true')
    await targetCalls[0]!.answer(allTake(7))
    expect(q('pb-stage-held')?.textContent).toContain('놓을 자리를 고르세요: na 카드')
    expect(q('pb-stage')?.getAttribute('data-carrying')).toBe('true')

    await click('pb-stage-slot-1')
    expect(dockCalls[0]!.subject).toEqual({ kind: 'module', address: 'keeper:na' })
    expect(dockCalls[0]!.target).toEqual({ kind: 'bay_slot', bayIndex: 1, slotIndex: 2 })
    // Until the server answers, the place that was pressed says so and no place takes a press.
    const places = [...container.querySelectorAll<HTMLButtonElement>('[data-testid^="pb-stage-gap-"], [data-testid^="pb-stage-slot-"]')]
    expect(places).toHaveLength(7)
    expect(places.every((place) => place.disabled)).toBe(true)
    expect(places.filter((place) => place.getAttribute('aria-busy') === 'true').map((place) => place.dataset.testid)).toEqual(['pb-stage-slot-1'])
    await click('pb-stage-slot-1')
    await click('pb-stage-gap-0')
    expect(dockCalls).toHaveLength(1)
    const after = patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT)
    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: after, focusModule: 'keeper:na' }))
    expect(onDocked.mock.calls).toEqual([[after, 'na 카드를 옮겼습니다 (2단 맨 아래)']])
    expect(q('pb-stage')?.getAttribute('data-carrying')).toBe('false')
  })

  it('offers the first stage of a rack that has no module yet', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = deferredDocking()
    const onDocked = vi.fn()
    await mount({ patch: patchOf('blank', [], { bays: [], cables: [] }), dock, dockTargets, onDocked })
    expect(q('pb-stage-empty')?.textContent).toContain('「+ 모듈 꽂기」')

    await click('pb-stage-add')
    await click('pb-stage-template-TOOL')
    expect(targetCalls[0]!.targets).toEqual([{ kind: 'bay_gap', insertIndex: 0 }])
    await targetCalls[0]!.answer(allTake(1))
    expect(q('pb-stage-gap-0')?.textContent).toContain('첫 단')

    await click('pb-stage-gap-0')
    expect(dockCalls[0]!.target).toEqual({ kind: 'bay_gap', insertIndex: 0 })
    const after = patchOf('blank', [], {
      bays: [{ index: 0, bayId: 'stage-1', title: '1단', pinned: true, modules: [{ address: 'tool:masc_transition', kind: 'TOOL', slotIndex: 0 }] }],
      cables: [],
    })
    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: after, focusModule: 'tool:masc_transition' }))
    expect(onDocked.mock.calls).toEqual([[after, '새 도구 모듈을 꽂았습니다 (첫 단)']])
  })

  it('points at the shelf when a rack with no module cannot be changed here', async () => {
    await mount({ patch: patchOf('blank', [], { bays: [], cables: [] }) })
    expect(q('pb-stage-empty')?.textContent).toContain('선반 보기')
    expect(q('pb-stage-add')).toBeNull()
  })

  /* ── The Keepers on the cards ───────────────────────────────────── */

  const BUILDERS: PatchbayGroup = {
    id: 'builders',
    name: 'App Builders',
    description: '',
    instructions: '',
    goals: [],
    members: [
      { name: 'b-1', status: 'BUSY' },
      { name: 'b-2', status: 'IDLE' },
    ],
    requiredIdentities: [],
    outJacks: [],
    checks: [],
    checkRuns: null,
  }
  /** Tasks go to the builders; one builder, b-1, also has a card of its own, and so does a Keeper in no group. */
  const CREW_CABLES: readonly PatchbayCable[] = [
    cable('to-builders', 'domain:tasks.out.task_submitted', 'group:builders.in.dispatch_one'),
    cable('to-b1', 'domain:tasks.out.task_submitted', 'keeper:b-1.in.inbox'),
    cable('to-loner', 'domain:tasks.out.task_submitted', 'keeper:loner.in.inbox'),
  ]
  const CREW_LAYOUT: PatchbayRackLayout = {
    bays: [
      { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
      {
        index: 1,
        bayId: 'stage-2',
        title: '2단',
        pinned: false,
        modules: [
          { address: 'group:builders', kind: 'GROUP', slotIndex: 0 },
          { address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 1 },
          { address: 'keeper:loner', kind: 'KEEPER', slotIndex: 2 },
        ],
      },
    ],
    cables: [
      { cableId: 'to-builders', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
      { cableId: 'to-b1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 1 },
      { cableId: 'to-loner', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 2 },
    ],
  }
  const KEEPER_NOW: KeeperNowIndex = new Map([
    ['b-2', {
      name: 'b-2',
      statusKind: 'working',
      statusLabel: '작업 진행',
      tone: 'ok',
      startedAtMs: null,
      whatText: '결제 버튼을 고치는 중',
      whyText: null,
      whereText: 'worktree pay-button',
    }],
  ])
  function rosterWith(overrides: Partial<StageRoster> = {}): StageRoster {
    return {
      groups: new Map([['group:builders', BUILDERS]]),
      keepers: new Map<string, SeatedKeeper>(
        BUILDERS.members.map((member) => [`keeper:${member.name}`, { kind: 'member', group: BUILDERS, member }]),
      ),
      keeperNow: KEEPER_NOW,
      turnsObservation: null,
      openKeeperKey: null,
      keeperCardId: 'keeper-details',
      onToggleKeeper: () => {},
      inboundFor: (groupAddress) => ({
        kind: 'patch',
        enabled: true,
        lines: [{ id: 'to-builders', flowText: `작업 제출 → ${groupAddress}`, wakeText: '즉시 깨움', activityText: null }],
      }),
      groupAddressOf: (group) => `group:${group.id}`,
      memberKeyOf: (group, member) => `${group.id}:${member.name}`,
      directKeyOf: (name) => `@${name}`,
      ...overrides,
    }
  }
  const crew = () => patchOf('crew', CREW_CABLES, CREW_LAYOUT)

  it('shows no Keeper when the rack gives no roster', async () => {
    await mount({ patch: crew() })
    expect(container.querySelector('.pb-stage-members')).toBeNull()
    expect(q('pb-stage-keeper-keeper:b-1')).toBeNull()
    expect(q('pb-stage-card-keeper:b-1')?.querySelector('.pb-stage-title')?.textContent?.trim()).toBe('b-1')
  })

  it('gives a Keeper in no group, on its own card, the chip status and the card the shelf gives it', async () => {
    const onToggleKeeper = vi.fn()
    const loner: SeatedKeeper = { kind: 'direct', name: 'loner', address: 'keeper:loner' }
    const roster = rosterWith({
      keepers: new Map([...rosterWith().keepers, ['keeper:loner', loner]]),
      keeperNow: new Map([...KEEPER_NOW, ['loner', {
        name: 'loner',
        statusKind: 'running' as const,
        statusLabel: '실행 중',
        tone: 'info' as const,
        startedAtMs: null,
        whatText: '배포 로그를 읽는 중',
        whyText: null,
        whereText: '로컬',
      }]]),
      openKeeperKey: '@loner',
      onToggleKeeper,
    })
    await mount({ patch: crew(), roster })
    const title = q('pb-stage-keeper-keeper:loner') as HTMLElement
    expect(title.dataset.status).toBe('busy')
    expect(q('pb-stage-keeper-keeper:loner-progress')?.textContent).toContain('실행 중')
    const card = q('pb-stage-card-keeper:loner')!.querySelector('[data-testid="pb-keeper-card-loner"]')!
    expect(card.textContent).toContain('배포 로그를 읽는 중')
    // Its cables end at the Keeper itself, and it has no patchbay read of a model turn.
    expect(card.textContent).toContain('Keeper로 들어오는 신호')
    expect(card.textContent).toContain('작업 제출 → keeper:loner')
    expect(card.querySelector('[data-testid="pb-keeper-card-turn-loner"]')).toBeNull()

    await click('pb-stage-keeper-keeper:loner')
    expect(onToggleKeeper.mock.calls).toEqual([['@loner']])
  })

  it('lists a group card\'s members and asks the rack to open the one that is pressed', async () => {
    const onToggleKeeper = vi.fn()
    await mount({ patch: crew(), roster: rosterWith({ onToggleKeeper }) })
    const members = [...q('pb-stage-card-group:builders')!.querySelectorAll<HTMLButtonElement>('.pb-member')]
    expect(members.map((el) => [
      el.querySelector('.pb-member-name')?.textContent,
      el.dataset.status,
      el.getAttribute('aria-expanded'),
      el.querySelector('.pb-keeper-progress')?.textContent?.trim() ?? null,
    ])).toEqual([
      // b-1 has no list row, so its dot is the patchbay's read; b-2's row says what it does.
      ['b-1', 'busy', 'false', null],
      ['b-2', 'idle', 'false', '작업 진행'],
    ])
    // No card is open until the rack says which.
    expect(container.querySelector('.pb-keeper-card')).toBeNull()

    await click('pb-stage-member-builders:b-2')
    expect(onToggleKeeper.mock.calls).toEqual([['builders:b-2']])
  })

  it('opens the status card of the member the rack names, under its group card', async () => {
    const onToggleKeeper = vi.fn()
    // b-2 has no card of its own on the stages.
    await mount({ patch: crew(), roster: rosterWith({ openKeeperKey: 'builders:b-2', onToggleKeeper }) })
    const groupCard = q('pb-stage-card-group:builders')!
    const card = groupCard.querySelector('[data-testid="pb-keeper-card-b-2"]')!
    expect(q('pb-stage-member-builders:b-2')?.getAttribute('aria-expanded')).toBe('true')
    expect(q('pb-stage-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('false')
    expect(card.textContent).toContain('결제 버튼을 고치는 중')
    expect(card.textContent).not.toContain('Patchbay 표시')
    // The cables are the ones that end at the member's group.
    expect(card.textContent).toContain('작업 제출 → group:builders')

    await act(async () => {
      fireEvent.click(card.querySelector('.pb-icon-x')!)
    })
    expect(onToggleKeeper.mock.calls).toEqual([['builders:b-2']])
  })

  it('opens the same card from a Keeper\'s own card, when the Keeper is in a group', async () => {
    const onToggleKeeper = vi.fn()
    const view = await mount({ patch: crew(), roster: rosterWith({ onToggleKeeper }) })
    const title = q('pb-stage-keeper-keeper:b-1') as HTMLButtonElement
    expect(title.textContent?.trim()).toBe('b-1')
    expect(title.dataset.status).toBe('busy')
    expect(title.getAttribute('aria-expanded')).toBe('false')
    await click('pb-stage-keeper-keeper:b-1')
    expect(onToggleKeeper.mock.calls).toEqual([['builders:b-1']])

    await view.rerender({ patch: crew(), roster: rosterWith({ openKeeperKey: 'builders:b-1', onToggleKeeper }) })
    expect(q('pb-stage-keeper-keeper:b-1')?.getAttribute('aria-expanded')).toBe('true')
    const ownCard = q('pb-stage-card-keeper:b-1')!.querySelector('[data-testid="pb-keeper-card-b-1"]')
    // The cables it lists end at the Keeper's group, as on the group card.
    expect(ownCard?.textContent).toContain('작업 제출 → group:builders')
    expect(ownCard?.textContent).toContain(patchbayMemberLabel('BUSY'))
    // The status card is in one place: the group's card marks the member and does not repeat it.
    expect(container.querySelectorAll('[data-testid="pb-keeper-card-b-1"]')).toHaveLength(1)
    expect(q('pb-stage-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('true')

    // A Keeper in no group has no turn status the rack knows: its title is not pressed.
    expect(q('pb-stage-keeper-keeper:loner')).toBeNull()
    expect(q('pb-stage-card-keeper:loner')?.querySelector('.pb-stage-title')?.textContent?.trim()).toBe('loner')
  })

  it('says a group card has nobody when the group has no member', async () => {
    await mount({
      patch: crew(),
      roster: rosterWith({ groups: new Map([['group:builders', { ...BUILDERS, members: [] }]]), keepers: new Map() }),
    })
    expect(q('pb-stage-card-group:builders')?.querySelector('.pb-stage-members')?.textContent).toContain('배정된 Keeper 없음')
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

  it('remeasures a different jack with the same socket count and ignores a vanished hover target', async () => {
    const view = await mount({
      patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT),
      hoveredCableId: 'deleted',
    })
    expect(q('pb-stage-wire-f1')?.getAttribute('data-dimmed')).toBe('false')
    const rewired = DIAMOND_CABLES.map((cable) => cable.fromJack === 'domain:tasks.out.task_submitted'
      ? { ...cable, fromJack: 'domain:tasks.out.task_done' } : cable)
    await view.rerender({ patch: patchOf('diamond', rewired, DIAMOND_LAYOUT) })
    await waitFor(() => {
      expect(q('pb-stage-jack-domain:tasks.out.task_done')).not.toBeNull()
      expect(q('pb-stage-wire-f1')).not.toBeNull()
      expect(q('pb-stage-wire-f2')).not.toBeNull()
    })
  })

  it('lights the wire at work and says who works, without moving it', async () => {
    const work = '지금 작업 중: a(3분째)'
    await mount({
      patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT),
      workByCable: new Map([['f1', work]]),
    })
    const f1 = q('pb-stage-wire-f1')!
    expect(f1.getAttribute('data-at-work')).toBe('true')
    expect(f1.querySelectorAll('.pb-wire-work, .pb-wire-work-end')).toHaveLength(2)
    expect(f1.querySelector('title')?.textContent).toContain(work)
    expect(f1.getAttribute('aria-label')).toContain(work)
    expect(f1.getAttribute('data-pulsing')).toBe('false')
    const f2 = q('pb-stage-wire-f2')!
    expect(f2.getAttribute('data-at-work')).toBe('false')
    expect(f2.querySelector('.pb-wire-work, .pb-wire-work-end')).toBeNull()
  })

  it('renders live wire pulse packets, endpoint plug rings, focus dimming, card pulse glow, and trigger wizard shortcut', async () => {
    const onHover = vi.fn()
    const onWizard = vi.fn()
    await mount({
      patch: patchOf('diamond', DIAMOND_CABLES, DIAMOND_LAYOUT),
      selectedCableId: 'f1',
      hoveredCableId: null,
      onHoverCable: onHover,
      onOpenTriggerWizard: onWizard,
      activity: {
        byCable: new Map([['f1', [{ kind: 'observed', key: 'dispatch', delayMs: 0, durationMs: 640, hopIndex: 0 }]]]),
        observedIds: new Set(['f1']),
        reachedJacks: new Set(['domain:tasks.out.task_submitted', 'keeper:a.in.inbox']),
        reachedModules: new Set(['domain:tasks', 'keeper:a']),
      },
    })

    const f1 = q('pb-stage-wire-f1')!
    const f2 = q('pb-stage-wire-f2')!
    expect(f1.getAttribute('data-pulsing')).toBe('true')
    expect(f1.getAttribute('data-dimmed')).toBe('false')
    expect(q('pb-stage-observed-f1')).not.toBeNull()
    expect(f1.querySelectorAll('.pb-stage-plug-ring')).toHaveLength(2)
    expect(f1.querySelectorAll('.pb-stage-plug-dot')).toHaveLength(2)
    expect(f1.getAttribute('data-activity')).toBe('observed')
    expect(f2.hasAttribute('data-activity')).toBe(false)
    expect(f1.compareDocumentPosition(f2) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    expect(f2.getAttribute('data-dimmed')).toBe('true')
    expect(q('pb-stage-observed-f2')).toBeNull()
    expect(q('pb-stage-card-keeper:a')?.getAttribute('data-pulsed')).toBe('true')
    expect(q('pb-stage-card-keeper:b')?.getAttribute('data-pulsed')).toBe('false')

    fireEvent.mouseEnter(f2)
    fireEvent.mouseLeave(f2)
    expect(onHover.mock.calls).toEqual([['f2'], [null]])

    await click('pb-stage-trigger-wizard')
    expect(onWizard).toHaveBeenCalledTimes(1)
  })
})
