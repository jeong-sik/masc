// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import type { ApiError } from '../../core/transport'
import { h } from '../../lib/html'
import { ok, type Result } from '../../lib/result'
import { renderPatchToml, type PatchbayCable, type PatchbayPatch, type PatchbayRackLayout } from '../../patchbay/patchbay-model'
import type { DockOutcome, DockSubject, DockTarget, DockTargetsOutcome } from '../../patchbay/patchbay-dock'
import { snapPlace, STAGE_DRAG_START_PX, STAGE_SNAP_REACH_PX, visiblePart, type PlaceBox } from './patchbay-stage-drag'
import { PatchbayStageView, type PatchbayStageViewProps } from './patchbay-stage-view'

describe('snapPlace', () => {
  const box = (key: string, left: number, top: number): PlaceBox => ({ key, left, top, right: left + 100, bottom: top + 50 })
  const boxes = [box('a', 0, 0), box('b', 200, 0)]

  it('is the place the point is inside', () => {
    expect(snapPlace({ x: 250, y: 25 }, boxes, 40)).toBe('b')
  })

  it('is the nearest place within reach', () => {
    // 30 from a's right edge, 70 from b's left edge.
    expect(snapPlace({ x: 130, y: 25 }, boxes, 40)).toBe('a')
    // 60 from a, 40 from b.
    expect(snapPlace({ x: 160, y: 25 }, boxes, 40)).toBe('b')
    // Below a's corner: the distance runs to the corner, not to an edge.
    expect(snapPlace({ x: 124, y: 82 }, boxes, 40)).toBe('a')
    expect(snapPlace({ x: 125, y: 83 }, boxes, 40)).toBeNull()
  })

  it('is no place when none is within reach', () => {
    expect(snapPlace({ x: 150, y: 25 }, boxes, 40)).toBeNull()
    expect(snapPlace({ x: 50, y: 25 }, [], 40)).toBeNull()
  })

  it('is the first listed when two are as near', () => {
    expect(snapPlace({ x: 150, y: 25 }, boxes, 50)).toBe('a')
    expect(snapPlace({ x: 150, y: 25 }, [boxes[1]!, boxes[0]!], 50)).toBe('b')
  })
})

describe('visiblePart', () => {
  const clip = { left: 100, top: 50, right: 500, bottom: 300 }

  it('is the place itself when all of it shows', () => {
    expect(visiblePart({ key: 'a', left: 120, top: 60, right: 220, bottom: 110 }, clip)).toEqual({ key: 'a', left: 120, top: 60, right: 220, bottom: 110 })
  })

  it('is the part that shows when the edge cuts the place', () => {
    expect(visiblePart({ key: 'a', left: 450, top: 250, right: 650, bottom: 350 }, clip)).toEqual({ key: 'a', left: 450, top: 250, right: 500, bottom: 300 })
    expect(visiblePart({ key: 'a', left: 50, top: 20, right: 150, bottom: 100 }, clip)).toEqual({ key: 'a', left: 100, top: 50, right: 150, bottom: 100 })
  })

  it('is nothing when the place is outside, or only touches the edge', () => {
    expect(visiblePart({ key: 'a', left: 520, top: 60, right: 620, bottom: 110 }, clip)).toBeNull()
    expect(visiblePart({ key: 'a', left: 500, top: 60, right: 620, bottom: 110 }, clip)).toBeNull()
    expect(visiblePart({ key: 'a', left: 120, top: 300, right: 220, bottom: 340 }, clip)).toBeNull()
  })
})

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null }
}

/** Tasks go to a; b stands under a with no cable. */
const CABLES: readonly PatchbayCable[] = [
  cable('f1', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox'),
  cable('f2', 'domain:tasks.out.task_submitted', 'keeper:b.in.inbox'),
]
const LAYOUT: PatchbayRackLayout = {
  bays: [
    { index: 0, bayId: 'intake', title: '입구', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
    {
      index: 1,
      bayId: 'stage-2',
      title: '2단',
      pinned: false,
      modules: [
        { address: 'keeper:a', kind: 'KEEPER', slotIndex: 0 },
        { address: 'keeper:b', kind: 'KEEPER', slotIndex: 1 },
      ],
    },
  ],
  cables: [
    { cableId: 'f1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
    { cableId: 'f2', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 1 },
  ],
}
const PATCH: PatchbayPatch = (() => {
  const base: PatchbayPatch = {
    id: 'crew',
    name: 'crew',
    description: '',
    enabled: true,
    operatorAuthority: false,
    archetype: null,
    cover: null,
    toml: '',
    walks: [],
    utilities: [],
    cables: CABLES,
    layout: LAYOUT,
  }
  return { ...base, toml: renderPatchToml(base) }
})()

/** Where each place is on the screen, by its key. The content starts at
 *  (100, 50), so a point on the content is the pointer less that. */
const ORIGIN = { x: 100, y: 50 }
const RECTS: Readonly<Record<string, DOMRect>> = {
  'card:domain:tasks': new DOMRect(120, 80, 200, 60),
  'card:keeper:a': new DOMRect(420, 80, 200, 60),
  'card:keeper:b': new DOMRect(420, 200, 200, 60),
  'gap:0': new DOMRect(104, 80, 22, 200),
  'gap:1': new DOMRect(380, 80, 22, 200),
  'gap:2': new DOMRect(660, 80, 22, 200),
  'slot:0:1': new DOMRect(120, 160, 200, 24),
  'slot:1:2': new DOMRect(420, 280, 200, 24),
}

describe('carrying by drag on the stages', () => {
  let container: HTMLDivElement
  /** What the stages scroll inside, on the screen. */
  let scrollerRect: DOMRect

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    scrollerRect = new DOMRect(ORIGIN.x, ORIGIN.y, 900, 400)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const place = this.dataset.pbStagePlace
      if (place !== undefined && RECTS[place] !== undefined) return RECTS[place]
      if (this.dataset.pbStageJack !== undefined) return new DOMRect(140, 90, 10, 10)
      if (this.classList.contains('pb-stage-scroll')) return scrollerRect
      return new DOMRect(ORIGIN.x, ORIGIN.y, 900, 400)
    })
  })

  afterEach(() => {
    cleanup()
    container.remove()
    vi.restoreAllMocks()
  })

  type Dock = NonNullable<PatchbayStageViewProps['dock']>
  type DockTargets = NonNullable<PatchbayStageViewProps['dockTargets']>

  function docking() {
    const targetCalls: Array<{ subject: DockSubject; answer: (res: Result<DockTargetsOutcome, ApiError>) => Promise<void> }> = []
    const dockCalls: Array<{ subject: DockSubject; target: DockTarget; answer: (res: Result<DockOutcome, ApiError>) => Promise<void> }> = []
    const dockTargets: DockTargets = (_draft, subject) =>
      new Promise((resolve) => {
        targetCalls.push({ subject, answer: async (res) => { await act(async () => { resolve(res) }) } })
      })
    const dock: Dock = (_draft, subject, target) =>
      new Promise((resolve) => {
        dockCalls.push({ subject, target, answer: async (res) => { await act(async () => { resolve(res) }) } })
      })
    return { targetCalls, dockCalls, dockTargets, dock }
  }

  async function mount(props: Partial<PatchbayStageViewProps>) {
    const full: PatchbayStageViewProps = {
      patch: PATCH,
      edited: false,
      viewDraft: undefined,
      groupNameById: new Map(),
      selectedCableId: null,
      onSelectCable: () => {},
      onDocked: () => {},
      ...props,
    }
    let unmount: () => void = () => {}
    await act(async () => {
      unmount = render(h(PatchbayStageView, full), { container }).unmount
    })
    return { unmount: () => unmount() }
  }

  const q = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
  /** The primary pointer with its button down, as it is from the press to the release. */
  const pointer = (clientX: number, clientY: number) => ({ pointerId: 1, isPrimary: true, button: 0, buttons: 1, clientX, clientY })
  const pressOn = async (testId: string, clientX: number, clientY: number) => {
    await act(async () => {
      fireEvent.pointerDown(q(testId)!, pointer(clientX, clientY))
    })
  }
  const moveTo = async (clientX: number, clientY: number) => {
    await act(async () => {
      fireEvent.pointerMove(window, pointer(clientX, clientY))
    })
  }
  const letGo = async (clientX: number, clientY: number) => {
    await act(async () => {
      fireEvent.pointerUp(window, pointer(clientX, clientY))
    })
  }
  const TAKES = { takes: true } as const
  const takeAll = (count: number) => ok({ kind: 'checked' as const, checks: Array.from({ length: count }, () => TAKES) })
  const snapped = () =>
    [...container.querySelectorAll<HTMLElement>('[data-snap="true"][data-pb-stage-place]')].map((el) => el.dataset.pbStagePlace)

  it('leaves a press that does not move to the click', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await pressOn('pb-stage-link-keeper:a', 500, 130)
    await moveTo(500 + STAGE_DRAG_START_PX - 1, 130)
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    await letGo(500 + STAGE_DRAG_START_PX - 1, 130)
    expect(targetCalls).toEqual([])
    expect(dockCalls).toEqual([])
    // A move after the press is over starts nothing.
    await moveTo(700, 300)
    expect(targetCalls).toEqual([])

    // A press that did not move drops nothing, wherever it is let go: the
    // cable picked up by the click in between is still held.
    await pressOn('pb-stage-link-keeper:a', 500, 130)
    await act(async () => {
      fireEvent.click(q('pb-stage-link-keeper:a')!)
    })
    await targetCalls[0]!.answer(takeAll(3))
    await letGo(500, 230)
    expect(dockCalls).toEqual([])
    expect(q('pb-stage-held')).not.toBeNull()
  })

  it('listens to the pointer only while a press is on', async () => {
    const added = vi.spyOn(window, 'addEventListener')
    const removed = vi.spyOn(window, 'removeEventListener')
    const pointerCalls = (spy: typeof added | typeof removed) =>
      spy.mock.calls.map(([type]) => type).filter((type) => type.startsWith('pointer')).sort()
    const { targetCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    expect(pointerCalls(added)).toEqual([])

    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    expect(pointerCalls(added)).toEqual(['pointercancel', 'pointermove', 'pointerup'])
    expect(pointerCalls(removed)).toEqual([])
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await letGo(500, 230)
    expect(pointerCalls(removed)).toEqual(['pointercancel', 'pointermove', 'pointerup'])
    // Every listener taken off is one that was put on.
    for (const [type, listener] of removed.mock.calls) {
      if (!type.startsWith('pointer')) continue
      expect(added.mock.calls.some(([t, l]) => t === type && l === listener)).toBe(true)
    }
  })

  it('ends a press when the pointer moves with no button down', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    // The button was let go where the page did not hear of it: over a menu, or another window.
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await act(async () => {
      fireEvent.pointerMove(window, { ...pointer(500, 230), buttons: 0 })
    })
    expect(targetCalls).toEqual([])
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    // The press is over: a move with the button down again is not its drag.
    await moveTo(520, 240)
    expect(targetCalls).toEqual([])

    // The same in the middle of a drag: the thing stays held and the next click drops nothing.
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await moveTo(500, 230)
    expect(snapped()).toEqual(['card:keeper:b'])
    await act(async () => {
      fireEvent.pointerMove(window, { ...pointer(500, 230), buttons: 0 })
    })
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    expect(q('pb-stage-carry')).toBeNull()
    await letGo(500, 230)
    expect(dockCalls).toEqual([])
    expect(q('pb-stage-held')).not.toBeNull()
  })

  it('pulls no drop to a place the stages have scrolled out of sight', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    // The second stage (from 420 across) is past the right edge of what shows.
    scrollerRect = new DOMRect(ORIGIN.x, ORIGIN.y, 300, 400)
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await moveTo(410, 110)
    expect(snapped()).toEqual([])
    await letGo(410, 110)
    expect(dockCalls).toEqual([])
  })

  it('pulls no drop once the patch cannot be edited here', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    let show: (ui: ReturnType<typeof h>) => void = () => {}
    const props: PatchbayStageViewProps = {
      patch: PATCH,
      edited: false,
      viewDraft: undefined,
      groupNameById: new Map(),
      selectedCableId: null,
      onSelectCable: () => {},
      onDocked: () => {},
      dock,
      dockTargets,
    }
    await act(async () => {
      show = render(h(PatchbayStageView, props), { container }).rerender
    })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await moveTo(500, 230)
    expect(snapped()).toEqual(['card:keeper:b'])
    await act(async () => {
      show(h(PatchbayStageView, { ...props, connectBlockedReason: '읽기 전용입니다.' }))
    })
    await moveTo(500, 232)
    expect(snapped()).toEqual([])
    await letGo(500, 232)
    expect(dockCalls).toEqual([])
  })

  it('lets a new press take over from one whose end never came', async () => {
    const { targetCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    // The pointer was let go where the page did not hear of it.
    await pressOn('pb-stage-link-keeper:a', 500, 130)
    await pressOn('pb-stage-link-keeper:b', 500, 250)
    await moveTo(560, 250)
    expect(targetCalls.map((call) => call.subject)).toEqual([{ kind: 'cable_from_card', address: 'keeper:b' }])
  })

  it('picks a cable up when the press moves, and draws it to the pointer', async () => {
    const { targetCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(300 + STAGE_DRAG_START_PX, 130)

    // Picked up as a click picks it up: the server is asked once.
    expect(targetCalls.map((call) => call.subject)).toEqual([{ kind: 'cable_from_card', address: 'domain:tasks' }])
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('true')
    expect(q('pb-stage-held')).not.toBeNull()
    await moveTo(360, 180)
    expect(targetCalls).toHaveLength(1)
    // The line runs from the side of the card the cables leave by to the
    // pointer, both measured on the content: the card is at 120..320 by 80..140.
    expect(q('pb-stage-ghost')?.getAttribute('d')).toBe(`M ${320 - ORIGIN.x} ${110 - ORIGIN.y} L ${360 - ORIGIN.x} ${180 - ORIGIN.y}`)
    expect(q('pb-stage-carry')?.textContent?.trim()).toBe('작업 전체에서 꺼낸 케이블')
    expect(q('pb-stage-carry')?.style.left).toBe(`${360 - ORIGIN.x}px`)
    expect(q('pb-stage-carry')?.style.top).toBe(`${180 - ORIGIN.y}px`)
  })

  it('drops the cable on the card that pulls it when the pointer is let go', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    const onDocked = vi.fn()
    await mount({ dock, dockTargets, onDocked })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)

    // Until the server has said which cards take the cable, none pulls it.
    await moveTo(500, 230)
    expect(snapped()).toEqual([])
    await targetCalls[0]!.answer(
      ok({ kind: 'checked', checks: [{ takes: false, code: 'OUTPUT_ONLY_TARGET', detail: '작업은 내보내기만 합니다' }, TAKES, TAKES] }),
    )

    // Inside b.
    await moveTo(500, 230)
    expect(snapped()).toEqual(['card:keeper:b'])
    expect(q('pb-stage-carry')?.getAttribute('data-snap')).toBe('true')
    // Between the two cards, nearer a: a's foot is at 140, b's head at 200.
    await moveTo(500, 140 + STAGE_SNAP_REACH_PX - 15)
    expect(snapped()).toEqual(['card:keeper:a'])
    // Out of reach of both.
    await moveTo(760, 20)
    expect(snapped()).toEqual([])
    expect(q('pb-stage-carry')?.getAttribute('data-snap')).toBe('false')
    // A card that does not take the cable pulls nothing, even under the pointer.
    await moveTo(200, 100)
    expect(snapped()).toEqual([])

    await moveTo(500, 230)
    await letGo(500, 230)
    expect(dockCalls.map((call) => [call.subject, call.target])).toEqual([
      [{ kind: 'cable_from_card', address: 'domain:tasks' }, { kind: 'in_card', address: 'keeper:b' }],
    ])
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    expect(q('pb-stage-ghost')).toBeNull()
    expect(q('pb-stage-carry')).toBeNull()
    // The drop is on its way, as after a press on the card.
    expect(q('pb-stage-drop-keeper:b')?.textContent?.trim()).toBe('잇는 중…')

    await dockCalls[0]!.answer(ok({ kind: 'docked', patch: PATCH, focusModule: 'keeper:b' }))
    expect(onDocked.mock.calls).toEqual([[PATCH, '연결을 더했습니다: 작업 전체 → b']])
  })

  it('keeps the thing held when the pointer is let go away from every place', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await letGo(760, 20)
    expect(dockCalls).toEqual([])
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    // Still held: a place can be pressed, and the cable can be put down.
    expect(q('pb-stage-held')).not.toBeNull()
    await act(async () => {
      fireEvent.click(q('pb-stage-drop-keeper:a')!)
    })
    expect(dockCalls.map((call) => call.target)).toEqual([{ kind: 'in_card', address: 'keeper:a' }])
    // Nothing follows the pointer after the drag is over.
    await moveTo(500, 230)
    expect(q('pb-stage-carry')).toBeNull()
  })

  it('drops nothing when the pointer is let go before the server has answered', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(500, 230)
    await letGo(500, 230)
    expect(dockCalls).toEqual([])
    expect(q('pb-stage-held')).not.toBeNull()
    // The answer still lights the places for a press.
    await targetCalls[0]!.answer(takeAll(3))
    expect(q('pb-stage-drop-keeper:b')).not.toBeNull()
  })

  it('moves a card to the place between stages that pulls it', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await pressOn('pb-stage-move-keeper:b', 560, 250)
    await moveTo(540, 250)
    expect(targetCalls.map((call) => call.subject)).toEqual([{ kind: 'module', address: 'keeper:b' }])
    // A card has no cable to draw: only its name follows the pointer.
    expect(q('pb-stage-ghost')).toBeNull()
    expect(q('pb-stage-carry')?.textContent?.trim()).toBe('b 카드')
    await targetCalls[0]!.answer(takeAll(5))

    // 30 to the right of the gap after the last stage; the cards take no card.
    await moveTo(682 + 30, 180)
    expect(snapped()).toEqual(['gap:2'])
    await moveTo(500, 100)
    expect(snapped()).toEqual([])
    await moveTo(682 + 30, 180)
    await letGo(682 + 30, 180)
    expect(dockCalls.map((call) => [call.subject, call.target])).toEqual([
      [{ kind: 'module', address: 'keeper:b' }, { kind: 'bay_gap', insertIndex: 2 }],
    ])
  })

  it('carries a module out of the drawer to the foot of a stage', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await act(async () => {
      fireEvent.click(q('pb-stage-add')!)
    })
    await pressOn('pb-stage-template-KEEPER', 130, 60)
    await moveTo(160, 100)
    expect(targetCalls.map((call) => call.subject)).toEqual([{ kind: 'template', template: 'KEEPER' }])
    expect(q('pb-stage-templates')).toBeNull()
    await targetCalls[0]!.answer(takeAll(5))
    await moveTo(500, 290)
    expect(snapped()).toEqual(['slot:1:2'])
    await letGo(500, 290)
    expect(dockCalls.map((call) => call.target)).toEqual([{ kind: 'bay_slot', bayIndex: 1, slotIndex: 2 }])
  })

  it('starts no drag from another button, a second pointer, or where nothing can be carried', async () => {
    const { targetCalls, dock, dockTargets } = docking()
    await mount({ dock, dockTargets })
    await act(async () => {
      fireEvent.pointerDown(q('pb-stage-link-keeper:a')!, { ...pointer(500, 130), button: 2 })
    })
    await moveTo(600, 200)
    await act(async () => {
      fireEvent.pointerDown(q('pb-stage-link-keeper:a')!, { ...pointer(500, 130), isPrimary: false })
    })
    await moveTo(600, 200)
    expect(targetCalls).toEqual([])

    // Another pointer's moves do not carry this press.
    await pressOn('pb-stage-link-keeper:a', 500, 130)
    await act(async () => {
      fireEvent.pointerMove(window, { ...pointer(600, 200), pointerId: 2 })
    })
    expect(targetCalls).toEqual([])
    await act(async () => {
      fireEvent.pointerUp(window, { ...pointer(600, 200), pointerId: 2 })
    })
    await moveTo(600, 200)
    expect(targetCalls).toHaveLength(1)
  })

  it('ends the drag when the pointer is taken away, and when the stages leave the screen', async () => {
    const { targetCalls, dockCalls, dock, dockTargets } = docking()
    const view = await mount({ dock, dockTargets })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[0]!.answer(takeAll(3))
    await act(async () => {
      fireEvent.pointerCancel(window, pointer(500, 230))
    })
    expect(q('pb-stage')?.getAttribute('data-dragging')).toBe('false')
    await letGo(500, 230)
    expect(dockCalls).toEqual([])

    await act(async () => {
      fireEvent.click(q('pb-stage-held-cancel')!)
    })
    await pressOn('pb-stage-link-domain:tasks', 300, 130)
    await moveTo(340, 130)
    await targetCalls[1]!.answer(takeAll(3))
    view.unmount()
    // The listeners are gone with the stages: letting go drops nothing.
    await letGo(500, 230)
    expect(dockCalls).toEqual([])
  })
})
