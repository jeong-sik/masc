/**
 * `3 Knowledge > World Memory & Librarian` Tab (`memory-tab.ts` — BRAND NEW!)
 *
 * - Wired to `Query.worldMemory` via Relay GraphQL (reads `world_memory.db` answers per `#36`).
 * - The changes of the period that the shared time window names (`world-memory-diff-reads.ts`): the chronology,
 *   the flow chart and the list of changes each read their own part of that one answer.
 * - World Briefing + Claims `DataTable`.
 * - Memories that contradict each other, side by side.
 * - At `?section=writers` (`MEMORY_JOB_PATH`), the shared Curator and
 *   the writers for individual Keepers have independent status reads.
 */

import { graphql, useFragment } from 'react-relay'
import { recycleNodesInto } from 'relay-runtime'
import { createPreloadableLazy } from '../../lib/lazy-component'
import type { MemoryTabDiff_query$key } from '../../__generated__/MemoryTabDiff_query.graphql'
import type { LiveWorldProps } from './world-live/use-scene'
import { observerLimits, useWorldReader, type CurrentReading } from './world-reader'
import { WorldReviews, useWorldReviews } from './world-live/world-review'
import type {
  MemoryTabWorldMemoryQuery,
  MemoryTabWorldMemoryQuery$data,
} from '../../__generated__/MemoryTabWorldMemoryQuery.graphql'
import { html } from '../../lib/html'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { isDismissEscape } from '../../lib/keyboard'
import { err, ok, type Result } from '../../lib/result'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  authSession,
  canAccessMemberWorkspace,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { markViewSynced } from '../../core/observer'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { useFollowedReads } from '../../core/followed-reads'
import { useLateRead } from '../../core/late-read'
import { observedValue, resourceCache, type FetchReason } from '../../core/resource-cache'
import { TIME_WINDOW_PARAM, TIME_WINDOWS, timeWindow, type TimeWindow } from '../../core/time-window'
import { PERIOD_WORDS, PeriodSwitch } from '../../components/common/period-switch'
import { fetchRelayQuery, fetchRelaySnapshot } from '../../core/relay-environment'
import { answerRoot, type StoreReadReceipt, useStoreRead } from '../../core/relay-store-read'
import { type ApiError, decodeFailed } from '../../core/transport'
import { copyToClipboard } from '../../components/common/copyable-code'
import { ReadState } from '../../components/common/read-state'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import type { UPlotBrushRange } from '../../components/primitives/uplot-chart'
import { pushShellToast } from '../../shell/shell-state'
import {
  MEMORY_ANALYSIS_PATH, MEMORY_HISTORY_PATH, MEMORY_JOB_PATH, MEMORY_RELATIONS_PATH, MEMORY_SECTION_QUERY, ROUTE,
} from '../../routes/paths'
import { navigate } from '../../routes/router'
import { jobWords } from '../models/words'
import { readWorldMemoryEvent, readWorldMemoryReplyLink, type WorldMemoryReplyLink } from '../../routes/world-memory-link'
import { normalizeCategory, prepareWorldRelationGraph, type WorldMemoryEdge } from './memory-graph-model'
import { MemoryGraphView, type MemoryGraphFocusRequest } from './memory-graph-view'
import { BoardPostMemories } from './board-post-memories'
import { CuratorConflicts } from './curator-conflicts'
import { CuratorStatus } from './curator-status'
import { MemoryJobSection, MemoryJobState } from './memory-job-state'
import { indexWorldMemoryBundles } from './world-memory-bundles'
import { WorldMemoryCategoryExplorer, type WorldMemoryCategoryPosition } from './world-memory-category-explorer'
import { askWorldMemoryChange, useWorldMemoryChange, type WorldMemoryChangeRef } from './world-memory-change'
import {
  WorldMemoryClaimDates, WorldMemoryChronology, WorldMemoryHistoryCoverage,
  WorldMemoryReplacementRoute, WorldMemorySelectionCaption,
  type WorldMemoryChronologySelection, type WorldMemoryChronologyView,
} from './world-memory-chronology'
import {
  buildWorldMemoryChronology, indexWorldMemoryNow, readEdgeKind, visibleRelation,
  type WorldMemoryChronicleEvent, type WorldMemoryRelationRevisionRef,
} from './world-memory-chronology-model'
import { WorldMemoryDiffChanges, WorldMemoryDiffFlow, WorldMemoryDiffTotals, type ClaimChangeKind } from './world-memory-diff'
import {
  WORLD_MEMORY_READS, WORLD_MEMORY_TOPICS, WORLD_MEMORY_TTL_MS, forgetWorldAnalysis, worldMemoryDiffReads, worldMemoryHistoryStatus,
  type WorldMemoryChangeRead,
} from './world-memory-diff-reads'
import { WorldMemoryRelationMatrix, type WorldMemoryMatrixPosition } from './world-memory-relation-matrix'
import { WorldMemoryLinkContext } from './world-memory-reply-link'
import { WorldMemoryKeeperComparison, type WorldMemoryKeeperComparisonState } from './world-memory-keeper-comparison'
import { indexWorldMemoryParticipation } from './world-memory-participation'
import { knownWriterAlarms, knownWriterBacklog, knownWriterLevel } from './memory-writer-alerts'
import { WorldMemoryReading } from './world-memory-reading'
import { memorySurface, readWorldMemoryLocation, type ReaderSection, type WorldMemoryLocation, worldMemoryHash } from './world-memory-location'
import {
  emptyWorldMemoryScope,
  hasWorldMemoryFilter,
  projectWorldMemoryScope,
  reconcileWorldMemoryScope,
  WorldMemoryScopePanel,
} from './world-memory-scope'
import {
  type LibrarianWriterRow,
  type LibrarianWriters,
  type MemoryRecoveryAct,
  type MemoryWriterState,
  type WorldClaimRow,
  type WorkspaceViewProps,
} from './types'
import { unixSecondsToDate } from '../../lib/format-time'
import { asNonEmptyString } from '../../lib/json-coerce'
import { toggled } from '../settings/toggled'

type MemorySection = 'claims' | 'posts' | 'conflicts' | 'diff'

/** The change itself stays in the Relay store (`world-memory-change.ts`). */
interface PickedChange extends WorldMemoryChangeRef {
  readonly origin?: WorldMemoryChronologySelection['origin']
}

interface WorldMemorySelection {
  readonly claimId: string | null
  readonly change: PickedChange | null
  readonly replyLink?: WorldMemoryReplyLink
}

const EMPTY_MEMORY_SELECTION: WorldMemorySelection = { claimId: null, change: null }

const EMPTY_WORLD_EDGES: readonly WorldMemoryEdge[] = []

// The analytical view includes the writer status. The separate reader
// subscribes only to changes of the shared store.
const WRITER_READS: readonly ServerRead[] = ['world_writers']
const JOB_READS: readonly ServerRead[] = [...WORLD_MEMORY_READS, ...WRITER_READS]
const WITH_WRITERS = { key: 'kn:memory:world', topics: noticeNamesFor(JOB_READS) }
const sharedMemory = createPreloadableLazy<LiveWorldProps & { section: ReaderSection }>(
  async () => (await import('./world-live/shared-memory')).SharedMemory,
)
const liveWorld = createPreloadableLazy<LiveWorldProps>(async () => (await import('./world-live/live-world')).LiveWorld)

const diffFragment = graphql`
  fragment MemoryTabDiff_query on Query {
    worldMemoryDiff(window: $window) {
      ... on WorldMemoryDiff @alias(as: "diff") {
        ...WorldMemoryChronologyModel_diff
        ...WorldMemoryDiffTotals_diff
        ...WorldMemoryDiffFlow_diff
        ...WorldMemoryDiffChanges_diff
      }
    }
  }
`

interface WorldMemoryViewModel {
  readonly ledgerState: 'available' | 'missing'
  readonly observedRev?: number
  readonly claims: readonly WorldClaimRow[]
  readonly digest: RelayWorldMemory['digest']
  /** `null` when this server runs no Librarian writer. */
  readonly writers: LibrarianWriters | null
}

interface WorldMemoryBundle {
  readonly world: WorldMemoryViewModel
  readonly edges: readonly WorldMemoryEdge[]
  readonly observerLimits: LiveWorldProps['limits']
}

const memoryTabWorldMemoryQuery = graphql`
  query MemoryTabWorldMemoryQuery($includeWriters: Boolean!) {
    worldMemory {
      state
      observerLimits { questionChars excerptChars }
      myReviews @skip(if: $includeWriters) { seq version decision generation changeId }
      digest {
        text
        factCount
        digestRevision
      }
      claims {
        claimId
        claim
        stage
        supportingKeepers
        supportCount
        category
        scope
        facets
        revision
        updatedSeq
      }
      edges {
        fromFactId
        toFactId
        kind
        reason
        createdSeq
      }
      writers @include(if: $includeWriters) {
        errorCount
        warnCount
        keepers {
          keeper
          state
          level
          alarms
          backlog
          hasLane
          stopReason
          availableActs
          snapshotFile {
            kind
            sha
            bytes
          }
        }
      }
      log {
        __typename
        ... on WorldMemoryLogAvailable {
          lastCommittedSeq
        }
        ... on WorldMemoryLogUnavailable {
          error
        }
      }
    }
  }
`

type RelayWorldMemory = MemoryTabWorldMemoryQuery$data['worldMemory']
type RelayWorldClaim = RelayWorldMemory['claims'][number]
type RelayWorldWriter = NonNullable<RelayWorldMemory['writers']>['keepers'][number]

function worldMemoryDecodeError(detail: string): ApiError {
  return decodeFailed(`Query.worldMemory: ${detail}`, 'invalid_world_memory')
}

function mapWorldMemoryState(
  raw: RelayWorldMemory['state'],
): WorldMemoryViewModel['ledgerState'] | null {
  switch (raw) {
    case 'AVAILABLE':
      return 'available'
    case 'MISSING':
      return 'missing'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapWorldMemoryStage(
  raw: RelayWorldClaim['stage'],
): string | null {
  switch (raw) {
    case 'WORKING':
      return 'working'
    case 'CONSOLIDATED':
      return 'consolidated'
    case 'CANONICAL':
      return 'canonical'
    case 'SUPERSEDED':
      return 'superseded'
    case 'MOLTED':
      return 'molted'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapWorldMemoryWriterState(
  raw: RelayWorldWriter['state'],
): MemoryWriterState | null {
  switch (raw) {
    case 'BOOTING':
      return 'booting'
    case 'RETIRED':
      return 'retired'
    case 'IDLE':
      return 'idle'
    case 'ASKING':
      return 'asking'
    case 'RESTING':
      return 'resting'
    case 'REFUSED_AT_BOTTOM':
      return 'refused_at_bottom'
    case 'STOPPED':
      return 'stopped'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapWorldMemoryAct(
  raw: RelayWorldWriter['availableActs'][number],
): MemoryRecoveryAct | null {
  switch (raw) {
    case 'RESUME':
      return 'resume'
    case 'ADOPT':
      return 'adopt'
    case 'RESTART_READING':
      return 'restart_reading'
    case 'SKIP_ITEM':
      return 'skip_item'
    case 'SKIP_LINE':
      return 'skip_line'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapWorldMemoryData(
  data: RelayWorldMemory | null | undefined,
): Result<WorldMemoryBundle, ApiError> {
  if (
    !data
    || !Array.isArray(data.claims as unknown)
    || !Array.isArray(data.edges as unknown)
  ) {
    return err(worldMemoryDecodeError('claims 또는 edges 배열이 누락되었습니다.'))
  }

  const ledgerState = mapWorldMemoryState(data.state)
  if (ledgerState === null) {
    return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryState: ${String(data.state)}`))
  }

  let observedRev: number | null = null
  if (data.log !== null && data.log !== undefined) {
    switch (data.log.__typename) {
      case 'WorldMemoryLogAvailable':
        if (
          ledgerState === 'available'
          && Number.isSafeInteger(data.log.lastCommittedSeq)
          && data.log.lastCommittedSeq >= 0
        ) {
          observedRev = data.log.lastCommittedSeq
        }
        break
      case 'WorldMemoryLogUnavailable':
        break
      default: {
        const _: '%other' = data.log.__typename
        return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryLog 분기: ${String(_)}`))
      }
    }
  }

  const claims: WorldClaimRow[] = []
  for (const c of data.claims) {
    const claimId = asNonEmptyString(c.claimId)
    if (!claimId) continue
    const stage = mapWorldMemoryStage(c.stage)
    if (stage === null) {
      return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryStage: ${String(c.stage)}`))
    }
    claims.push({
      claimId,
      claim: c.claim,
      stage,
      supportingKeepers: c.supportingKeepers.filter((k) => k.trim().length > 0),
      supportCount: c.supportCount,
      category: asNonEmptyString(c.category),
      scope: asNonEmptyString(c.scope),
      facets: c.facets.filter((fc) => fc.trim().length > 0),
      revision: Number.isSafeInteger(c.revision) ? c.revision : null,
      updatedSeq: Number.isSafeInteger(c.updatedSeq) ? c.updatedSeq : null,
    })
  }

  const edges: WorldMemoryEdge[] = []
  for (const e of data.edges) {
    const fromFactId = asNonEmptyString(e.fromFactId)
    const toFactId = asNonEmptyString(e.toFactId)
    const kind = readEdgeKind(e.kind)
    if (kind === null) {
      return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryEdgeKind: ${String(e.kind)}`))
    }
    if (!fromFactId || !toFactId || fromFactId === toFactId) continue
    edges.push({
      fromFactId,
      toFactId,
      kind,
      reason: asNonEmptyString(e.reason) ?? '',
      createdSeq: Number.isFinite(e.createdSeq) ? e.createdSeq : null,
    })
  }

  const writers: LibrarianWriterRow[] = []
  if (data.writers !== null && data.writers !== undefined) {
    for (const w of data.writers.keepers) {
      const keeper = asNonEmptyString(w.keeper)
      if (!keeper) continue
      const state = mapWorldMemoryWriterState(w.state)
      if (state === null) {
        return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryWriterState: ${String(w.state)}`))
      }
      if (!knownWriterLevel(w.level) || !knownWriterAlarms(w.alarms)
        || !knownWriterBacklog(w.backlog) || (w.hasLane != null && typeof w.hasLane !== 'boolean')) {
        return err(worldMemoryDecodeError('기억 정리 상태를 확인할 수 없습니다.'))
      }
      const availableActs: MemoryRecoveryAct[] = []
      for (const act of w.availableActs) {
        const mapped = mapWorldMemoryAct(act)
        if (mapped === null) {
          return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryAct: ${String(act)}`))
        }
        availableActs.push(mapped)
      }
      let snapshotSha: string | null = null
      let snapshotBytes: number | null = null
      let snapshotFault: string | null = null
      if (w.snapshotFile !== null && w.snapshotFile !== undefined) {
        switch (w.snapshotFile.kind) {
          case 'PRESENT':
            snapshotSha = asNonEmptyString(w.snapshotFile.sha)
            snapshotBytes =
              w.snapshotFile.bytes !== null && w.snapshotFile.bytes !== undefined
                && Number.isSafeInteger(w.snapshotFile.bytes)
                ? w.snapshotFile.bytes
                : null
            break
          case 'ABSENT':
            snapshotFault = 'absent'
            break
          case 'NOT_A_SNAPSHOT_FILE':
            snapshotFault = 'not_a_snapshot_file'
            break
          case 'NOT_READ':
            snapshotFault = 'not_read'
            break
          default: {
            const _: '%future added value' = w.snapshotFile.kind
            void _
            return err(worldMemoryDecodeError(`알 수 없는 WorldMemorySnapshotKind: ${String(_)}`))
          }
        }
      }
      writers.push({
        keeper,
        state,
        level: w.level,
        alarms: w.alarms,
        backlog: w.backlog,
        hasLane: w.hasLane ?? null,
        stopReason: asNonEmptyString(w.stopReason),
        availableActs,
        snapshotSha,
        snapshotBytes,
        snapshotFault,
      })
    }
  }

  return ok({
    observerLimits: observerLimits(data.observerLimits),
    world: {
      ledgerState,
      ...(observedRev !== null && { observedRev }),
      claims,
      digest: data.digest,
      writers: data.writers
        ? { errorCount: data.writers.errorCount, warnCount: data.writers.warnCount, keepers: writers }
        : null,
    },
    edges,
  })
}

function loadWorld(reason: FetchReason) {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  return resourceCache.fetch<WorldMemoryBundle>(
    WITH_WRITERS.key,
    async (signal) => {
      const res = await fetchRelayQuery<MemoryTabWorldMemoryQuery>(
        memoryTabWorldMemoryQuery,
        { includeWriters: true },
        { signal },
      )
      if (!res.ok) return res
      const read = mapWorldMemoryData(res.value.worldMemory)
      // Every Keeper that saves a memory names this read, and most leave the shared ones as they were. What did not
      // change stays the same object, so the map of it is not laid out again.
      const last = resourceCache.peek<WorldMemoryBundle>(WITH_WRITERS.key)
      return read.ok && last?.kind === 'value' ? ok(recycleNodesInto(last.data, read.value)) : read
    },
    { ttlMs: WORLD_MEMORY_TTL_MS, topics: WITH_WRITERS.topics, reason },
  )
}

/** What names a memory, and the way to it on the map. */
function ClaimReference({ claim, onOpen }: { readonly claim: WorldClaimRow; readonly onOpen: (claimId: string) => void }) {
  return html`
    <span className="mono kn-sub-id">
      ${claim.claimId}${claim.category ? ` · ${claim.category}` : ''}${claim.scope ? ` · ${claim.scope}` : ''}
    </span>
    <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => onOpen(claim.claimId)}>그래프 보기</button>
  `
}

/** Reads again what is drawn of the log: the period on screen, and a picked change that another answer gives. */
function readHistory(picks: readonly (WorldMemoryChangeRead | null)[], reason: FetchReason) {
  if (!canAccessMemberWorkspace(authSession.peek())) return []
  return [...new Set([worldMemoryDiffReads[timeWindow.peek()], ...picks])].map((read) => read?.refresh(reason))
}

async function readCurrent(signal: AbortSignal): Promise<Result<CurrentReading, ApiError>> {
  const res = await fetchRelaySnapshot<MemoryTabWorldMemoryQuery>(
    memoryTabWorldMemoryQuery, { includeWriters: false }, { signal, noStore: true },
  )
  if (!res.ok) return res
  const read = mapWorldMemoryData(res.value.worldMemory)
  if (!read.ok) return read
  const { world, edges, observerLimits } = read.value
  if (world.ledgerState !== 'available') return err(worldMemoryDecodeError('월드 메모리를 확인할 수 없습니다.'))
  return ok({
    scope: 'current', limits: observerLimits, reviews: res.value.worldMemory.myReviews ?? null,
    current: indexWorldMemoryNow(world.claims, edges, world.observedRev),
  })
}

function ReadingTab({ section, sequence }: { section: ReaderSection | 'live'; sequence?: number }) {
  const root = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(root)
  const reader = useWorldReader(readCurrent, section === 'live' ? undefined : section === 'history' ? 'changes' : 'current', sequence)
  const reviews = useWorldReviews(reader)
  useLayoutEffect(() => {
    // A later refusal or removal in this reader supersedes the closed
    // analysis view, even on a quick return within its TTL.
    resourceCache.clearKey(WITH_WRITERS.key)
    forgetWorldAnalysis()
  }, [])
  return html`<div ref=${root} className="kn-scroll-body">
    <${Suspense} fallback=${html`<p role="status">${section === 'live' ? '세계 지도를 펼치는 중…' : '공유 기억을 여는 중…'}</p>`}>
      <${WorldReviews.Provider} value=${reviews}>
        ${section === 'live' ? html`<${liveWorld.Component} ...${reader} onRefresh=${reviews.refresh} />`
          : html`<${sharedMemory.Component} ...${reader} onRefresh=${reviews.refresh} section=${section} />`}
      <//>
    <//>
  </div>`
}

export function MemoryTab(props: WorkspaceViewProps) {
  const section = memorySurface(props.route)
  if (canAccessMemberWorkspace(authSession.value) && section !== 'analysis') {
    if (section === 'writers') return html`<${MemoryJobs} key=${sessionEpoch.value} />`
    const value = props.route.query.change
    const sequence = value === undefined ? undefined : readWorldMemoryEvent(value)
    if (sequence === null || (sequence !== undefined && section !== 'history')) {
      return html`<div className="kn-scroll-body">
        <p role="alert">변경 기록 주소가 올바르지 않습니다.</p>
        <a href=${'#' + MEMORY_HISTORY_PATH}>변경 이력으로 돌아가기</a>
      </div>`
    }
    return html`<${ReadingTab} key=${sessionEpoch.value} section=${section} sequence=${sequence} />`
  }
  return html`<${MemoryAnalysis} key=${sessionEpoch.value} ...${props} />`
}

/** The Curator can explain a failed inventory even when no writer rows
 * can be loaded. Opening these two jobs needs no map or change history. */
function MemoryJobs() {
  const world = resourceCache.observeKeepingLastValue<WorldMemoryBundle>(WITH_WRITERS.key).value
  const late = useLateRead(world)
  useEffect(() => { void loadWorld('mount') }, [])
  useFollowedReads(JOB_READS, () => { void loadWorld('sse') })
  useEffect(() => {
    if (world.kind === 'value' && !world.stale) markViewSynced()
  }, [world])
  return html`
    <div className="kn-scroll-body">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.memory)}</h1>
      <div className="wm-dive-bar"><a className="btn-ghost" href=${`#${ROUTE.knowledgeMemory}`}>← ${resolveCopy(NAV_SUBTAB_COPY.memory)}</a></div>
      <${MemoryJobSection} job="workspace_memory_curator">
        <${CuratorStatus} />
      <//>
      ${world.kind === 'value' && html`
        <${MemoryJobState} writers=${world.data.world.writers} fresh=${!world.stale && !world.refreshError} onActed=${async () => {
          resourceCache.invalidateTopics(['memory', ...WORLD_MEMORY_TOPICS])
          const read = await loadWorld('manual')
          return read?.kind === 'value' && !read.stale && !read.refreshError
        }} />
      `}
      <${ReadState} reads=${[{ label: 'Keeper별 기억 정리', observation: world, late }]}
        onReread=${() => loadWorld('manual')} />
    </div>
  `
}

function MemoryAnalysis(props: WorkspaceViewProps) {
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const directRequestAccess = isSharedWorkspaceReadOnly(session) ? 'shared' : canReadMember ? 'available' : 'unavailable'
  const activeWin: TimeWindow = timeWindow.value
  const period = PERIOD_WORDS[activeWin]
  const epoch = sessionEpoch.value
  const { route } = props
  const memoryQuery = route.workspace === 'knowledge' && route.subroute === 'memory' ? route.query : undefined
  const worldObs = resourceCache.observeKeepingLastValue<WorldMemoryBundle>(WITH_WRITERS.key).value
  const worldLate = useLateRead(worldObs)
  const world = worldObs.kind === 'value' ? worldObs.data.world : null
  const worldClaims = world?.claims
  const worldEdges = worldObs.kind === 'value' ? worldObs.data.edges : EMPTY_WORLD_EDGES
  const diffRead = worldMemoryDiffReads[activeWin]
  const diffOpening = useStoreRead(diffRead)
  const diffRoot = answerRoot(diffRead, diffOpening)
  const diffKey: MemoryTabDiff_query$key | null = diffRoot
  const diff = useFragment(diffFragment, diffKey)?.worldMemoryDiff.diff ?? null
  const historyStatus = worldMemoryHistoryStatus(diffOpening)
  const diffObs = resourceCache.observeKeepingLastValue<StoreReadReceipt>(diffRead.key).value
  const diffLate = useLateRead(diffObs, activeWin)
  const hasFreshDiff = diffObs.kind === 'value' && !diffObs.stale
  const hasFreshWorld = worldObs.kind === 'value' && !worldObs.stale
  const freshWorldRevision = canReadMember && hasFreshWorld ? world?.observedRev : undefined
  const worldNow = useMemo(() => indexWorldMemoryNow(worldClaims ?? [], worldEdges, freshWorldRevision),
    [worldClaims, worldEdges, freshWorldRevision])
  const worldConflicts = useMemo(() => worldEdges.flatMap(({ kind, fromFactId, toFactId, reason }) => {
    const from = worldNow.claims.get(fromFactId)
    const to = worldNow.claims.get(toFactId)
    return kind === 'contradicts' && from && to ? [{ reason, sides: [from, to] }] : []
  }), [worldEdges, worldNow])
  const chronology = useMemo(() => diff && buildWorldMemoryChronology(diff, worldNow), [diff, worldNow])
  const opener = useRef<HTMLButtonElement | null>(null)
  const returnButton = useRef<HTMLButtonElement>(null)
  const linkClaim = memoryQuery?.keeper ? undefined : memoryQuery?.claim
  const linkRevision = memoryQuery?.claim_revision
  const linkSeq = memoryQuery?.claim_seq
  const routeLink = useMemo(() => readWorldMemoryReplyLink(linkClaim, linkRevision, linkSeq), [linkClaim, linkRevision, linkSeq])
  const consumedLink = useRef<{ readonly link: WorldMemoryReplyLink; readonly epoch: number } | null>(null)
  const [replyContext, setReplyContext] = useState<typeof consumedLink.current>(null)
  /** The change behind the link, from the press that asks for it until the link is left. */
  const [askedChange, setAskedChange] = useState<{
    readonly context: NonNullable<typeof replyContext>
    readonly change: PickedChange
  } | null>(null)
  /** The press on the linked change, until its answer is there, and whether the reader has only waited since. */
  const awaitedLinkChange = useRef<{ readonly waiting: boolean } | null>(null)
  const replyContextRef = useRef<HTMLElement>(null)
  const activeReplyLink = canReadMember && replyContext?.epoch === epoch && replyContext.link === routeLink
    ? replyContext.link : null
  const [section, setSection] = useState<MemorySection>('claims')
  const [claimQuery, setClaimQuery] = useState('')
  const memoryRootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(memoryRootRef)
  // The Curator ledger and the change history each have their own read.
  const visibleSection = world === null && section !== 'conflicts' ? 'diff' : section
  const sectionTabs = useManualTabs(visibleSection)
  const [diffKind, setDiffKind] = useState<ClaimChangeKind>('ADDED')
  const [brushRange, setBrushRange] = useState<UPlotBrushRange | null>(null)
  const [graphScope, setGraphScope] = useState(emptyWorldMemoryScope)
  const [keeperComparison, setKeeperComparison] = useState<WorldMemoryKeeperComparisonState | null>(null)
  const [directRequestRefreshVersion, setDirectRequestRefreshVersion] = useState(0)
  const [focusClaimReq, setFocusClaimReq] = useState<MemoryGraphFocusRequest | null>(null)
  const graphFocusSequence = useRef(0)
  const [chronologyView, setChronologyView] = useState<WorldMemoryChronologyView>('list')
  const [chronologyRequest, setChronologyRequest] = useState<{
    readonly sequence: number
    readonly byView: Partial<Record<WorldMemoryChronologyView, number>>
    readonly focusRecord?: boolean
  }>({ sequence: 0, byView: {} })
  const replacementRouteRef = useRef<HTMLElement>(null)
  const chronologyRecordRef = useRef<HTMLElement>(null)
  const browsePosition = useMemo(() => ({
    categories: { current: null as WorldMemoryCategoryPosition | null },
    matrix: { current: null as WorldMemoryMatrixPosition | null },
  }), [epoch])
  const [storedSelection, setMemorySelection] = useState<WorldMemorySelection>(EMPTY_MEMORY_SELECTION)
  const memorySelection = storedSelection.replyLink && (storedSelection.replyLink !== routeLink || !canReadMember
    || consumedLink.current?.epoch !== epoch) ? EMPTY_MEMORY_SELECTION : storedSelection
  const picked = useWorldMemoryChange(memorySelection.change, chronology, worldNow)
  const linked = useWorldMemoryChange(
    activeReplyLink && askedChange?.context === replyContext ? askedChange.change : null, chronology, worldNow,
  )
  const worldLocation = readWorldMemoryLocation(route)
  const diving = canReadMember && (memoryQuery?.[MEMORY_SECTION_QUERY] === 'relations'
    || !!worldLocation || !!routeLink)
  const linkedKind = worldLocation?.kind
  const linkedId = worldLocation?.id
  const lastLinkedLocation = useRef<(WorldMemoryLocation & { epoch: number }) | null>(null)

  useLayoutEffect(() => {
    lastLinkedLocation.current = null
    setGraphScope(emptyWorldMemoryScope)
    setKeeperComparison(null)
    setFocusClaimReq(null)
    setMemorySelection(EMPTY_MEMORY_SELECTION)
    setReplyContext(null)
    setAskedChange(null)
    setChronologyView('list')
  }, [epoch, canReadMember])
  useEffect(() => {
    if (!canReadMember) return
    void loadWorld('mount')
  }, [epoch, canReadMember])
  useEffect(() => {
    setBrushRange(null)
  }, [activeWin, epoch, canReadMember])
  useEffect(() => {
    if (canReadMember && (routeLink || linkedId)) void loadWorld('mount')
  }, [canReadMember, routeLink, linkedKind, linkedId, epoch])
  useEffect(() => {
    if (hasFreshWorld && hasFreshDiff) markViewSynced()
  }, [hasFreshWorld, hasFreshDiff, worldObs, diffObs])

  const reread = (reason: FetchReason) => Promise.all([loadWorld(reason), ...readHistory([picked.read, linked.read], reason)])
  // The notice of a changed memory says nothing of what two Keepers asked each other.
  const rereadWithRequests = (reason: FetchReason) => {
    setDirectRequestRefreshVersion((version) => version + 1)
    return reread(reason)
  }
  useFollowedReads(WORLD_MEMORY_READS, (cause) => {
    void (cause === 'changed' ? reread('sse') : rereadWithRequests('sse'))
  })
  useFollowedReads(WRITER_READS, (cause) => {
    if (cause === 'changed') void loadWorld('sse')
  })

  const worldCategories = useMemo(() => {
    if (!diving || !worldClaims) return []
    const counts = new Map<string, number>()
    for (const c of worldClaims) {
      const cat = normalizeCategory(c.category ?? 'fact')
      counts.set(cat, (counts.get(cat) ?? 0) + 1)
    }
    return [...counts.entries()]
      .map(([category, count]) => ({ category, count }))
      .sort((a, b) => b.count - a.count || a.category.localeCompare(b.category))
  }, [diving, worldClaims])

  // A shared memory that is missing has no map, which is not a map of nothing.
  const mappedClaims = world?.ledgerState === 'available' ? world.claims : null
  const worldAtlasSnapshot = useMemo(() => mappedClaims && { claims: mappedClaims, edges: worldEdges },
    [mappedClaims, worldEdges])
  // The map is drawn only in the dive view; the atlas snapshot can warm off the main thread before that.
  const worldGraphSnapshot = useMemo(
    () => diving && worldAtlasSnapshot ? prepareWorldRelationGraph(worldAtlasSnapshot) : null,
    [diving, worldAtlasSnapshot],
  )
  const fullWorldGraph = worldGraphSnapshot?.layout ?? null
  const readWorldBundles = useMemo(() => fullWorldGraph ? () => indexWorldMemoryBundles(fullWorldGraph) : null,
    [fullWorldGraph])
  const worldParticipation = useMemo(() => worldClaims ? indexWorldMemoryParticipation(worldClaims) : null, [worldClaims])
  useEffect(() => {
    if (!readWorldBundles || !worldParticipation) return
    setGraphScope((scope) => hasWorldMemoryFilter(scope) || scope.pinned.size > 0
      ? reconcileWorldMemoryScope(scope, worldCategories, readWorldBundles(), worldParticipation)
      : scope)
  }, [worldCategories, readWorldBundles, worldParticipation])
  useEffect(() => {
    if (!world) return
    setMemorySelection((selection) => selection.claimId === null || world.claims.some((claim) => claim.claimId === selection.claimId)
      ? selection
      : { ...selection, claimId: null, change: selection.change?.origin === 'reply-link' ? null : selection.change })
  }, [world])

  const graphProjection = useMemo(
    () => fullWorldGraph && readWorldBundles && worldParticipation && hasWorldMemoryFilter(graphScope)
      ? projectWorldMemoryScope(fullWorldGraph, graphScope, readWorldBundles(), worldParticipation)
      : null,
    [fullWorldGraph, graphScope, readWorldBundles, worldParticipation],
  )
  const worldGraphLayout = useMemo(() => {
    if (!worldGraphSnapshot) return null
    return graphProjection ? worldGraphSnapshot.project(graphProjection.visible) : worldGraphSnapshot.layout
  }, [worldGraphSnapshot, graphProjection])
  const selectWorldClaim = useCallback((claimId: string | null) => {
    setMemorySelection((selection) => selection.claimId === claimId ? selection : { claimId, change: null })
  }, [])
  const selectWorldEvent = (event: WorldMemoryChronicleEvent, origin?: PickedChange['origin']) => {
    setMemorySelection((current) => current.change?.origin && current.change.seq === event.seq
      ? { ...current, claimId: event.currentClaimId }
      : { claimId: event.currentClaimId, change: { seq: event.seq, factId: event.factId, origin, epoch } })
  }
  const focusGraphClaim = useCallback((claimId: string, destination?: MemoryGraphFocusRequest['destination']) => {
    if (graphProjection && !graphProjection.visible.has(claimId)) {
      setGraphScope((current) => ({ ...emptyWorldMemoryScope, pinned: current.pinned }))
    }
    setFocusClaimReq({ rawId: claimId, seq: ++graphFocusSequence.current, destination })
  }, [graphProjection])
  const openGraphClaim = useCallback((claimId: string) => {
    selectWorldClaim(claimId)
    focusGraphClaim(claimId)
  }, [focusGraphClaim, selectWorldClaim])
  const currentWorld = hasFreshWorld && !worldObs.refreshError ? world : null
  const publicConflicts = currentWorld?.ledgerState === 'available' ? worldConflicts : null
  const conflictCount = publicConflicts?.length ?? null
  useEffect(() => {
    const previous = consumedLink.current
    if (previous && (previous.link !== routeLink || previous.epoch !== epoch || !canReadMember)) {
      consumedLink.current = null
      if (!lastLinkedLocation.current) setFocusClaimReq(null)
      setReplyContext(null)
      setAskedChange(null)
      setMemorySelection((selection) => selection.replyLink === previous.link ? EMPTY_MEMORY_SELECTION : selection)
    }
    if (!routeLink || !canReadMember || !hasFreshWorld || !world || consumedLink.current?.link === routeLink) return
    const openedLink = { link: routeLink, epoch }
    consumedLink.current = openedLink
    setReplyContext(openedLink)
    const claimId = world.claims.some((claim) => claim.claimId === routeLink.claimId) ? routeLink.claimId : null
    setMemorySelection({ claimId, change: null, replyLink: routeLink })
    if (claimId) focusGraphClaim(claimId)
    else setFocusClaimReq(null)
  }, [routeLink, canReadMember, hasFreshWorld, world, epoch, focusGraphClaim])
  const linkedTargetAvailable = useMemo(() => {
    if (!canReadMember || !hasFreshWorld || !linkedId || !linkedKind || world?.ledgerState !== 'available') return null
    return linkedKind === 'claim'
      ? world.claims.some(({ claimId }) => claimId === linkedId)
      : worldParticipation?.byKeeper.has(linkedId) ?? false
  }, [canReadMember, hasFreshWorld, linkedKind, linkedId, world, worldParticipation])
  useLayoutEffect(() => {
    const previous = lastLinkedLocation.current
    if (previous && previous.id === linkedId && previous.kind === linkedKind && previous.epoch === epoch
      && linkedTargetAvailable !== false) return
    lastLinkedLocation.current = null
    if (previous?.epoch === epoch) {
      if (previous.kind === 'claim') {
        setMemorySelection((current) => current.claimId === previous.id && !current.replyLink ? EMPTY_MEMORY_SELECTION : current)
        if (!routeLink) setFocusClaimReq(null)
      } else {
        setGraphScope((current) => current.keepers.size === 1 && current.keepers.has(previous.id)
          ? { ...current, keepers: emptyWorldMemoryScope.keepers, commonOnly: false }
          : current)
      }
    }
    if (!linkedId || !linkedKind || linkedTargetAvailable !== true) return
    lastLinkedLocation.current = { id: linkedId, kind: linkedKind, epoch }
    if (linkedKind === 'claim') {
      openGraphClaim(linkedId)
    } else {
      setMemorySelection(EMPTY_MEMORY_SELECTION)
      setGraphScope((current) => ({ ...emptyWorldMemoryScope, pinned: current.pinned, keepers: new Set([linkedId]) }))
      setFocusClaimReq({ rawId: null, seq: ++graphFocusSequence.current })
    }
  }, [epoch, linkedId, linkedKind, linkedTargetAvailable, openGraphClaim, routeLink])
  const linkedKeeperScope = linkedKind === 'keeper' && linkedId !== undefined && graphScope.keepers.size === 1
    && graphScope.keepers.has(linkedId) && graphScope.categories.size === 0 && graphScope.bundles.size === 0
    && !graphScope.pinnedOnly
  const openChronologyClaim = (event: WorldMemoryChronicleEvent) => {
    if (event.currentClaimId === null || !world?.claims.some((claim) => claim.claimId === event.currentClaimId)) return
    selectWorldEvent(event)
    focusGraphClaim(event.currentClaimId, event.relation?.kind === 'supersedes' ? 'replacement' : undefined)
  }
  const openReadingDive = (button: HTMLButtonElement, claim?: WorldClaimRow, event?: WorldMemoryChronicleEvent) => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    opener.current = button
    navigate(MEMORY_RELATIONS_PATH)
    setChronologyRequest({ sequence: 0, byView: {} })
    if (claim) {
      setGraphScope(current => ({ ...emptyWorldMemoryScope, pinned: current.pinned }))
      if (event?.currentClaimId === claim.claimId) openChronologyClaim(event)
      else openGraphClaim(claim.claimId)
    } else if (event) {
      selectWorldEvent(event)
      setFocusClaimReq(null)
      setChronologyView('list')
      setChronologyRequest(({ sequence }) => ({ sequence: sequence + 1, byView: { list: sequence + 1 } }))
    } else {
      setFocusClaimReq(null)
    }
  }
  const readingRegion = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (diving) {
      returnButton.current?.focus()
    } else if (opener.current) {
      const target = opener.current.isConnected ? opener.current : readingRegion.current?.querySelector('button')
      target?.focus()
      opener.current = null
    }
  }, [diving])
  const revealChronology = useCallback((focusRecord = false) => setChronologyRequest(({ sequence, byView }) => ({
    sequence: sequence + 1,
    byView: { ...byView, [chronologyView]: sequence + 1 },
    focusRecord,
  })), [chronologyView])
  const openWorldRelation = (ref: WorldMemoryRelationRevisionRef, mapClaimId?: string) => {
    const edge = worldNow.edges.get(ref.seq)
    if (!edge || edge.fromFactId !== ref.factId || !visibleRelation(edge, worldNow.claims)) return
    const change: PickedChange = { ...ref, origin: 'relation', epoch }
    setMemorySelection({ claimId: mapClaimId === edge.toFactId ? mapClaimId : ref.factId, change })
    askWorldMemoryChange(change, chronology)
    setFocusClaimReq(null)
    revealChronology()
  }
  const changedClaimIds = useMemo(() => {
    if (!chronology) return null
    const ids = new Set<string>()
    for (const event of chronology.events) {
      if (event.currentClaimId !== null) ids.add(event.currentClaimId)
    }
    return ids
  }, [chronology])
  const selectedClaimId = memorySelection.claimId
  const selectedClaim = selectedClaimId === null ? undefined : world?.claims.find((claim) => claim.claimId === selectedClaimId)
  const hasSelection = selectedClaimId !== null
  const replacementDates = useMemo(() => {
    if (!chronology || !hasSelection) return null
    const dates = new Map<number, Date>()
    for (const event of chronology.events) {
      if (event.relation?.kind === 'supersedes') dates.set(event.seq, unixSecondsToDate(event.timestampSec))
    }
    return dates
  }, [chronology, hasSelection])
  const replacementDate = useCallback((ref: WorldMemoryRelationRevisionRef) => replacementDates?.get(ref.seq), [replacementDates])
  const linkedClaim = activeReplyLink ? world?.claims.find((claim) => claim.claimId === activeReplyLink.claimId) : undefined
  const { change } = memorySelection
  const pickedChange: WorldMemoryChronologySelection | null = change === null || picked.state === null
    || (change.origin === 'claim-date' && !selectedClaim)
    // The link says itself when its change is not in an answer any more.
    || (change.origin === 'reply-link' && picked.state.kind !== 'held')
    ? null : { seq: change.seq, state: picked.state, origin: change.origin }
  const pickedEvent = pickedChange?.state.kind === 'held' ? pickedChange.state.event : undefined
  const focusReplacementRoute = useCallback(() => {
    replacementRouteRef.current?.focus({ preventScroll: true })
    replacementRouteRef.current?.scrollIntoView?.({ block: 'center', behavior: 'instant' })
  }, [])
  const focusChronologyRecord = useCallback(() => {
    chronologyRecordRef.current?.focus({ preventScroll: true })
    chronologyRecordRef.current?.scrollIntoView?.({ block: 'center', behavior: 'instant' })
  }, [])
  const replacementRoute = pickedEvent?.relation?.kind === 'supersedes' && pickedEvent.currentClaimId !== null ? {
    content: html`<${WorldMemoryReplacementRoute}
      anchor=${replacementRouteRef} event=${pickedEvent}
      priorId=${pickedEvent.relation.retiredPredecessorId ? null : worldNow.edges.get(pickedEvent.seq)?.toFactId ?? null}
      successorId=${pickedEvent.currentClaimId}
      selectedClaimId=${selectedClaimId}
      onFocusClaim=${(claimId: string) => {
        setMemorySelection((current) => current === memorySelection ? { ...current, claimId } : current)
        focusGraphClaim(claimId, 'preserve')
      }}
      onShowRecord=${() => {
        setMemorySelection((current) => current !== memorySelection || !current.change || current.change.origin === 'reply-link'
          ? current : { ...current, change: { ...current.change, origin: 'relation' } })
        setFocusClaimReq(null)
        revealChronology(true)
      }} />`,
    focus: focusReplacementRoute,
  } : undefined
  const copyClaimLink = async (claimId: string) => {
    const link = new URL(window.location.href)
    link.search = new URLSearchParams({ [TIME_WINDOW_PARAM]: activeWin }).toString()
    link.hash = worldMemoryHash({ kind: 'claim', id: claimId })
    if (await copyToClipboard(link.href)) {
      pushShellToast('기억 링크를 복사했습니다.', 'success')
    } else {
      pushShellToast('기억 링크를 복사하지 못했습니다.', 'error')
    }
  }
  const linkedEvent = pickedChange?.origin === 'reply-link' ? pickedEvent : undefined
  const linkedReplacement = activeReplyLink && !linkedClaim && chronology?.events.find(
    (event) => event.relation?.retiredPredecessorId === activeReplyLink.claimId,
  )
  const linkedState = linked.state
  useEffect(() => {
    const awaited = awaitedLinkChange.current
    if (!awaited || !askedChange || !linkedState || linkedState.kind === 'loading') return
    awaitedLinkChange.current = null
    // What the reader has open stays when the change cannot be read.
    if (linkedState.kind !== 'held') return
    const { link } = askedChange.context
    // Who went on stays there. The change then takes the place of the link's own memory, and of nothing else.
    if (!awaited.waiting && (memorySelection.replyLink !== link || memorySelection.change !== null)) return
    setMemorySelection({ claimId: linkedState.event.currentClaimId, change: askedChange.change, replyLink: link })
    if (!awaited.waiting) return
    setFocusClaimReq(null)
    revealChronology()
  }, [askedChange, linkedState, memorySelection, revealChronology])
  const openLinkedChange = () => {
    if (!replyContext || !activeReplyLink?.version) return
    const { claimId, version } = activeReplyLink
    const linkChange: PickedChange = {
      seq: version.seq, factId: claimId, revision: version.revision, origin: 'reply-link', epoch,
    }
    awaitedLinkChange.current = { waiting: true }
    // The record stays in the chronology for as long as the link is open, also when the reader picks something else.
    setAskedChange({ context: replyContext, change: linkChange })
    askWorldMemoryChange(linkChange, chronology)
  }
  /** Something else is opened from the link: a change that has not come is not waited for. */
  const leaveLinkedChange = () => {
    if (linked.state?.kind !== 'held') setAskedChange(null)
  }
  const clearMemorySelection = () => {
    setFocusClaimReq(null)
    setMemorySelection(EMPTY_MEMORY_SELECTION)
  }
  const selectionContext = selectedClaim || pickedEvent ? {
    content: html`<${WorldMemorySelectionCaption} claim=${selectedClaim} event=${pickedEvent} linked=${linkedEvent !== undefined} />`,
    onClear: clearMemorySelection,
  } : undefined
  const renderReplyRail = (onDismiss?: () => void) => activeReplyLink ? html`
    <${WorldMemoryLinkContext} key=${JSON.stringify([epoch, activeReplyLink])} link=${activeReplyLink} claim=${linkedClaim}
      onOpenReplacement=${linkedReplacement ? () => {
        leaveLinkedChange()
        setMemorySelection({ claimId: linkedReplacement.currentClaimId, replyLink: activeReplyLink,
          change: { seq: linkedReplacement.seq, factId: linkedReplacement.factId, origin: 'relation', epoch } })
        setFocusClaimReq(null)
        revealChronology(true)
      } : undefined}
      railRef=${replyContextRef} showCurrentText=${selectedClaimId !== activeReplyLink.claimId || linkedEvent !== undefined}
      change=${linked.state} onOpenChange=${openLinkedChange}
      onOpenClaim=${() => {
        if (!linkedClaim) return
        leaveLinkedChange()
        setMemorySelection({ claimId: linkedClaim.claimId, replyLink: activeReplyLink,
          change: memorySelection.replyLink === activeReplyLink && pickedEvent ? change : null })
        focusGraphClaim(linkedClaim.claimId)
      }}
      onClose=${() => {
        setReplyContext(null)
        setAskedChange(null)
        if (memorySelection.replyLink === activeReplyLink) clearMemorySelection()
        onDismiss?.()
      }} />
  ` : null
  const claimDates = selectedClaim && html`<${WorldMemoryClaimDates} claimId=${selectedClaim.claimId}
    chronology=${chronology} status=${historyStatus} window=${activeWin} selectedChange=${pickedChange}
    onOpen=${(event: WorldMemoryChronicleEvent) => {
      if (event.currentClaimId !== selectedClaim.claimId) return
      selectWorldEvent(event, 'claim-date')
      revealChronology()
    }} />`
  const chronologyPane = html`
    <${WorldMemoryChronology}
      chronology=${chronology}
      window=${activeWin}
      status=${historyStatus}
      onOpenEventClaim=${openChronologyClaim}
      view=${chronologyView}
      onViewChange=${setChronologyView}
      revealRequest=${chronologyRequest.byView[chronologyView]}
      selectedRecordAnchor=${chronologyRecordRef}
      selectedChange=${pickedChange}
      replyChange=${linked.state}
      selectedClaimId=${selectedClaimId}
      onSelectEvent=${selectWorldEvent}
    />
  `
  const claimColumns = useMemo<readonly DataTableColumn<WorldClaimRow>[]>(() => [
    {
      id: 'claim',
      header: 'Claim',
      sortable: true,
      sortValue: (r) => r.claim,
      cell: (r) => html`
        <div className="kn-stack-1">
          <span>${r.claim}</span>
          <div className="kn-chips">
            <${ClaimReference} claim=${r} onOpen=${openGraphClaim} />
          </div>
        </div>
      `,
    },
    {
      id: 'stage',
      header: '단계',
      sortable: true,
      accessor: (r) => r.stage,
      cell: (r) => html`<span className="kn-badge">${r.stage}</span>`,
    },
    {
      id: 'supportCount',
      header: '지지',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.supportCount,
      observed: (r) => observedValue(r.supportCount),
    },
    {
      id: 'keepers',
      header: '지지 Keeper',
      cell: (r) => r.supportingKeepers.length === 0
        ? html`<span className="dtable-absent">없음</span>`
        : html`
            <div className="kn-chips">
              ${r.supportingKeepers.slice(0, 4).map((k) => html`<${KeeperBadge} key=${k} id=${k} />`)}
              ${r.supportingKeepers.length > 4 && html`<span className="kn-count">+${r.supportingKeepers.length - 4}</span>`}
            </div>
          `,
    },
  ], [openGraphClaim])

  const filteredClaims = useMemo(() => {
    const all = worldClaims ?? []
    const needle = claimQuery.trim().toLowerCase()
    if (needle === '') return all
    return all.filter((row) =>
      row.claim.toLowerCase().includes(needle)
      || row.claimId.toLowerCase().includes(needle)
      || (row.category?.toLowerCase().includes(needle) ?? false))
  }, [worldClaims, claimQuery])

  useLayoutEffect(() => {
    const root = memoryRootRef.current
    if (!root || !diving) return
    if (root.querySelector('[data-shortcut-search="true"]')) return
    const firstSearch = root.querySelector<HTMLInputElement>('input[type="search"]')
    firstSearch?.setAttribute('data-shortcut-search', 'true')
  }, [diving, visibleSection])

  const failingJobs = world?.writers?.errorCount ?? 0
  // On the way down: a press on the linked change itself comes after this, and is waited for. The map tells of
  // its moves itself: a drag is a press only when it ends, and a wheel never is.
  const goOn = () => { if (awaitedLinkChange.current) awaitedLinkChange.current = { waiting: false } }
  return html`
    <div ref=${memoryRootRef} className="kn-scroll-body" onClickCapture=${goOn} onKeyDownCapture=${goOn}>
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.memory)}</h1>
      ${linkedTargetAvailable === false && html`
        <p className="kn-notice" role="status" data-testid="world-memory-link-unavailable">
          ${linkedKind === 'keeper'
            ? '이 Keeper의 공유 기억 기여가 없습니다.'
            : '현재 공유 기억에서 링크의 기억을 찾을 수 없습니다.'}
        </p>
      `}

      ${failingJobs > 0 && html`
        <p className="kn-notice kn-notice--warn">
          <a href=${`#${MEMORY_JOB_PATH}`}>기억 정리에 오류가 난 Keeper ${failingJobs}명 보기 →</a>
        </p>
      `}

      ${canReadMember && html`<div className="wm-dive-bar">
        <a className="btn-ghost" href=${`#${ROUTE.knowledgeMemory}`}>← 공유 기억으로</a>
      </div>`}
      <div ref=${readingRegion} hidden=${diving}>
        <${WorldMemoryReading} key=${epoch} claims=${world?.claims} participation=${worldParticipation?.byClaim}
          chronology=${chronology} window=${activeWin} historyStatus=${historyStatus}
          currentStatus=${worldObs.kind === 'value' ? 'ready' : worldObs.kind === 'loading' ? 'loading'
            : worldObs.kind === 'failed' ? 'failed' : 'unavailable'}
          onDive=${openReadingDive} />
      </div>
      ${diving && html`
      <div className="wm-dive-bar">
        <button type="button" className="btn-ghost" ref=${returnButton} onClick=${() => navigate(MEMORY_ANALYSIS_PATH)}>← 기억 목록으로</button>
        <a className="btn-ghost" href=${`#${MEMORY_JOB_PATH}`}>${resolveCopy(jobWords('librarian_memory').name)} →</a>
        <${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />
      </div>
      ${world && worldGraphLayout && fullWorldGraph && readWorldBundles && worldParticipation && html`
        <${MemoryGraphView}
          primaryLayout=${worldGraphLayout}
          chronologyPane=${chronologyPane}
          onMapMoved=${goOn}
          prewarmWorldBundles=${hasFreshWorld && hasFreshDiff ? readWorldBundles : undefined}
          worldAtlasSnapshot=${graphProjection === null ? worldAtlasSnapshot : null}
          overviewSubtitle=${`기억 ${world.claims.length.toLocaleString('ko-KR')}건`}
          chronologyRequest=${chronologyRequest.sequence}
          focusChronologyRecord=${chronologyRequest.focusRecord ? focusChronologyRecord : undefined}
          worldSelection=${{ claimId: selectedClaimId, onChange: selectWorldClaim, onReveal: openGraphClaim,
            onCopyClaim: world?.ledgerState === 'available' ? copyClaimLink : undefined,
            context: selectionContext, inspectorDates: claimDates, replacementRoute,
            replacement: { dateFor: replacementDate, onOpen: (ref: WorldMemoryRelationRevisionRef) =>
              openWorldRelation(ref, selectedClaimId ?? undefined) },
            replyContext: activeReplyLink ? {
              claimId: activeReplyLink.claimId, renderRail: renderReplyRail, version: activeReplyLink.version?.revision,
              reveal: () => replyContextRef.current?.focus(),
            } : undefined }}
          matrixPane=${() => html`
            <${WorldMemoryHistoryCoverage} chronology=${chronology} />
            ${changedClaimIds !== null ? html`
              <${WorldMemoryRelationMatrix} key=${epoch} layout=${fullWorldGraph} changedClaimIds=${changedClaimIds}
                window=${activeWin} position=${browsePosition.matrix}
                selectedClaimId=${selectedClaimId} onSelectClaim=${selectWorldClaim} />
            ` : html`<p className="wc-empty" role="status">${historyStatus === 'loading'
              ? '이 기간의 변경 기록을 불러오는 중입니다.' : '이 기간의 변경 기록을 확인할 수 없습니다.'}</p>`}
          `}
          categoryPane=${world && html`
            <${WorldMemoryCategoryExplorer} key=${epoch} claims=${world.claims} categories=${worldCategories}
              position=${browsePosition.categories} selectedClaimId=${selectedClaimId} onOpenClaim=${openGraphClaim} />
          `}
          scopeControls=${() => html`
            <${WorldMemoryScopePanel}
              scope=${graphScope}
              onChange=${setGraphScope}
              categories=${worldCategories}
              bundles=${readWorldBundles().bundles}
              keepers=${worldParticipation.keepers}
              projection=${graphProjection}
              clearKeeperLink=${linkedKeeperScope ? '#/knowledge/memory' : undefined}
              keeperComparison=${world && (worldParticipation.keepers.length > 1 || directRequestAccess === 'available') ? {
                onToggle: () => setKeeperComparison((current) => {
                  if (current) return null
                  const [first = '', second = ''] = graphScope.keepers
                  return { pair: [first, second], evidenceView: null, page: 0 }
                }),
                content: keeperComparison && html`
                  <${WorldMemoryKeeperComparison}
                    key=${epoch}
                    claims=${world.claims}
                    edges=${worldEdges}
                    participation=${worldParticipation}
                    visibleClaimIds=${graphProjection?.visible}
                    directRequestAccess=${directRequestAccess}
                    directRequestRefreshVersion=${directRequestRefreshVersion}
                    selectedClaimId=${selectedClaimId}
                    state=${keeperComparison}
                    onChange=${(update: (state: WorldMemoryKeeperComparisonState) => WorldMemoryKeeperComparisonState) => {
                      setKeeperComparison((current) => current && update(current))
                    }}
                    onOpenClaim=${openGraphClaim}
                    onOpenRelation=${openWorldRelation}
                  />
                `,
              } : undefined}
            />
          `}
          highlightedClaimIds=${graphProjection?.matched}
          worldParticipants=${worldParticipation.byClaim}
          worldScope=${graphScope}
          pinnedClaimIds=${graphScope.pinned}
          onTogglePinnedClaim=${(id: string) => setGraphScope((current) => {
            const pinned = toggled(current.pinned, id)
            return { ...current, pinned, pinnedOnly: current.pinnedOnly && pinned.size > 0 }
          })}
          focusRequest=${memorySelection === storedSelection ? focusClaimReq : null}
          testIdPrefix="world-mg"
        />
      `}
      ${!worldGraphLayout && renderReplyRail()}
      ${!worldGraphLayout && chronologyPane}

      ${(world || diff) && html`
        <div className="ov-kpis wm-totals">
          ${world && html`
            <div className="ov-kpi">
              <div className="ov-kpi-k">Claims</div>
              <div className="ov-kpi-v">${world.ledgerState === 'missing' ? '없음' : world.claims.length}</div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">공개 기억 간 충돌</div>
              <div className=${conflictCount === null ? 'ov-kpi-v' : conflictCount > 0 ? 'ov-kpi-v warn' : 'ov-kpi-v ok'}>${conflictCount ?? '—'}</div>
            </div>
          `}
          <${WorldMemoryDiffTotals} diff=${diff} period=${period} status=${historyStatus} />
          ${world?.ledgerState === 'available' && html`
            <div className="ov-kpi">
              <div className="ov-kpi-k">판 번호 · 관계 수</div>
              <div className="ov-kpi-v kn-kpi-compact">
                ${world.digest ? `r${world.digest.digestRevision}` : '없음'} · ${worldEdges.length}
              </div>
            </div>
          `}
        </div>
      `}

      ${diff && html`<${WorldMemoryDiffFlow} diff=${diff} period=${period} brushRange=${brushRange} onBrushRange=${setBrushRange} />`}

      ${world && html`
        <section className="kn-section" aria-label="브리핑">
          <div className="kn-section-head">
            <h3 className="kn-section-title">브리핑</h3>
            ${world.digest && html`<span className="kn-badge">출처 ${world.digest.factCount}</span>`}
          </div>
          ${world.digest && world.digest.text.trim() !== ''
            ? html`<${MarkdownContent} class="kn-body-md" text=${world.digest.text} />`
            : html`<span className="dtable-absent">브리핑이 아직 생성되지 않았습니다.</span>`}
        </section>
      `}

      ${canReadMember && html`<section className="kn-section">
        <h3 className="kn-section-title">${resolveCopy(jobWords('workspace_memory_curator').name)}</h3>
        <${CuratorStatus} />
      </section>`}

        <div className="kn-chips" ...${sectionTabs.list} aria-label="공유 기억 상세 섹션">
          ${world && html`
            <button type="button" ...${sectionTabs.tab('claims')} className="btn-ghost btn-sm" onClick=${() => setSection('claims')}>
              Claims ${world.ledgerState === 'available' && html`<span className="kn-count">${world.claims.length}</span>`}
            </button>
            <button type="button" ...${sectionTabs.tab('posts')} className="btn-ghost btn-sm" onClick=${() => setSection('posts')}>
              같은 Board 글
            </button>
          `}
          <button type="button" ...${sectionTabs.tab('conflicts')} className="btn-ghost btn-sm" onClick=${() => setSection('conflicts')}>
            충돌
          </button>
          <button type="button" ...${sectionTabs.tab('diff')} className="btn-ghost btn-sm" onClick=${() => setSection('diff')}>
            바뀐 기억 · ${period}
          </button>
        </div>

        <div className="ap-tab-body" ...${sectionTabs.panel}>
        ${world && visibleSection === 'claims' && html`
          <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', marginBottom: 'var(--sp-2)' }}>
            <input
              type="search"
              className="ap-input"
              data-shortcut-search="true"
              aria-label="Claim 검색"
              placeholder="Claim / 카테고리 / ID 검색…"
              value=${claimQuery}
              onInput=${(e: SyntheticEvent) => setClaimQuery((e.currentTarget as HTMLInputElement).value)}
              onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                if (!isDismissEscape(e)) return
                if (claimQuery !== '') {
                  e.preventDefault()
                  e.stopPropagation()
                  setClaimQuery('')
                } else {
                  e.currentTarget.blur()
                }
              }}
              style=${{ flex: '0 1 20rem', minWidth: 0 }}
            />
            ${claimQuery.trim() !== '' && html`
              <span className="kn-count">${filteredClaims.length} / ${world.claims.length}</span>
            `}
          </div>
          <${DataTable}
            data=${filteredClaims}
            columns=${claimColumns}
            getRowId=${(r: WorldClaimRow) => r.claimId}
            maxHeight="min(60svh, 34rem)"
            caption="공유 기억 Claims 목록"
            emptyLabel=${claimQuery.trim() !== '' ? '조건에 맞는 기억이 없습니다.' : '기록된 기억이 없습니다.'}
          />
        `}

        ${world && visibleSection === 'posts' && html`<${BoardPostMemories} />`}

        ${visibleSection === 'conflicts' && html`
          <div className="kn-stack-2" role="region" aria-label="활성 충돌 비교">
            <${CuratorConflicts} key=${epoch} />
            <h3>공개 기억 간 충돌${conflictCount === null ? '' : ` · ${conflictCount}건`}</h3>
            <div className="kn-notice kn-notice--info" role="note">
              읽기 전용 충돌 비교: 현재 공개된 두 기억과 각각을 뒷받침하는 Keeper를 비교합니다.
            </div>
            ${publicConflicts === null
              ? html`<p role="status">${worldObs.kind === 'loading' ? '공유 기억을 읽고 있습니다.'
                : currentWorld?.ledgerState === 'missing' ? '공유 기억 저장소가 없습니다.'
                : '현재 충돌 목록을 확인할 수 없습니다.'}</p>`
              : publicConflicts.length === 0
              ? html`<div className="kn-section"><span className="dtable-absent">현재 충돌로 연결된 공개 기억이 없습니다.</span></div>`
              : publicConflicts.map(({ reason, sides }) => html`
                  <section key=${sides.map(({ claimId }) => claimId).join(':')} className="kn-section">
                    ${reason && html`<div className="kn-section-head"><strong>${reason}</strong></div>`}
                    <div className="kn-conflict-grid">
                      ${sides.map((claim) => html`
                        <article key=${claim.claimId} className="kn-conflict-card">
                          <div className="kn-row-top">
                            <div className="kn-chips">
                              ${claim.supportingKeepers.map((keeper) => html`<${KeeperBadge} key=${keeper} id=${keeper} />`)}
                            </div>
                            <span className="kn-badge">${claim.stage}</span>
                          </div>
                          <${MarkdownContent} class="kn-body-md" text=${claim.claim} />
                          <div className="kn-chips"><${ClaimReference} claim=${claim} onOpen=${openGraphClaim} /></div>
                        </article>
                      `)}
                    </div>
                  </section>
                `)}
          </div>
        `}

        ${visibleSection === 'diff' && html`
          <${WorldMemoryDiffChanges} diff=${diff} period=${period} kind=${diffKind} onKind=${setDiffKind}
            brushRange=${brushRange} onClearBrush=${() => setBrushRange(null)} />
        `}
        </div>
      `}
      <${ReadState}
        reads=${[
          { label: '공유 기억', observation: worldObs, late: worldLate },
          {
            label: `${period} 변경 기록`, observation: diffObs, late: diffLate,
            retained: diffObs.kind !== 'value' && diffOpening.kind === 'readable',
          },
        ]}
        onReread=${() => rereadWithRequests('manual')}
      />
    </div>
  `
}
