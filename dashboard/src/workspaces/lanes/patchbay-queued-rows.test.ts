// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { buildFlowList } from './lanes-flows'
import { FlowSection } from './lanes-flows-view'
import type { CablePassageLine, CablePassagesOutcome } from '../../patchbay/cable-passages'
import { CablePassageLog } from '../../components/patchbay/patchbay-cable-passages'
import type {
  PatchbayCable,
  PatchbayCableWaiting,
  PatchbayGroup,
  PatchbayPatch,
  PatchbayRackLayout,
  PatchbayRoutedCable,
  PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import { QUEUED_ROWS_TEXT, queuedBeyondLogText } from '../../components/patchbay/patchbay-queued-rows'
import { unreadQueuesText } from '../../lib/patchbay-delivery'
import { savedPassageRoute } from './patchbay-rack-cables'

/** A moment the fixtures read time against, in epoch seconds. */
const NOW_SEC = 1_800_000_000
const MINUTE = 60
const HOUR = 3600

const NONE_WAITING: PatchbayCableWaiting = { rowCount: 0, oldestAt: null }

function cableOf(id: string, over: Partial<PatchbayCable> = {}): PatchbayCable {
  return {
    id,
    fromJack: 'keeper:k-0.out.task_submitted',
    toJack: 'keeper:k-1.in.inbox',
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastSubjectKey: null,
    lastFiredAt: null,
    waiting: NONE_WAITING,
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
    walks: [],
    utilities: [],
    cables: [],
    ...over,
  }
}

/** What the server counted for the two cables of the handoff patch. */
interface HandoffWaiting {
  readonly ab: PatchbayCableWaiting | null
  readonly bc: PatchbayCableWaiting | null
}

/** A Keeper hands to a Keeper, who hands to a group. */
function handoffPatch(waiting: HandoffWaiting = { ab: NONE_WAITING, bc: NONE_WAITING }): PatchbayPatch {
  return patchOf({
    layout: layoutOf(['keeper:k-0', 'keeper:k-1', 'group:crew'], [routed('ab', 0, 1), routed('bc', 1, 2)]),
    cables: [
      cableOf('ab', { lastFiredAt: NOW_SEC - 3 * HOUR, waiting: waiting.ab }),
      cableOf('bc', {
        fromJack: 'keeper:k-1.out.task_submitted',
        toJack: 'group:crew.in.dispatch_one',
        waiting: waiting.bc,
      }),
    ],
  })
}

const CREW: PatchbayGroup = {
  id: 'crew',
  name: '크루',
  description: '',
  instructions: '',
  goals: [],
  members: [{ name: 'k-2', status: 'IDLE' }],
  requiredIdentities: [],
  outJacks: [],
  checks: [],
  checkRuns: null,
}

function snapshotOf(
  patches: readonly PatchbayPatch[],
  over: Partial<Pick<PatchbaySnapshot, 'passageReadError' | 'passageUnreadQueues'>> = {},
): PatchbaySnapshot {
  return {
    groups: [CREW],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches,
    refusedPatches: [],
    shutGuestPaths: [],
    templates: [],
    refusedTemplates: [],
    availableTools: [],
    availableAddons: [],
    outJacks: [],
    goalThroughput: { linkedGoalIds: [] },
    passageReadError: null,
    passageUnreadQueues: [],
    passageOldestAt: null,
    passageUnreadableLines: 0,
    ...over,
  }
}

describe('a flow row says which rows of its cables a Keeper queue still holds', () => {
  const listOf = (snapshot: PatchbaySnapshot) =>
    buildFlowList({ snapshot, activityByKeeper: new Map(), rack: null, goals: [], nowSec: NOW_SEC })
  const queuedOf = (list: ReturnType<typeof listOf>) =>
    list.on.map((row) => [
      row.id,
      row.tracks
        .flatMap((track) => track.stages)
        .flatMap((stage) => stage.stations.map((station) => [station.address, station.queued])),
      row.queuedElsewhere,
    ])

  it('counts a cable’s rows at the module the cable ends at: a Keeper, or the group whose member took the row', () => {
    const list = listOf(snapshotOf([handoffPatch({
      ab: { rowCount: 2, oldestAt: NOW_SEC - 3 * HOUR },
      bc: { rowCount: 1, oldestAt: NOW_SEC - 2 * MINUTE },
    })]))
    expect(queuedOf(list)).toEqual([
      [
        'handoff',
        [
          ['keeper:k-0', null],
          ['keeper:k-1', { count: 2, since: NOW_SEC - 3 * HOUR, word: '대기열에 남은 사건 2건 · 3시간 전부터' }],
          ['group:crew', { count: 1, since: NOW_SEC - 2 * MINUTE, word: '대기열에 남은 사건 1건 · 2분 전부터' }],
        ],
        null,
      ],
    ])
    expect(list.passageReadError).toBeNull()
    expect(list.unreadQueues).toEqual([])
  })

  it('says on the row the rows no module on a stage receives', () => {
    // A patch the server sent no layout for draws no stage.
    const waiting = handoffPatch({ ab: { rowCount: 1, oldestAt: NOW_SEC - 3 * HOUR }, bc: NONE_WAITING })
    const noLayout = patchOf({ cables: waiting.cables })
    expect(queuedOf(listOf(snapshotOf([noLayout])))).toEqual([
      ['handoff', [], { count: 1, since: NOW_SEC - 3 * HOUR, word: '대기열에 남은 사건 1건 · 3시간 전부터' }],
    ])
  })

  it('marks nothing and says why when the server gave no count', () => {
    // The passage record was not read: no cable has a count.
    const unread = listOf(snapshotOf([handoffPatch({ ab: null, bc: null })], { passageReadError: 'passages: not a directory' }))
    expect(unread.passageReadError).toBe('passages: not a directory')
    expect(queuedOf(unread)).toEqual([
      ['handoff', [['keeper:k-0', null], ['keeper:k-1', null], ['group:crew', null]], null],
    ])
    // A Keeper's queue was not read: the cable that added a row to it has no count, and the list names the Keeper.
    const oneQueue = listOf(snapshotOf(
      [handoffPatch({ ab: null, bc: { rowCount: 1, oldestAt: NOW_SEC - MINUTE } })],
      { passageUnreadQueues: ['k-1'] },
    ))
    expect(oneQueue.unreadQueues).toEqual(['k-1'])
    expect(oneQueue.on[0]?.tracks[0]?.stages.map((stage) => stage.stations[0]?.queued?.count ?? null)).toEqual([null, null, 1])
  })

  it('draws the count beside the receiving module, and the reason when nothing could be read', () => {
    const sectionOf = (snapshot: PatchbaySnapshot) =>
      render(h(FlowSection, {
        read: { kind: 'value', snapshot, refreshError: null },
        activityByKeeper: new Map(),
        rack: null,
        goals: [],
        offOpen: false,
        onOffOpenChange: () => undefined,
        onOpenPatch: () => undefined,
        onOpenKeeper: () => undefined,
        onOpenPatchbay: () => undefined,
      }))

    const marked = sectionOf(snapshotOf(
      [handoffPatch({ ab: { rowCount: 1, oldestAt: Date.now() / 1000 - 3 * HOUR }, bc: null })],
      { passageUnreadQueues: ['k-2'] },
    ))
    const stations = [...marked.getByTestId('lanes-flow-handoff').querySelectorAll('.ln-flow-station')]
    expect(stations.map((station) => station.querySelector('.ln-flow-queued')?.textContent ?? null))
      .toEqual([null, '대기열에 남은 사건 1건 · 3시간 전부터', null])
    expect(marked.getByTestId('lanes-flows-queued-unread').textContent).toContain(unreadQueuesText(['k-2']))
    expect(marked.queryByTestId('lanes-flows-passages-failed')).toBeNull()
    marked.unmount()

    const failed = sectionOf(snapshotOf([handoffPatch({ ab: null, bc: null })], { passageReadError: 'offline' }))
    expect(failed.getByTestId('lanes-flows-passages-failed').textContent).toContain('offline')
    expect(failed.container.querySelector('.ln-flow-queued')).toBeNull()
  })
})

describe('a cable’s log marks the lines whose row a Keeper queue still holds', () => {
  const lineOf = (subjectKey: string, minutesAgo: number, inQueue: boolean | null): CablePassageLine => ({
    at: NOW_SEC - minutesAgo * MINUTE,
    subjectKey,
    channelId: null,
    keeperName: 'k-1',
    outcome: { kind: 'delivered' },
    inQueue,
  })
  const NEWEST = [lineOf('t-new', 2, false), lineOf('t-old', 200, true), lineOf('t-older', 300, null)]

  it('compares historical configuration to a newer read without relabelling the event', async () => {
    const recorded = 'a'.repeat(64)
    const newest = [
      { ...lineOf('versioned', 2, false), patchRevision: recorded, event: { ref: 'v', verificationId: null, history: null } },
      { ...lineOf('legacy', 20, false), patchRevision: null, event: { ref: 'old', verificationId: null, history: null } },
    ]
    const read = async () => ok<CablePassagesOutcome>({ kind: 'lines', newest, total: 2, waiting: null, unreadQueues: [] })
    const log = (savedRevision: string | null) => h(CablePassageLog, {
      patchId: 'handoff', savedRevision, cableId: 'events', fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'keeper:k-1.in.inbox', recordOldestAt: null, unreadableLines: 0, nowSec: NOW_SEC, read, startOpen: true,
    })
    const view = render(log(recorded))
    fireEvent.click(await view.findByRole('button', { name: 'versioned' }))
    const matched = await view.findByText('배선 판본 · 최근 읽은 저장본과 같음')
    fireEvent.click(matched)
    expect(matched.closest('details')!.open).toBe(true)
    view.rerender(log('c'.repeat(64)))
    expect(view.getByText('배선 판본 · 최근 읽은 저장본과 다름')).toBeTruthy()
    expect(view.getByText(recorded)).toBeTruthy()
    view.rerender(log(null))
    expect(view.getByText('배선 판본 · 저장본 비교 불가')).toBeTruthy()
    view.unmount()
    const old = render(log(recorded))
    fireEvent.click(await old.findByRole('button', { name: 'legacy' }))
    expect(await old.findByText('배선 판본 미기록')).toBeTruthy()
    expect(old.queryByText(recorded)).toBeNull()
  })

  it('opens each exact receiving turn, including a failed attempt before recovery', async () => {
    const requested: (string | undefined)[] = []
    const selected = { ref: 'id-a', verificationId: 'vrf-a' }
    const newest: CablePassageLine[] = [
      { ...lineOf('same-task', 1, false), event: { ...selected, history: {
        keeper: 'k-1', boundary: 'LOG_START', running: null,
        attempts: [
          { ref: 'turn-1', start: 10, end: 20, until: 21, outcome: 'ERRORED' },
          { ref: 'turn-3', start: 24, end: 35, until: 36, outcome: 'COMPLETED' },
        ],
      } } },
      { ...lineOf('same-task', 1, true), keeperName: 'k-2', event: { ...selected, history: {
        keeper: 'k-2', boundary: 'WINDOW_LIMIT', running: { ref: 'turn-2', start: 11 }, attempts: [],
      } } },
      { ...lineOf('same-task', 1, true), keeperName: 'k-3', event: { ...selected, history: null } },
      { ...lineOf('same-task', 1, true), keeperName: 'k-4', event: { ...selected, history: {
        keeper: 'k-4', boundary: 'WINDOW_LIMIT', running: null, attempts: [],
      } } },
      { ...lineOf('same-task', 1, false), keeperName: 'other', event: {
        ref: 'id-b', verificationId: 'vrf-b', history: null,
      } },
    ]
    const view = render(h(CablePassageLog, {
      patchId: 'handoff', cableId: 'ab', fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'group:review.in.broadcast', recordOldestAt: null, unreadableLines: 0, nowSec: NOW_SEC,
      read: async (...args) => {
        requested.push(args[6])
        const lines = newest.map(line => line.event && args[6] !== line.event.ref
          ? { ...line, event: { ...line.event, history: null } }
          : line)
        return ok({ kind: 'lines', newest: lines, total: newest.length, waiting: null, unreadQueues: [] })
      },
    }))
    fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
    const choices = await view.findAllByRole('button', { name: 'same-task' })
    fireEvent.click(choices[0]!)
    expect(await view.findByText('k-2')).toBeTruthy()
    expect(view.queryByText('other')).toBeNull()
    const queued = view.getByText('k-3').closest('li')!
    expect(queued.dataset.queued).toBe('true')
    expect(queued.querySelector('[role="note"]')).toBeNull()
    expect(view.getByText('k-4').closest('li')!.querySelector('[role="note"]')).not.toBeNull()
    const reference = view.getByText('id-a').closest('details')!
    expect(reference.open).toBe(false)
    fireEvent.click(reference.querySelector('summary')!)
    expect(reference.open).toBe(true)
    const timestamps = Array.from(view.getByRole('list', { name: '신호를 받은 턴' })
      .querySelectorAll('time'), time => Date.parse(time.dateTime) / 1000)
    expect(timestamps).toEqual([10, 20, 24, 35])
    const destinations = view.getAllByRole('link').map(link => {
      const params = new URLSearchParams(link.getAttribute('href')!.split('?')[1])
      return ['turn', 'turn_ref', 'from', 'until'].map(field => params.get(field))
    })
    expect(destinations).toEqual([
      ['k-1', 'turn-1', '10', '21'],
      ['k-1', 'turn-3', '24', '36'],
    ])
    fireEvent.click(view.getByRole('button', { name: '전체 기록 보기' }))
    expect(view.getByText('other')).toBeTruthy()
    expect(view.queryByText('id-a')).toBeNull()
    expect(view.queryByRole('link')).toBeNull()
    fireEvent.click(view.getAllByRole('button', { name: 'same-task' }).at(-1)!)
    const unobserved = (await view.findByText('other')).closest('li')!
    expect(requested).toEqual([undefined, 'id-a', 'id-b'])
    expect(unobserved.dataset.queued).toBe('false')
    expect(unobserved.querySelector('[role="note"]')).not.toBeNull()
    expect(view.queryByRole('link')).toBeNull()
  })

  it('can return to the full log after a failed event read', async () => {
    const delivery = { ...lineOf('revision', 1, true), event: {
      ref: 'selected', verificationId: 'vrf-1', history: null,
    } }
    const requested: (string | undefined)[] = []
    const view = render(h(CablePassageLog, {
      patchId: 'handoff', cableId: 'ab', fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'group:review.in.broadcast', recordOldestAt: null, unreadableLines: 0, nowSec: NOW_SEC,
      read: async (...args) => {
        requested.push(args[6])
        return args[6]
          ? ok({ kind: 'unreadable', detail: 'offline' })
          : ok({ kind: 'lines', newest: [delivery], total: 1, waiting: null, unreadQueues: [] })
      },
    }))
    fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
    fireEvent.click(await view.findByRole('button', { name: 'revision' }))
    await view.findByRole('alert')
    fireEvent.click(view.getByRole('button', { name: '전체 기록 보기' }))
    expect(await view.findByRole('button', { name: 'revision' })).toBeTruthy()
    expect(requested).toEqual([undefined, 'selected', undefined])
  })

  async function openLog(lines: Omit<Extract<CablePassagesOutcome, { readonly kind: 'lines' }>, 'kind' | 'newest'>) {
    const view = render(h(CablePassageLog, {
      patchId: 'handoff',
      cableId: 'ab',
      fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'keeper:k-1.in.inbox',
      recordOldestAt: null,
      unreadableLines: 0,
      read: async () => ok({ kind: 'lines', newest: NEWEST, ...lines }),
      nowSec: NOW_SEC,
    }))
    fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
    await waitFor(() => expect(view.getAllByTestId('pb-cable-passage')).toHaveLength(NEWEST.length))
    const rows = view.getAllByTestId('pb-cable-passage').map((row) => [
      row.getAttribute('data-queued'),
      row.querySelector('.pb-cable-passage-outcome')?.textContent?.trim(),
      row.querySelector('.pb-cable-passage-outcome')?.getAttribute('data-tone'),
    ])
    const notes = view.queryAllByTestId('pb-cable-passages-queued-note').map((note) => note.textContent?.trim())
    return { view, rows, notes }
  }

  it('says a line’s row is still in the queue, and counts the queued rows of lines it does not show', async () => {
    const { rows, notes } = await openLog({
      total: 12,
      waiting: { rowCount: 3, oldestAt: NOW_SEC - 900 * MINUTE },
      unreadQueues: [],
    })
    const delivered = rows[0]
    expect(rows).toEqual([
      delivered,
      // Not the tone of a fault: a running turn may be reading the row.
      ['true', QUEUED_ROWS_TEXT.inQueue, 'info'],
      delivered,
    ])
    expect(delivered?.[0]).toBe('false')
    expect(delivered?.[1]).not.toBe(QUEUED_ROWS_TEXT.inQueue)
    // Two of the cable's three queued rows belong to older lines. What a mark means is said in the log,
    // not only in a tooltip.
    expect(notes).toEqual([queuedBeyondLogText(2), QUEUED_ROWS_TEXT.untilTurnEnds])
  })

  it('names a Keeper whose queue could not be read, so a missing mark is not read as taken', async () => {
    const { notes } = await openLog({ total: 3, waiting: null, unreadQueues: ['k-1'] })
    expect(notes).toEqual([unreadQueuesText(['k-1']), QUEUED_ROWS_TEXT.untilTurnEnds])
  })

  it('never labels another app’s history on a reused Slack cable ID', () => {
    const calls = (name: string) => cableOf('owner', {
      fromJack: `keeper:${name}.out.owner_mention`, toJack: `keeper:${name}.in.inbox`,
      whenFilter: 'channel:C01',
    })
    const desk = calls('desk')
    const wiring = { savedPatchId: 'calls', savedCables: [desk] }
    const first = savedPassageRoute(wiring, desk, 1)!
    expect(savedPassageRoute(wiring, calls('other'), 1)).toBeNull()
    expect(savedPassageRoute(wiring, { ...desk, whenFilter: 'channel:C02' }, 1)?.logKey).toBe(first.logKey)
    expect(savedPassageRoute(wiring, desk, 2)?.logKey).not.toBe(first.logKey)
    expect(savedPassageRoute({ ...wiring, savedPatchId: null }, desk, 1)).toBeNull()
  })

  it('passes both cable endpoints to read and resets when the same cable id is rewired', async () => {
    const asked: Array<readonly [string, string, string, string]> = []
    const read = async (patchId: string, cableId: string, fromJack: string, toJack: string) => {
      asked.push([patchId, cableId, fromJack, toJack])
      return ok({
        kind: 'lines' as const,
        newest: fromJack === 'domain:tasks.out.task_submitted' ? [lineOf('t-old-wiring', 5, true)] : [],
        total: fromJack === 'domain:tasks.out.task_submitted' ? 1 : 0,
        waiting: { rowCount: fromJack === 'domain:tasks.out.task_submitted' ? 1 : 0, oldestAt: null },
        unreadQueues: [],
      })
    }
    const keyOf = (fromJack: string, toJack: string) => {
      const saved = cableOf('cable-1', { fromJack, toJack })
      return savedPassageRoute({ savedPatchId: 'handoff', savedCables: [saved] }, saved, 1)!.logKey
    }
    const view = render(h(CablePassageLog, {
      key: keyOf('domain:tasks.out.task_submitted', 'keeper:k-1.in.inbox'),
      patchId: 'handoff',
      cableId: 'cable-1',
      fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'keeper:k-1.in.inbox',
      recordOldestAt: null,
      unreadableLines: 0,
      read,
      nowSec: NOW_SEC,
    }))
    fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
    await waitFor(() => expect(view.getAllByTestId('pb-cable-passage')).toHaveLength(1))
    expect(asked).toEqual([['handoff', 'cable-1', 'domain:tasks.out.task_submitted', 'keeper:k-1.in.inbox']])

    view.rerender(h(CablePassageLog, {
      key: keyOf('domain:tasks.out.task_created', 'keeper:k-2.in.inbox'),
      patchId: 'handoff',
      cableId: 'cable-1',
      fromJack: 'domain:tasks.out.task_created',
      toJack: 'keeper:k-2.in.inbox',
      recordOldestAt: null,
      unreadableLines: 0,
      read,
      nowSec: NOW_SEC,
    }))
    // Rewiring the same cable id starts closed instead of displaying the old wiring's log.
    expect(view.queryByTestId('pb-cable-passages')).toBeNull()
    fireEvent.click(view.getByTestId('pb-cable-passages-btn'))
    await waitFor(() => expect(asked).toHaveLength(2))
    expect(asked[1]).toEqual(['handoff', 'cable-1', 'domain:tasks.out.task_created', 'keeper:k-2.in.inbox'])
    expect(view.queryAllByTestId('pb-cable-passage')).toHaveLength(0)
  })
})
