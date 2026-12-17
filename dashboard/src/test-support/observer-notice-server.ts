/**
 * A fake server for the observer-notice harness (RFC a-notice-names-the-read-that-changed §5.3).
 *
 * One `fetch` function serves the observer stream and every GraphQL read, so the dashboard's own
 * transport, ETag cache and observer dispatch run unchanged. Each of the five reads answers from a
 * revision: a step that changes the read raises it, the ETag is the revision, and a read that sends
 * the current ETag back gets 304. Requests are counted by the operation name the dashboard sends.
 */
import { act } from '@testing-library/react'
import { vi } from 'vitest'
import { observerHeaders } from '../../fixtures/observer/headers'
import { OBSERVER_LAST_EVENT_ID_HEADER } from '../lib/observer-protocol'
import { gqlDashboardGateQueueData } from './gate-graphql'
import { keeperToolApprovalsData } from './keeper-tool-approvals'
import { makeKeepersRosterGqlEnvelope, makeKeepersTurnsGqlEnvelope } from './keepers-graphql'
import {
  FIVE_READS,
  READ_OPERATION,
  frameData,
  type ReadName,
  type Script,
  type ScriptFrame,
  type ScriptStep,
} from './observer-notice-script'

export interface ReadCount {
  readonly get: number
  readonly notModified: number
}
export type ReadCounts = Readonly<Record<ReadName, ReadCount>>

const GIB = 1024 ** 3
const TS_UNIX_BASE = 1_797_000_000

const READ_BY_OPERATION: ReadonlyMap<string, ReadName> = new Map(
  FIVE_READS.map((read) => [READ_OPERATION[read], read] as const),
)

/** The `/graphql` body each read answers with. The harness counts requests, so one body serves every revision. */
const READ_BODY: Readonly<Record<ReadName, () => unknown>> = {
  patchbay: () => ({
    data: {
      patchbay: {
        groups: [],
        refusedGroups: [],
        unresolvedKeepers: [],
        patches: [],
        refusedPatches: [],
        templates: [],
        refusedTemplates: [],
        availableTools: [],
        availableAddons: [],
        outJacks: [],
        goalThroughput: { linkedGoalIds: [] },
        passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        configuredKeeperNames: [],
        walkToolNames: [],
        walkMemoryNames: [],
        walkHostKeeperNames: [],
        aiCoverAvailable: false,
      },
    },
  }),
  host_disk: () => ({
    data: {
      dashboardShell: {
        diskObservation: {
          mascRoot: '/srv/.masc',
          status: 'OK',
          healthStatus: 'HEALTHY',
          statusReasons: [],
          exhaustionTotal: 0,
          lastExhaustionTs: null,
          filesystem: {
            __typename: 'DashboardShellDiskFilesystemMeasured',
            path: '/srv/.masc',
            filesystem: '/dev/disk1',
            mountedOn: '/',
            totalBytes: String(100 * GIB),
            usedBytes: String(40 * GIB),
            availableBytes: String(60 * GIB),
            capacityPercent: 40,
            availablePercent: 60,
          },
        },
      },
    },
  }),
  tool_approvals: () => ({ data: keeperToolApprovalsData([]) }),
  gate_queue: () => ({ data: gqlDashboardGateQueueData([]) }),
  pulse_keepers: () => makeKeepersRosterGqlEnvelope({ keepers: [] }),
}

/**
 * Reads outside the five that the screens also send. The rosters get a valid empty answer; the rest get a
 * GraphQL error. Each Pulse key and each Shell source reads on its own (`loadPulseBundle`,
 * `refreshPendingHitl`), so an error in one does not change when the five are read.
 */
function otherBody(operation: string): unknown {
  switch (operation) {
    case 'KeepersApiRosterQuery':
    case 'KeeperRosterNamesQuery':
      return makeKeepersRosterGqlEnvelope({ keepers: [] })
    case 'KeepersApiTurnsQuery':
      return makeKeepersTurnsGqlEnvelope({ keepers: [] })
    default:
      return { data: null, errors: [{ message: `${operation} is outside the observer-notice harness` }] }
  }
}

function zeroCounts(): Record<ReadName, ReadCount> {
  return Object.fromEntries(FIVE_READS.map((read) => [read, { get: 0, notModified: 0 }])) as Record<ReadName, ReadCount>
}

function requestUrl(input: RequestInfo | URL): string {
  return typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
}

function operationName(url: string, init: RequestInit | undefined): string {
  const fromUrl = new URL(url, 'http://dashboard.test').searchParams.get('operationName')
  if (fromUrl !== null) return fromUrl
  if (typeof init?.body !== 'string') return '(no operation)'
  const body: unknown = JSON.parse(init.body)
  const named = typeof body === 'object' && body !== null ? (body as { operationName?: unknown }).operationName : undefined
  return typeof named === 'string' ? named : '(no operation)'
}

export interface NoticeServer {
  readonly fetch: typeof fetch
  counts(): ReadCounts
  /** A step changed the read's answer. */
  bump(read: ReadName): void
  send(frames: readonly ScriptFrame[]): void
  /** The stream ends; the observer reconnects and the server resumes it without a gap. */
  dropStream(): void
  /** The stream ends and the next connection waits for `closeGap`, then resumes after a replay gap. */
  openGap(): void
  closeGap(): void
}

export function createNoticeServer(): NoticeServer {
  const encoder = new TextEncoder()
  const revision = Object.fromEntries(FIVE_READS.map((read) => [read, 1])) as Record<ReadName, number>
  let counts = zeroCounts()
  let lastId = 0
  let stream: ReadableStreamDefaultController<Uint8Array> | null = null
  let gap: { readonly held: Promise<void>; readonly release: () => void } | null = null
  let gapPending = false

  const enqueue = (text: string): void => {
    stream?.enqueue(encoder.encode(text))
  }

  const openObserver = async (init: RequestInit | undefined): Promise<Response> => {
    const held = gap?.held
    if (held !== undefined) await held
    const cursor = new Headers(init?.headers).get(OBSERVER_LAST_EVENT_ID_HEADER)
    const replay = cursor === null ? 'fresh' : gapPending ? 'resumed-after-gap' : 'resumed'
    const missedThrough = lastId + 1
    const headers: Record<string, string> = { ...observerHeaders, 'x-masc-sse-replay': replay }
    if (replay === 'resumed-after-gap') headers['x-masc-sse-replay-missed-through'] = String(missedThrough)
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        stream = controller
      },
    })
    if (replay === 'resumed-after-gap') {
      gapPending = false
      enqueue(`event: observer_resync_required\ndata: ${JSON.stringify({
        type: 'observer_resync_required',
        reason: 'replay_gap',
        last_event_id: lastId,
        missed_through: missedThrough,
      })}\n\n`)
      lastId = missedThrough
    }
    return new Response(body, { headers })
  }

  const answerGraphql = (url: string, init: RequestInit | undefined): Response => {
    const operation = operationName(url, init)
    const read = READ_BY_OPERATION.get(operation)
    if (read === undefined) {
      return Response.json(otherBody(operation), { headers: { etag: `"other-${operation}"` } })
    }
    const etag = `"${read}-${revision[read]}"`
    const notModified = new Headers(init?.headers).get('if-none-match') === etag
    const before = counts[read]
    counts = { ...counts, [read]: { get: before.get + 1, notModified: before.notModified + (notModified ? 1 : 0) } }
    if (notModified) return new Response(null, { status: 304, headers: { etag } })
    return Response.json(READ_BODY[read](), { headers: { etag } })
  }

  const serve = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const url = requestUrl(input)
    if (url.includes('/api/v1/auth/events')) return openObserver(init)
    if (url.includes('/graphql')) return answerGraphql(url, init)
    return Response.json({})
  }

  const dropStream = (): void => {
    stream?.close()
    stream = null
  }

  return {
    fetch: serve as typeof fetch,
    counts: () => counts,
    bump: (read) => {
      revision[read] += 1
    },
    send: (frames) => {
      enqueue(frames.map((frame) => {
        lastId += 1
        return `id: ${lastId}\ndata: ${JSON.stringify(frameData(frame, TS_UNIX_BASE + lastId))}\n\n`
      }).join(''))
    },
    dropStream,
    openGap: () => {
      let release: () => void = () => {}
      const held = new Promise<void>((resolve) => {
        release = resolve
      })
      gap = { held, release }
      gapPending = true
      dropStream()
    },
    closeGap: () => {
      gap?.release()
      gap = null
    },
  }
}

/** Moves the fake clock, letting the dashboard's promises settle on the way. */
export async function advance(ms: number): Promise<void> {
  if (ms <= 0) return
  await act(async () => {
    await vi.advanceTimersByTimeAsync(ms)
  })
}

function subtract(after: ReadCounts, before: ReadCounts): ReadCounts {
  return Object.fromEntries(FIVE_READS.map((read) => [read, {
    get: after[read].get - before[read].get,
    notModified: after[read].notModified - before[read].notModified,
  }])) as ReadCounts
}

function play(server: NoticeServer, step: ScriptStep): void {
  switch (step.kind) {
    case 'change':
      for (const read of step.reads.keys()) server.bump(read)
      if (!step.duringGap) server.send(step.frames)
      return
    case 'disruption':
      switch (step.disruption) {
        case 'transport_loss': server.dropStream(); return
        case 'replay_gap_open': server.openGap(); return
        case 'replay_gap_close': server.closeGap(); return
      }
  }
}

export interface StepResult {
  readonly step: ScriptStep
  /** The requests from this step until the next one. */
  readonly counts: ReadCounts
}

/** Plays a script from the current fake time, one step at its time, and counts each step's requests. */
export async function playScript(server: NoticeServer, script: Script): Promise<readonly StepResult[]> {
  const results: StepResult[] = []
  let now = 0
  for (const [i, step] of script.steps.entries()) {
    await advance(step.atMs - now)
    now = step.atMs
    const before = server.counts()
    await act(async () => {
      play(server, step)
    })
    const until = script.steps[i + 1]?.atMs ?? script.durationMs
    await advance(until - now)
    now = until
    results.push({ step, counts: subtract(server.counts(), before) })
  }
  return results
}
