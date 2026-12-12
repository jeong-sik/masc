// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { h } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import { buildFlowList } from './lanes-flows'
import { FlowSection } from './lanes-flows-view'
import { CableWakeLog, type CableWake, type CableWakesOutcome } from './patchbay-cable-wakes'
import type {
  PatchbayCable,
  PatchbayGroup,
  PatchbayPatch,
  PatchbayQueuedWake,
  PatchbayQueuedWakesOutcome,
  PatchbayQueuedWakesRead,
  PatchbayRackLayout,
  PatchbayRoutedCable,
  PatchbaySnapshot,
} from './patchbay-model'
import {
  decodeQueuedWakes,
  QUEUED_WAKES_TEXT,
  queuedBeyondLogText,
  queuedWakesFailedText,
  unreadQueuesText,
  withQueuedWakes,
} from './patchbay-queued-wakes'
import { defaultPatchbayTransport } from './patchbay-relay'

/** A moment the fixtures read time against, in epoch seconds. */
const NOW_SEC = 1_800_000_000
const MINUTE = 60
const HOUR = 3600

const NETWORK_ERROR: ApiError = { kind: 'network', status: null, code: null, message: 'offline', retryable: true }

function queuedWake(over: Partial<PatchbayQueuedWake> = {}): PatchbayQueuedWake {
  return {
    patchId: 'handoff',
    cableId: 'ab',
    scheduleId: 'patchbay-wake-1',
    keeperName: 'k-1',
    queuedAt: NOW_SEC - 3 * HOUR,
    ...over,
  }
}

function queuedRead(wakes: readonly PatchbayQueuedWake[], unread: readonly string[] = []): PatchbayQueuedWakesOutcome {
  return {
    kind: 'queued',
    wakes,
    unreadQueues: unread.map((keeperName) => ({ keeperName, detail: 'the queue file does not decode' })),
  }
}

describe('decodeQueuedWakes', () => {
  it('reads the queued wakes and the Keepers whose queue the server could not read', () => {
    const read = decodeQueuedWakes({
      __typename: 'PatchbayQueuedWakes',
      wakes: [{ patchId: 'p', cableId: 'c', scheduleId: 's-1', keeperName: 'ada', queuedAt: 1_700_000_000.5 }],
      unreadQueues: [{ keeperName: 'bob', detail: 'bad json' }],
    })
    expect(read).toEqual(ok({
      kind: 'queued',
      wakes: [{ patchId: 'p', cableId: 'c', scheduleId: 's-1', keeperName: 'ada', queuedAt: 1_700_000_000.5 }],
      unreadQueues: [{ keeperName: 'bob', detail: 'bad json' }],
    }))
  })

  it('keeps why the schedule ledger could not be read, and refuses an answer it does not know', () => {
    expect(decodeQueuedWakes({ __typename: 'PatchbayQueuedWakesUnreadable', detail: 'schedules.json: bad json' }))
      .toEqual(ok({ kind: 'unreadable', detail: 'schedules.json: bad json' }))
    expect(decodeQueuedWakes({ __typename: '%other' }).ok).toBe(false)
  })
})

describe('the default transport reads the queued wakes', () => {
  beforeEach(() => {
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  function answerWith(data: unknown): void {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () =>
      new Response(JSON.stringify({ data }), { status: 200, headers: { 'content-type': 'application/json' } }))
  }
  const read = () => defaultPatchbayTransport.queuedWakes!(new AbortController().signal)

  it('hands back what Query.patchbayQueuedWakes answered', async () => {
    answerWith({
      patchbayQueuedWakes: {
        __typename: 'PatchbayQueuedWakes',
        wakes: [{ patchId: 'p', cableId: 'c', scheduleId: 's-1', keeperName: 'ada', queuedAt: 1_700_000_000 }],
        unreadQueues: [],
      },
    })
    expect(await read()).toEqual(ok(queuedRead([
      { patchId: 'p', cableId: 'c', scheduleId: 's-1', keeperName: 'ada', queuedAt: 1_700_000_000 },
    ])))
  })

  // The flow rows' snapshot read waits on this read: thrown, it would take the patch list down with it.
  it('answers a failed read, never a thrown error, when the answer is of another shape', async () => {
    answerWith({ patchbay: { patches: [] } })
    const missing = await read()
    expect(missing.ok).toBe(false)

    vi.restoreAllMocks()
    resetRelayEnvironmentForTest()
    answerWith({ patchbayQueuedWakes: { __typename: 'PatchbayQueuedWakesFuture' } })
    const unknown = await read()
    expect(unknown.ok).toBe(false)
  })
})

function cableOf(id: string, over: Partial<PatchbayCable> = {}): PatchbayCable {
  return {
    id,
    fromJack: 'keeper:k-0.out.task_submitted',
    toJack: 'keeper:k-1.in.inbox',
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastDigest: null,
    lastSubjectKey: null,
    lastFiredAt: null,
    ...over,
  }
}

function routed(cableId: string, fromBay: number, toBay: number): PatchbayRoutedCable {
  const geometry = toBay > fromBay ? 'FORWARD' : toBay === fromBay ? 'INTRA_BAY' : 'FEEDBACK'
  return { cableId, geometry, fromBay, fromSlot: 0, toBay, toSlot: 0 }
}

/** One module per stage, in the order given. */
function layoutOf(addresses: readonly string[], cables: readonly PatchbayRoutedCable[]): PatchbayRackLayout {
  return {
    bays: addresses.map((address, index) => ({
      index,
      bayId: `bay-${index}`,
      title: '',
      pinned: false,
      modules: [{ address, kind: address.startsWith('group:') ? 'GROUP' : 'KEEPER', slotIndex: 0 }],
    })),
    cables,
  }
}

function patchOf(over: Partial<PatchbayPatch>): PatchbayPatch {
  return {
    id: 'handoff',
    name: '넘겨주기',
    description: '',
    enabled: true,
    operatorAuthority: false,
    archetype: null,
    toml: '',
    utilities: [],
    cables: [],
    inserts: [],
    ...over,
  }
}

/** A Keeper hands to a Keeper, who hands to a group. */
function handoffPatch(over: Partial<PatchbayPatch> = {}): PatchbayPatch {
  return patchOf({
    layout: layoutOf(['keeper:k-0', 'keeper:k-1', 'group:crew'], [routed('ab', 0, 1), routed('bc', 1, 2)]),
    cables: [
      cableOf('ab', { lastFiredAt: NOW_SEC - 3 * HOUR }),
      cableOf('bc', { fromJack: 'keeper:k-1.out.task_submitted', toJack: 'group:crew.in.dispatch_one' }),
    ],
    ...over,
  })
}

const CREW: PatchbayGroup = {
  id: 'crew',
  name: '크루',
  description: '',
  instructions: '',
  goals: [],
  members: [{ name: 'k-2', status: 'IDLE' }],
  inboxDepth: 0,
  inboxItems: [],
  outJacks: [],
}

function snapshotOf(patches: readonly PatchbayPatch[], queuedWakes?: PatchbayQueuedWakesRead): PatchbaySnapshot {
  return {
    groups: [CREW],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches,
    refusedPatches: [],
    templates: [],
    refusedTemplates: [],
    availableTools: [],
    availableAddons: [],
    outJacks: [],
    goalThroughput: { linkedGoalIds: [] },
    stateError: null,
    pendingDeliveries: null,
    ...(queuedWakes === undefined ? {} : { queuedWakes }),
  }
}

describe('withQueuedWakes: a snapshot read asks which wakes are still queued in the same round', () => {
  const snapshot = snapshotOf([handoffPatch()])
  const signal = new AbortController().signal

  it('hands the answer back on the snapshot', async () => {
    const queued = queuedRead([queuedWake()])
    const transport = withQueuedWakes({
      loadSnapshot: vi.fn(async (_signal: AbortSignal) => ok(snapshot)),
      queuedWakes: vi.fn(async (_signal: AbortSignal) => ok(queued)),
    })
    const read = await transport.loadSnapshot(signal)
    expect(read).toEqual(ok({ ...snapshot, queuedWakes: queued }))
    expect(transport.queuedWakes).toHaveBeenCalledTimes(1)
  })

  it('keeps the snapshot when the ask fails, and says the ask failed', async () => {
    const transport = withQueuedWakes({
      loadSnapshot: async (_signal: AbortSignal) => ok(snapshot),
      queuedWakes: async (): Promise<Result<PatchbayQueuedWakesOutcome, ApiError>> => err(NETWORK_ERROR),
    })
    expect(await transport.loadSnapshot(signal)).toEqual(
      ok({ ...snapshot, queuedWakes: { kind: 'failed', message: 'offline' } }),
    )
  })

  it('fails when the snapshot fails, and leaves a transport that cannot ask as it is', async () => {
    const failing = withQueuedWakes({
      loadSnapshot: async (_signal: AbortSignal): Promise<Result<PatchbaySnapshot, ApiError>> => err(NETWORK_ERROR),
      queuedWakes: async () => ok(queuedRead([])),
    })
    expect(await failing.loadSnapshot(signal)).toEqual(err(NETWORK_ERROR))

    const plain = { loadSnapshot: async () => ok(snapshot) }
    expect(withQueuedWakes(plain)).toBe(plain)
  })
})

describe('a flow row says which of its wakes a Keeper has not taken yet', () => {
  const listOf = (patches: readonly PatchbayPatch[], queued?: PatchbayQueuedWakesRead) =>
    buildFlowList({
      snapshot: snapshotOf(patches, queued),
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      nowSec: NOW_SEC,
    })
  const queuedOf = (list: ReturnType<typeof listOf>) =>
    list.on.map((row) => [
      row.id,
      row.tracks
        .flatMap((track) => track.stages)
        .flatMap((stage) => stage.stations.map((station) => [station.address, station.queued])),
      row.queuedElsewhere,
    ])

  it('counts a wake at the module its cable ends at: a Keeper, or the group whose member was woken', () => {
    const list = listOf([handoffPatch()], queuedRead([
      queuedWake({ cableId: 'ab', scheduleId: 's-1', queuedAt: NOW_SEC - 47 * MINUTE }),
      queuedWake({ cableId: 'ab', scheduleId: 's-2', queuedAt: NOW_SEC - 3 * HOUR }),
      queuedWake({ cableId: 'bc', scheduleId: 's-3', keeperName: 'k-2', queuedAt: NOW_SEC - 2 * MINUTE }),
    ]))
    expect(queuedOf(list)).toEqual([
      [
        'handoff',
        [
          ['keeper:k-0', null],
          ['keeper:k-1', { count: 2, since: NOW_SEC - 3 * HOUR, word: '큐에 남은 깨움 2건 · 3시간 전부터' }],
          ['group:crew', { count: 1, since: NOW_SEC - 2 * MINUTE, word: '큐에 남은 깨움 1건 · 2분 전부터' }],
        ],
        null,
      ],
    ])
    expect(list.queuedError).toBeNull()
    expect(list.unreadQueues).toEqual([])
  })

  it('leaves out the wakes of another patch, even one whose cable has the same id', () => {
    const list = listOf(
      [handoffPatch(), handoffPatch({ id: 'other', name: '다른 패치' })],
      queuedRead([queuedWake({ patchId: 'other' })]),
    )
    const k1 = (rowId: string) =>
      list.on.find((row) => row.id === rowId)?.tracks[0]?.stages[1]?.stations[0]?.queued?.count ?? null
    expect([k1('handoff'), k1('other')]).toEqual([null, 1])
  })

  it('says on the row the wakes no module on a stage receives', () => {
    // A patch the server sent no layout for draws no stage.
    const noLayout = patchOf({ cables: handoffPatch().cables })
    const unknownCable = queuedWake({ cableId: 'gone', scheduleId: 's-9', queuedAt: NOW_SEC - 5 * MINUTE })
    expect(queuedOf(listOf([noLayout], queuedRead([queuedWake()])))).toEqual([
      ['handoff', [], { count: 1, since: NOW_SEC - 3 * HOUR, word: '큐에 남은 깨움 1건 · 3시간 전부터' }],
    ])
    expect(listOf([handoffPatch()], queuedRead([unknownCable])).on[0]?.queuedElsewhere).toEqual({
      count: 1,
      since: NOW_SEC - 5 * MINUTE,
      word: '큐에 남은 깨움 1건 · 5분 전부터',
    })
  })

  it('marks nothing and says why when the queued wakes were not read', () => {
    const unreadable = listOf([handoffPatch()], { kind: 'unreadable', detail: 'schedules.json: bad json' })
    const failed = listOf([handoffPatch()], { kind: 'failed', message: 'offline' })
    const notAsked = listOf([handoffPatch()])
    expect([unreadable.queuedError, failed.queuedError, notAsked.queuedError])
      .toEqual(['schedules.json: bad json', 'offline', null])
    for (const list of [unreadable, failed, notAsked]) {
      expect(queuedOf(list)).toEqual([
        ['handoff', [['keeper:k-0', null], ['keeper:k-1', null], ['group:crew', null]], null],
      ])
    }
  })

  it('names the Keepers whose queue the server could not read', () => {
    expect(listOf([handoffPatch()], queuedRead([], ['k-1', 'k-2'])).unreadQueues).toEqual(['k-1', 'k-2'])
  })

  it('draws the count beside the receiving module, and the reason when nothing could be read', () => {
    const sectionOf = (queued: PatchbayQueuedWakesRead, patch = handoffPatch()) =>
      render(h(FlowSection, {
        read: { kind: 'value', snapshot: snapshotOf([patch], queued), refreshError: null },
        activityByKeeper: new Map(),
        rack: null,
        goals: [],
        offOpen: false,
        onOffOpenChange: () => undefined,
        onOpenPatch: () => undefined,
        onOpenKeeper: () => undefined,
        onOpenPatchbay: () => undefined,
      }))

    const alsoVia = cableOf('also-via', { fromJack: 'group:crew.out.task_submitted', wake: 'CARRY' })
    const patch = handoffPatch({
      cables: [...handoffPatch().cables, alsoVia],
      layout: layoutOf(['keeper:k-0', 'keeper:k-1', 'group:crew'], [
        routed('ab', 0, 1), routed('bc', 1, 2), routed('also-via', 2, 1),
      ]),
    })
    const shared = queuedWake({ queuedAt: Date.now() / 1000 - 3 * HOUR })
    const marked = sectionOf(queuedRead([shared, { ...shared, cableId: 'also-via' }], ['k-2']), patch)
    const stations = [...marked.getByTestId('lanes-flow-handoff').querySelectorAll('.ln-flow-station')]
    expect(stations.map((station) => station.querySelector('.ln-flow-queued')?.textContent ?? null))
      .toEqual([null, '큐에 남은 깨움 1건 · 3시간 전부터', null])
    expect(marked.getByTestId('lanes-flows-queued-unread').textContent).toContain(unreadQueuesText(['k-2']))
    expect(marked.queryByTestId('lanes-flows-queued-failed')).toBeNull()
    marked.unmount()

    const failed = sectionOf({ kind: 'failed', message: 'offline' })
    expect(failed.getByTestId('lanes-flows-queued-failed').textContent).toContain(queuedWakesFailedText('offline'))
    expect(failed.container.querySelector('.ln-flow-queued')).toBeNull()
  })
})

describe('the wake log marks the wakes still in a Keeper queue', () => {
  const wakeOf = (scheduleId: string, keeperName: string, minutesAgo: number): CableWake => ({
    scheduleId,
    keeperName,
    requestedAt: NOW_SEC - minutesAgo * MINUTE,
    dueAt: NOW_SEC - minutesAgo * MINUTE,
    status: 'succeeded',
  })
  const WAKES: CableWakesOutcome = {
    kind: 'wakes',
    newest: [wakeOf('s-new', 'k-1', 2), wakeOf('s-old', 'k-1', 200), wakeOf('s-other', 'k-9', 300)],
    total: 3,
  }

  async function openLog(
    readQueued?: () => Promise<Result<PatchbayQueuedWakesOutcome, ApiError>>,
    cableId = 'ab',
    wake: PatchbayCable['wake'] = 'NOW',
  ) {
    const view = render(h(CableWakeLog, {
      patchId: 'handoff',
      cableId,
      wake,
      read: async () => ok(WAKES),
      ...(readQueued === undefined ? {} : { readQueued }),
      nowSec: NOW_SEC,
    }))
    fireEvent.click(view.getByTestId('pb-cable-wakes-btn'))
    await waitFor(() => expect(view.getAllByTestId('pb-cable-wake')).toHaveLength(3))
    const rows = view.getAllByTestId('pb-cable-wake').map((row) => [
      row.getAttribute('data-queued'),
      row.querySelector('.pb-cable-wake-status')?.textContent?.trim(),
      row.querySelector('.pb-cable-wake-status')?.getAttribute('data-tone'),
    ])
    const notes = view.queryAllByTestId('pb-cable-wakes-queued-note').map((note) => note.textContent?.trim())
    return { view, rows, notes }
  }

  it('says a wake of this cable is still queued where the ledger says it was delivered', async () => {
    const { rows, notes } = await openLog(async () => ok(queuedRead([
      queuedWake({ scheduleId: 's-old' }),
      // Another cable's wake, and another patch's wake with this cable's id: neither is this log's.
      queuedWake({ scheduleId: 's-new', cableId: 'bc' }),
      queuedWake({ scheduleId: 's-other', patchId: 'other' }),
    ])))
    const delivered = rows[0]
    expect(rows).toEqual([
      delivered,
      // Not the tone of a fault: a running turn may be reading the wake.
      ['true', QUEUED_WAKES_TEXT.inQueue, 'info'],
      delivered,
    ])
    expect(delivered?.[0]).toBe('false')
    expect(delivered?.[1]).not.toBe(QUEUED_WAKES_TEXT.inQueue)
    // What the mark means is said in the log, not only in a tooltip.
    expect(notes).toEqual([QUEUED_WAKES_TEXT.untilTurnEnds])
  })

  it('marks the same queued schedule in both contributing cable logs', async () => {
    const shared = queuedWake({ scheduleId: 's-old' })
    const read = async () => ok(queuedRead([shared, { ...shared, cableId: 'also-via' }]))
    for (const [cable, mode] of [['ab', 'NOW'], ['also-via', 'CARRY']] as const) {
      const { view, rows } = await openLog(read, cable, mode)
      expect(rows.map((row) => row[0])).toEqual(['false', 'true', 'false'])
      view.unmount()
    }
  })

  it('counts the queued wakes of this cable that are older than the rows it shows', async () => {
    const { rows, notes } = await openLog(async () => ok(queuedRead([
      queuedWake({ scheduleId: 's-old' }),
      queuedWake({ scheduleId: 's-before-the-log' }),
      queuedWake({ scheduleId: 's-long-before-the-log' }),
    ])))
    expect(rows.map((row) => row[0])).toEqual(['false', 'true', 'false'])
    expect(notes).toEqual([queuedBeyondLogText(2), QUEUED_WAKES_TEXT.untilTurnEnds])
  })

  it('names a Keeper of the log whose queue could not be read, and no Keeper the log does not show', async () => {
    const named = await openLog(async () => ok(queuedRead([], ['k-9', 'elsewhere'])))
    expect(named.notes).toEqual([unreadQueuesText(['k-9'])])
    expect(named.rows.map((row) => row[0])).toEqual(['false', 'false', 'false'])
    named.view.unmount()

    const unnamed = await openLog(async () => ok(queuedRead([], ['elsewhere'])))
    expect(unnamed.notes).toEqual([])
  })

  it('keeps the ledger rows and says why when the queued wakes could not be read', async () => {
    const failed = await openLog(async () => err(NETWORK_ERROR))
    expect(failed.notes).toEqual([queuedWakesFailedText('offline')])
    expect(failed.rows.map((row) => row[0])).toEqual(['false', 'false', 'false'])
    failed.view.unmount()

    const unreadable = await openLog(async () => ok({ kind: 'unreadable', detail: 'schedules.json: bad json' }))
    expect(unreadable.notes).toEqual([queuedWakesFailedText('schedules.json: bad json')])
    unreadable.view.unmount()

    const cannotAsk = await openLog()
    expect(cannotAsk.notes).toEqual([])
    expect(cannotAsk.rows.map((row) => row[0])).toEqual(['false', 'false', 'false'])
  })
})
