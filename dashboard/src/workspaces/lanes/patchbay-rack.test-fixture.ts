// What the tests of the rack share: a snapshot, a transport, the mounted rack and the ways to press it.
import { exampleSignals } from './patchbay-example-signals'
import { afterEach, beforeEach, expect, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import * as observer from '../../core/observer'
import type { ObserverFrame, ObserverListener } from '../../core/observer'
import type { PatchbayPatch, PatchbaySnapshot, PatchbayTemplate } from '../../patchbay/patchbay-model'
import { JACK_DRAG_START_DISTANCE_PX } from './patchbay-jack-drag'
import { PatchbayRack } from './patchbay-rack'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

/** A saved patch with a cable opens in 보기, and wiring it starts with 「편집 시작」. */
export async function startEditing(root: ParentNode, modules: 'connected' | 'all' = 'connected'): Promise<void> {
  const toggle = root.querySelector<HTMLButtonElement>('[data-testid="pb-mode-toggle"]')
  expect(toggle?.dataset.mode).toBe('view')
  await act(async () => {
    fireEvent.click(toggle!)
  })
  expect(toggle?.dataset.mode).toBe('edit')
  if (modules === 'all') {
    const all = root.querySelector<HTMLButtonElement>('[data-testid="pb-all-modules"]')!
    if (all.getAttribute('aria-pressed') !== 'true') await act(async () => { fireEvent.click(all) })
    expect(all.getAttribute('aria-pressed')).toBe('true')
  }
}

/** In the preset sheet, opens the step of a group and checks or clears one Keeper there. */
export async function toggleSeat(root: ParentNode, groupId: string, name: string): Promise<void> {
  await act(async () => {
    fireEvent.click(root.querySelector<HTMLButtonElement>(`[data-testid="pb-preset-step-${groupId}"]`)!)
  })
  await act(async () => {
    fireEvent.click(root.querySelector<HTMLInputElement>(`[data-testid="pb-preset-seat-${groupId}-${name}"]`)!)
  })
}

export function leavePage(): boolean {
  const event = new Event('beforeunload', { cancelable: true })
  window.dispatchEvent(event)
  return event.defaultPrevented
}

export let container: HTMLDivElement

/** Each test mounts the rack in a new container, with fixed geometry for its shelves and jacks. */
export function setUpRack(): void {
  // A patch left unsaved outlives the rack for the signed-in session. Each test starts a new one.
  beforeEach(() => {
    bumpSessionEpoch()
  })

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // Provide deterministic two-shelf horizontal geometry so happy-dom renders corridor SVG cables.
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.dataset.testid === 'patchbay-chassis') {
        return new DOMRect(0, 0, 1180, 560)
      }
      if (this.dataset.pbCorridor === 'true') {
        return new DOMRect(14, 224, 1152, 114)
      }
      const jack = this.dataset.pbJack
      if (jack) {
        let hash = 0
        for (let i = 0; i < jack.length; i += 1) hash = (hash * 31 + jack.charCodeAt(i)) % 980
        const isBot = this.dataset.pbShelf === 'bot'
        return new DOMRect(60 + hash, isBot ? 345 : 200, 18, 18)
      }
      return new DOMRect(0, 0, 120, 28)
    })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })
}

export function makeMockTransport(
  savedCalls: Array<{ id: string; toml: string }>,
  assignedCalls: Array<{ keeperName: string; groupId: string | null }> = [],
): PatchbayTransport {
  return {
    loadSnapshot: vi.fn(async () => ok(makeFixtureSnapshot())),
    savePatch: vi.fn(async (id: string, toml: string) => {
      savedCalls.push({ id, toml })
      const base = makeFixtureSnapshot().patches[0]!
      return ok({ kind: 'saved' as const, patch: { ...base, id, toml } })
    }),
    deletePatch: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
    saveGroup: vi.fn(async (input) => ok({
      kind: 'saved' as const,
      group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
    })),
    deleteGroup: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
    setKeeperGroup: vi.fn(async (keeperName: string, groupId: string | null) => {
      assignedCalls.push({ keeperName, groupId })
      return ok({ kind: 'updated' as const, keeperName, groupId })
    }),
  }
}

export const blankRackSnapshot = (): PatchbaySnapshot => ({
  ...makeFixtureSnapshot(),
  outJacks: [
    { jack: OUT_JACK, produced: true, exampleInput: 'task', signalCases: [exampleSignals.submission] },
    { jack: 'group:builders.out.task_submitted', produced: true, exampleInput: 'work', signalCases: [exampleSignals.submission] },
    { jack: 'group:builders.out.all_idle', produced: true, exampleInput: 'fixed', signalCases: [exampleSignals.idle] },
    { jack: 'schedule:morning.out.tick', produced: true, exampleInput: 'fixed',
      signalCases: [{ canNameActor: false, filters: ['has_ref_schedule_occurrence'] }] },
    { jack: 'addon:run1/wkbl.out.summary', produced: true, exampleInput: 'fixed', signalCases: [exampleSignals.publication] },
    { jack: 'addon:run1/wkbl.out.task_submitted', produced: true, exampleInput: 'fixed', signalCases: [exampleSignals.publication] },
  ],
  patches: [{
    id: 'blank-rack',
    revision: 'blank-original',
    name: 'blank-rack',
    description: '',
    enabled: true,
    operatorAuthority: false,
    toml: '',
    walks: [],
    utilities: [],
    cables: [],
  }],
})

export const OUT_JACK = 'domain:tasks.out.task_submitted'

export const IN_JACK = 'group:builders.in.dispatch_one'

export const jackEl = (jack: string) =>
  container.querySelector(`[data-testid="pb-jack-${jack}"]`) as HTMLButtonElement | null

export const chassisEl = () => container.querySelector('[data-testid="patchbay-chassis"]') as HTMLDivElement

export const armedStrip = () => container.querySelector('[data-testid="patchbay-armed-strip"]')

export const cableCount = () => container.querySelectorAll('[data-cable-id]').length

export const pointerAt = (clientX: number, clientY: number) => ({
  pointerId: 1,
  isPrimary: true,
  button: 0,
  clientX,
  clientY,
})

export async function mountRack(
  snapshot: PatchbaySnapshot | undefined,
  options: {
    readonly requestedPatchId?: string
    readonly canWrite?: boolean
    readonly isAdmin?: boolean
    readonly personalKeepers?: ReadonlySet<string>
    readonly savedCalls?: Array<{ id: string; toml: string }>
    readonly transport?: PatchbayTransport
  } = {},
): Promise<void> {
  await act(async () => {
    render(
      h(PatchbayRack, {
        isAdmin: options.isAdmin ?? true,
        canWrite: options.canWrite ?? true,
        initialSnapshot: snapshot,
        requestedPatchId: options.requestedPatchId,
        personalKeepers: options.personalKeepers,
        transport: options.transport ?? makeMockTransport(options.savedCalls ?? []),
      }),
      { container },
    )
  })
}

/** Presses the 내보냄 jack and moves just far enough for the press to be a drag. */
export async function dragCableOutOf(jack: string): Promise<void> {
  await act(async () => {
    fireEvent.pointerDown(jackEl(jack)!, pointerAt(100, 200))
  })
  await act(async () => {
    fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
  })
}

/** A transport that records each save and answers the first `refusals` of
 *  them as an id already used. */
export function makeRecordingTransport(
  saves: Array<{ id: string; toml: string; createOnly: boolean }>,
  options: { readonly refusals?: number; readonly listedAfterRefusal?: PatchbaySnapshot } = {},
): PatchbayTransport {
  const base = makeMockTransport([])
  let refusalsLeft = options.refusals ?? 0
  return {
    ...base,
    loadSnapshot: vi.fn(async () => ok(options.listedAfterRefusal ?? makeFixtureSnapshot())),
    savePatch: vi.fn(async (id: string, toml: string, createOnly: boolean) => {
      saves.push({ id, toml, createOnly })
      if (refusalsLeft > 0) {
        refusalsLeft -= 1
        return ok({ kind: 'already_exists' as const, id })
      }
      return base.savePatch(id, toml, createOnly)
    }),
  }
}

/** `spare` has a profile and no group; `acct` is a Keeper the workspace lists without a profile.
 *  Moving members is a 편집 step, so the rack opens in 편집. */
export const mountWithSpareKeepers = async (
  transport: PatchbayTransport,
  options: {
    readonly isAdmin?: boolean
    readonly moreGroups?: PatchbaySnapshot['groups']
    /** The services `builders` asks its members to hold. */
    readonly buildersRequire?: readonly string[]
  } = {},
) => {
  const base = makeFixtureSnapshot()
  const snapshot: PatchbaySnapshot = {
    ...base,
    groups: [
      ...base.groups.map((g) =>
        g.id === 'builders' ? { ...g, requiredIdentities: options.buildersRequire ?? [] } : g,
      ),
      ...(options.moreGroups ?? []),
    ],
    configuredKeeperNames: ['b-1', 'b-2', 'r-1', 'r-2', 'spare'],
  }
  await act(async () => {
    render(
      h(PatchbayRack, {
        isAdmin: options.isAdmin ?? true,
        canWrite: true,
        initialSnapshot: snapshot,
        transport,
        keeperNames: ['acct'],
      }),
      { container },
    )
  })
  await startEditing(container, 'all')
}

export const makeAndReview = (): PatchbayTemplate => {
  const patch: PatchbayPatch = {
    id: 'make-and-review',
    name: '만들고 검수하기',
    description: 'coordinator 는 조정자 Keeper 자리, workers 는 일꾼 그룹 자리예요.',
    enabled: false,
    operatorAuthority: false,
    archetype: 'pipeline',
    cover: null,
    toml: '# the server\'s own text\n[patch]\n',
    walks: [],
    utilities: [],
    cables: [{
      id: 'approved-to-coordinator',
      fromJack: 'group:workers.out.verdict_approved',
      toJack: 'keeper:coordinator.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }],
    layout: { bays: [], cables: [] },
  }
  return { templateId: 'make-and-review', patch, groups: [], card: null }
}

export const openPresetMenu = async () => {
  await act(async () => {
    fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
  })
}

export const templateItem = (id: string) =>
  container.querySelector<HTMLButtonElement>(`[data-testid="pb-template-${id}"]`)

export const leaveRack = async () => {
  await act(async () => {
    render(null, { container })
  })
}

export const q = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)

export const saveButton = () => container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement

export const patchSelect = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement

export const connectByDrag = async () => {
  await dragCableOutOf(OUT_JACK)
  await act(async () => {
    fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
  })
}

export const patchbayChanged = (): ObserverFrame => ({
  id: null,
  event: 'message',
  raw: '',
  data: { type: 'workspace_dataset_changed', dataset: 'patchbay', ts_unix: 1_700_000_200 },
})

export const storedWithCable = (): PatchbaySnapshot => {
  const base = blankRackSnapshot()
  return {
    ...base,
    patches: [{
      ...base.patches[0]!,
      cables: [{
        id: 'stored-cable',
        fromJack: OUT_JACK,
        toJack: IN_JACK,
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      }],
    }],
  }
}

/** Mounts a loading rack whose observer frames, reconnects and gaps the
 *  test sends. The first read answers `first`; each read after it answers
 *  what `next` holds. */
export async function mountListening(
  first: PatchbaySnapshot,
  next: { current: PatchbaySnapshot },
  onShownPatchChange?: (patchId: string | null) => void,
  extraTransport?: Partial<PatchbayTransport>,
) {
  const frameListeners = new Set<ObserverListener>()
  const reconnectListeners = new Set<() => void>()
  const resyncListeners = new Set<(reason: string) => void>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    frameListeners.add(listener)
    return () => { frameListeners.delete(listener) }
  })
  vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
    reconnectListeners.add(listener)
    return () => { reconnectListeners.delete(listener) }
  })
  vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
    resyncListeners.add(listener)
    return () => { resyncListeners.delete(listener) }
  })
  const synced = vi.spyOn(observer, 'markViewSynced').mockImplementation(() => {})
  let reads = 0
  const transport: PatchbayTransport = {
    ...makeMockTransport([]),
    loadSnapshot: vi.fn(async () => {
      reads += 1
      return ok(reads === 1 ? first : next.current)
    }),
    ...extraTransport,
  }
  await act(async () => {
    render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, onShownPatchChange }), { container })
  })
  await waitFor(() => {
    expect(chassisEl().getAttribute('data-loading')).toBe('false')
  })
  const send = async (frame: ObserverFrame) => {
    await act(async () => {
      for (const listener of frameListeners) listener(frame)
    })
  }
  const reconnect = async () => {
    await act(async () => {
      for (const listener of reconnectListeners) listener()
    })
  }
  const resync = async () => {
    await act(async () => {
      for (const listener of resyncListeners) listener('gap')
    })
  }
  return { transport, send, reconnect, resync, synced }
}

// The blank rack and a second stored patch with one cable.
export const twoPatches = (): PatchbaySnapshot => {
  const first = blankRackSnapshot()
  const patch = { ...storedWithCable().patches[0]!, id: 'triage', name: '검토 팀' }
  return { ...first, patches: [first.patches[0]!, patch] }
}

export const choosePatch = async (id: string) => {
  await act(async () => {
    fireEvent.change(patchSelect(), { target: { value: id } })
  })
}

export const previewPreset = async () => {
  await act(async () => {
    fireEvent.click(q('pb-preset-menu-btn')!)
  })
  await act(async () => {
    fireEvent.click(q('pb-preset-preset-it-studio')!)
  })
  expect(q('pb-preset-exit')).not.toBeNull()
}

export const powerButton = () => q('patchbay-toggle-enabled') as HTMLButtonElement
