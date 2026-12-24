/**
 * `3 Knowledge > World Memory & Librarian` Tab (`memory-tab.ts` — BRAND NEW!)
 *
 * - Wired to `Query.worldMemory` via Relay GraphQL (reads `world_memory.db` answers per `#36`).
 * - Wired to `GET /api/v1/memory/diff?scope=world&window=24h|7d|30d` (ALWAYS passes `scope=world`,
 *   automatically synced to the global `timeWindow` signal!).
 * - `UPlotChart` Memory Flow (`Added ▲ / Retracted ▼` vs `Net Total`, shared `masc-telemetry` crosshair).
 * - World Briefing + Claims `DataTable` (support count + Source-Bound badge).
 * - Side-by-Side Active Conflicts Inspector with honest read-only notice (`#24` A+5).
 * - Temporal Diff (`added | updated | retracted`).
 * - Librarian Writers Status Table with direct 1-click Recovery Acts
 *   (`POST /api/v1/keepers/:k/memory/act`: `resume | adopt | restart_reading | skip_item | skip_line`).
 */

import { graphql } from 'relay-runtime'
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
import type uPlot from 'uplot'
import {
  authSession,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { markViewSynced, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { useLateRead } from '../../core/late-read'
import { formatObserved, observedValue, resourceCache } from '../../core/resource-cache'
import { setTimeWindow, TIME_WINDOW_PARAM, timeWindow, type TimeWindow } from '../../core/time-window'
import { fetchRelayQuery } from '../../core/relay-environment'
import { apiGetV2, apiMutate, type ApiError } from '../../core/transport'
import { copyToClipboard } from '../../components/common/copyable-code'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { UPlotChart, formatBrushRangeLabel, type UPlotBrushRange, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { pushShellToast } from '../../shell/shell-state'
import { readWorldMemoryReplyLink, type WorldMemoryReplyLink } from '../../routes/world-memory-link'
import {
  computeWorldFlowBucketSizeSec,
  matchesWorldFlowBrushRange,
  normalizeCategory,
  parseStructuredDiffEntry,
  prepareWorldRelationGraph,
  type WorldMemoryEdge,
} from './memory-graph-model'
import { MemoryGraphView, type MemoryGraphFocusRequest } from './memory-graph-view'
import { indexWorldMemoryBundles } from './world-memory-bundles'
import { WorldMemoryCategoryExplorer, type WorldMemoryCategoryPosition } from './world-memory-category-explorer'
import {
  WorldMemoryClaimDates, WorldMemoryChronology, WorldMemoryHistoryCoverage, WorldMemoryPeriodPicker,
  WorldMemoryReplacementRoute, WorldMemorySelectionCaption,
  type WorldMemoryChronologySelection, type WorldMemoryChronologyView, type WorldMemoryRelationLookupStatus,
} from './world-memory-chronology'
import {
  buildWorldMemoryChronology, describeWorldMemoryRelation, findDatedWorldMemoryRelation, sameChronicleRecord,
  type WorldMemoryChronicleEvent, type WorldMemoryRelationRevisionRef,
} from './world-memory-chronology-model'
import { WorldMemoryRelationMatrix, type WorldMemoryMatrixPosition } from './world-memory-relation-matrix'
import { WorldMemoryLinkContext } from './world-memory-reply-link'
import { WorldMemoryKeeperComparison, type WorldMemoryKeeperComparisonState } from './world-memory-keeper-comparison'
import { indexWorldMemoryParticipation } from './world-memory-participation'
import { WorldMemoryReading } from './world-memory-reading'
import { readWorldMemoryLocation, type WorldMemoryLocation, worldMemoryHash } from './world-memory-location'
import {
  emptyWorldMemoryScope,
  hasWorldMemoryFilter,
  projectWorldMemoryScope,
  reconcileWorldMemoryScope,
  toggleWorldMemorySelection,
  WorldMemoryScopePanel,
} from './world-memory-scope'
import {
  asNonEmptyString,
  buildMemoryFlowSeries,
  buildMemoryRecoveryPayload,
  buildWorldMemoryDiffUrl,
  decodeWorldDiff,
  formatBytes,
  hasPartialWorldHistory,
  type CompetingClaimItem,
  type LibrarianWriterRow,
  type MemoryConflictRow,
  type WorldClaimProposal,
  type WorldClaimProvenance,
  type WorldClaimRow,
  type WorldDiffViewModel,
  type WorldMemoryViewModel,
  type WorkspaceViewProps,
} from './types'

type MemorySection = 'claims' | 'conflicts' | 'diff' | 'writers'
type RecoveryActKind = 'resume' | 'adopt' | 'restart_reading' | 'skip_item' | 'skip_line'

interface WorldMemoryRelationLookup {
  readonly status: WorldMemoryRelationLookupStatus
  readonly ref: WorldMemoryRelationRevisionRef
  readonly epoch: number
}

interface WorldMemorySelection {
  readonly claimId: string | null
  readonly dated: WorldMemoryChronologySelection | null
  readonly lookup?: WorldMemoryRelationLookup
  readonly replyLink?: WorldMemoryReplyLink
}

const EMPTY_MEMORY_SELECTION: WorldMemorySelection = { claimId: null, dated: null }

function rememberRelationRevision(event: WorldMemoryChronicleEvent): WorldMemoryChronologySelection {
  return {
    event: event.relation?.retiredPredecessor ? event : { ...event, relation: undefined },
    snapshot: null,
    origin: 'relation',
  }
}

const EMPTY_WORLD_EDGES: readonly WorldMemoryEdge[] = []

const MEMORY_FLOW_SERIES: readonly UPlotSeriesSpec[] = [
  { label: 'Added ▲', colorToken: '--ok-fg', width: 1.75, fillAlpha: 0.14 },
  { label: 'Retracted ▼', colorToken: '--err-fg', width: 1.75, fillAlpha: 0.12 },
  { label: 'Net Total', colorToken: '--info-fg', width: 2.0 },
]

const WORLD_KEY = 'kn:memory:world'
const MEMORY_TOPICS = ['memory', 'world_memory', 'librarian']

function memoryDiffKey(win: TimeWindow) {
  return `kn:memory:diff:${win}`
}

interface WorldMemoryBundle {
  readonly world: WorldMemoryViewModel
  readonly edges: readonly WorldMemoryEdge[]
}

const memoryTabWorldMemoryQuery = graphql`
  query MemoryTabWorldMemoryQuery {
    worldMemory {
      state
      indexCount
      digest {
        sha256
        text
        factCount
        digestRevision
        canonicalCount
        wikiCount
        artifactCount
        resourceCount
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
        proposals {
          keeperId
          sourceFactIds
        }
      }
      edges {
        fromFactId
        toFactId
        kind
        reason
        createdSeq
      }
      conflicts {
        fromFactId
        toFactId
        reason
        members {
          claimId
          claim
          stage
          supportingKeepers
          category
        }
      }
      writers {
        errorCount
        warnCount
        keepers {
          keeper
          state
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
type RelayWorldEdge = RelayWorldMemory['edges'][number]
type RelayWorldWriter = NonNullable<RelayWorldMemory['writers']>['keepers'][number]

function worldMemoryDecodeError(detail: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_world_memory',
    message: `Query.worldMemory: ${detail}`,
    retryable: false,
  }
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

function mapWorldMemoryEdgeKind(
  raw: RelayWorldEdge['kind'],
): WorldMemoryEdge['kind'] | null {
  switch (raw) {
    case 'SUPERSEDES':
      return 'supersedes'
    case 'REFINES':
      return 'refines'
    case 'CONTRADICTS':
      return 'contradicts'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapWorldMemoryWriterState(
  raw: RelayWorldWriter['state'],
): string | null {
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
): string | null {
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

function mapWorldClaimProvenance(
  rawProposals: RelayWorldClaim['proposals'],
): WorldClaimProvenance | null {
  const proposals: WorldClaimProposal[] = []
  for (const p of rawProposals) {
    const keeperId = asNonEmptyString(p.keeperId)
    if (!keeperId) continue
    proposals.push({
      keeperId,
      sourceFactIds: p.sourceFactIds.filter((id) => id.trim().length > 0),
    })
  }
  if (proposals.length === 0) return null
  if (proposals.length === 1) {
    return { kind: 'proposed_by', ...proposals[0]! }
  }
  return { kind: 'proposed_by_keepers', proposals }
}

function mapWorldMemoryData(
  data: RelayWorldMemory | null | undefined,
): Result<WorldMemoryBundle, ApiError> {
  if (
    !data
    || !Array.isArray(data.claims as unknown)
    || !Array.isArray(data.edges as unknown)
    || !Array.isArray(data.conflicts as unknown)
  ) {
    return err(worldMemoryDecodeError('claims, edges 또는 conflicts 배열이 누락되었습니다.'))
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
      hasSourceBound: false,
      category: asNonEmptyString(c.category),
      scope: asNonEmptyString(c.scope),
      facets: c.facets.filter((fc) => fc.trim().length > 0),
      revision: Number.isSafeInteger(c.revision) ? c.revision : null,
      provenance: mapWorldClaimProvenance(c.proposals),
    })
  }

  const edges: WorldMemoryEdge[] = []
  for (const e of data.edges) {
    const fromFactId = asNonEmptyString(e.fromFactId)
    const toFactId = asNonEmptyString(e.toFactId)
    const kind = mapWorldMemoryEdgeKind(e.kind)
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
      createdAt: null,
      actor: null,
    })
  }

  const activeConflicts: MemoryConflictRow[] = []
  for (const cf of data.conflicts) {
    const fromFactId = asNonEmptyString(cf.fromFactId)
    const toFactId = asNonEmptyString(cf.toFactId)
    if (!fromFactId || !toFactId) continue
    const competingClaims: CompetingClaimItem[] = []
    for (const member of cf.members) {
      const origin = mapWorldMemoryStage(member.stage)
      if (origin === null) {
        return err(worldMemoryDecodeError(`알 수 없는 conflict member stage: ${String(member.stage)}`))
      }
      const firstKeeper = member.supportingKeepers.find((k) => k.trim().length > 0)
      competingClaims.push({
        storeKind: 'world_memory_db',
        keeperId: firstKeeper ?? 'world',
        path: null,
        claimSha256: member.claimId,
        resolved: true,
        claim: asNonEmptyString(member.claim),
        category: asNonEmptyString(member.category),
        origin,
      })
    }
    activeConflicts.push({
      conflictId: `${fromFactId}:${toFactId}`,
      description: cf.reason,
      memberCount: competingClaims.length,
      competingClaims,
    })
  }

  const writersMode: WorldMemoryViewModel['writersMode'] =
    data.writers !== null && data.writers !== undefined ? 'running' : 'none_in_process'
  const writers: LibrarianWriterRow[] = []
  if (data.writers !== null && data.writers !== undefined) {
    for (const w of data.writers.keepers) {
      const keeper = asNonEmptyString(w.keeper)
      if (!keeper) continue
      const state = mapWorldMemoryWriterState(w.state)
      if (state === null) {
        return err(worldMemoryDecodeError(`알 수 없는 WorldMemoryWriterState: ${String(w.state)}`))
      }
      const availableActs: string[] = []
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
        stopReason: asNonEmptyString(w.stopReason),
        availableActs,
        snapshotSha,
        snapshotBytes,
        snapshotFault,
      })
    }
  }

  const digest = ledgerState === 'available' ? data.digest ?? null : null
  const worldMvcc: WorldMemoryViewModel['worldMvcc'] =
    ledgerState === 'available'
      ? {
          digestRevision: digest ? digest.digestRevision : null,
          digestSha256: digest ? asNonEmptyString(digest.sha256) : null,
          edgesCount: data.edges.length,
          indexCount: data.indexCount,
          canonicalCount: digest ? digest.canonicalCount : 0,
          wikiCount: digest ? digest.wikiCount : 0,
          artifactCount: digest ? digest.artifactCount : 0,
          resourceCount: digest ? digest.resourceCount : 0,
        }
      : null

  return ok({
    world: {
      ledgerState,
      ledgerSha256: digest ? asNonEmptyString(digest.sha256) : null,
      claimsCount: claims.length,
      factsCount: claims.length,
      classifiedCount: ledgerState === 'available' ? claims.length : null,
      conflictsCount: activeConflicts.length,
      excludedCount: 0,
      worldMvcc,
      ...(observedRev !== null && { observedRev }),
      claims,
      activeConflicts,
      briefing: digest
        ? {
            status: 'current',
            text: asNonEmptyString(digest.text),
            sourceIdsCount: digest.factCount,
            error: null,
            buildingTarget: null,
            buildingRemaining: null,
          }
        : {
            status: 'missing',
            text: null,
            sourceIdsCount: 0,
            error: null,
            buildingTarget: null,
            buildingRemaining: null,
          },
      writersMode,
      writersErrorCount: data.writers?.errorCount ?? 0,
      writersWarnCount: data.writers?.warnCount ?? 0,
      writers,
    },
    edges,
  })
}

function loadWorld(reason: 'mount' | 'manual' | 'sse') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  return resourceCache.fetch<WorldMemoryBundle>(
    WORLD_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<MemoryTabWorldMemoryQuery>(
        memoryTabWorldMemoryQuery,
        {},
        { signal },
      )
      if (!res.ok) return res
      return mapWorldMemoryData(res.value.worldMemory)
    },
    { ttlMs: 12_000, topics: MEMORY_TOPICS, reason },
  )
}

function loadMemoryDiff(win: TimeWindow, reason: 'mount' | 'manual' | 'sse') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  return resourceCache.fetch<WorldDiffViewModel>(
    memoryDiffKey(win),
    (signal) => apiGetV2(buildWorldMemoryDiffUrl(win), {
      signal,
      decode: (raw) => {
        const decoded = decodeWorldDiff(raw)
        if (!decoded.ok) throw new Error(decoded.error)
        if (decoded.value.window !== win) throw new Error(`서버가 ${win} 기간에 해당하는 Diff를 반환하지 않았습니다.`)
        return decoded.value
      },
    }),
    { ttlMs: 12_000, topics: MEMORY_TOPICS, reason },
  )
}

export function MemoryTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdminRecovery = canManageWorkspaceContent(session)
  const recoveryUnavailable = isSharedWorkspaceReadOnly(session)
  const directRequestAccess = recoveryUnavailable ? 'shared' : canReadMember ? 'available' : 'unavailable'
  const activeWin: TimeWindow = timeWindow.value
  const epoch = sessionEpoch.value
  const worldRead = resourceCache.observe<WorldMemoryBundle>(WORLD_KEY)
  const worldObs = worldRead.value
  const diffObs = resourceCache.observe<WorldDiffViewModel>(memoryDiffKey(activeWin)).value
  const worldLate = useLateRead(worldObs)
  const diffLate = useLateRead(diffObs)
  const world = worldObs.kind === 'value' ? worldObs.data.world : null
  const worldEdges = worldObs.kind === 'value' ? worldObs.data.edges : EMPTY_WORLD_EDGES
  const diffData = diffObs.kind === 'value' ? diffObs.data : null
  const [diveEpoch, setDiveEpoch] = useState<number | null>(null)
  const diving = canReadMember && diveEpoch === epoch
  const opener = useRef<HTMLButtonElement | null>(null)
  const returnButton = useRef<HTMLButtonElement>(null)
  const { route } = props
  const memoryQuery = route.workspace === 'knowledge' && route.subroute === 'memory' ? route.query : undefined
  const linkClaim = memoryQuery?.keeper ? undefined : memoryQuery?.claim
  const linkRevision = memoryQuery?.claim_revision
  const linkSeq = memoryQuery?.claim_seq
  const routeLink = useMemo(() => readWorldMemoryReplyLink(linkClaim, linkRevision, linkSeq), [linkClaim, linkRevision, linkSeq])
  const consumedLink = useRef<{ readonly link: WorldMemoryReplyLink; readonly epoch: number } | null>(null)
  const [replyContext, setReplyContext] = useState<typeof consumedLink.current>(null)
  const [verifiedReply, setVerifiedReply] = useState<{
    readonly context: NonNullable<typeof replyContext>
    readonly world: WorldMemoryViewModel | null
    readonly event: WorldMemoryChronicleEvent
  } | null>(null)
  const revealLinkedChange = useRef(false)
  const replyContextRef = useRef<HTMLElement>(null)
  const activeReplyLink = canReadMember && replyContext?.epoch === epoch && replyContext.link === routeLink
    ? replyContext.link : null
  const [section, setSection] = useState<MemorySection>('claims')
  const [claimQuery, setClaimQuery] = useState('')
  const memoryRootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(memoryRootRef)
  const visibleSection = world === null ? 'diff' : section
  const sectionTabs = useManualTabs(visibleSection)
  const [diffSubTab, setDiffSubTab] = useState<'added' | 'updated' | 'retracted'>('added')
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
  const worldLocation = readWorldMemoryLocation(route)
  const linkedKind = worldLocation?.kind
  const linkedId = worldLocation?.id
  const lastLinkedLocation = useRef<(WorldMemoryLocation & { epoch: number }) | null>(null)

  // Librarian Recovery Act panel state
  const [actKeeper, setActKeeper] = useState<string | null>(null)
  const [actKind, setActKind] = useState<RecoveryActKind>('adopt')
  const [actObserved, setActObserved] = useState('')
  const [actTurnLog, setActTurnLog] = useState('')
  const [actLine, setActLine] = useState('0')
  const [actStore, setActStore] = useState('')
  const [actAt, setActAt] = useState('')
  const [actOffset, setActOffset] = useState('0')
  const [actBusy, setActBusy] = useState<string | null>(null)
  const [actFeedback, setActFeedback] = useState<{ kind: 'err' | 'warn'; message: string } | null>(null)

  useLayoutEffect(() => {
    lastLinkedLocation.current = null
    setActBusy(null)
    setActFeedback(null)
    setActKeeper(null)
    setGraphScope(emptyWorldMemoryScope)
    setKeeperComparison(null)
    setFocusClaimReq(null)
    setMemorySelection(EMPTY_MEMORY_SELECTION)
    setReplyContext(null)
    setVerifiedReply(null)
    setChronologyView('list')
  }, [epoch, canReadMember])
  useEffect(() => {
    if (canReadMember) void loadWorld('mount')
  }, [epoch, canReadMember])
  useEffect(() => {
    setBrushRange(null)
    if (canReadMember) void loadMemoryDiff(activeWin, 'mount')
  }, [activeWin, epoch, canReadMember])
  useEffect(() => {
    if (canReadMember && (routeLink || linkedId)) void loadWorld('mount')
  }, [canReadMember, routeLink, linkedKind, linkedId, epoch])
  // The observer says when reads may be behind: on a stream that may have
  // missed frames (the first, one after a session change, one after a gap),
  // and when the server asks for a resync inside a live stream. A dropped
  // stream only marks the reads stale; its reconnect reads them again.
  useEffect(() => {
    if (!canReadMember) return undefined
    const readAgain = () => {
      void loadWorld('sse')
      void loadMemoryDiff(activeWin, 'sse')
    }
    const unsubReconnect = subscribeObserverReconnect(readAgain)
    const unsubResync = subscribeObserverResync((reason) => {
      resourceCache.invalidateKey(WORLD_KEY)
      resourceCache.invalidateKey(memoryDiffKey(activeWin))
      if (reason === 'observer_resync_required') readAgain()
    })
    return () => {
      unsubReconnect()
      unsubResync()
    }
  }, [activeWin, epoch, canReadMember])
  useEffect(() => {
    if (worldObs.kind === 'value' && !worldObs.stale
        && diffObs.kind === 'value' && !diffObs.stale) markViewSynced()
  }, [worldObs, diffObs])

  useEffect(() => {
    if (!canAdminRecovery) setActKeeper(null)
  }, [canAdminRecovery])

  const refresh = () => {
    setDirectRequestRefreshVersion((version) => version + 1)
    return Promise.all([loadWorld('manual'), loadMemoryDiff(timeWindow.peek(), 'manual')])
  }

  const executeRecoveryAct = async (
    keeper: string,
    kind: RecoveryActKind,
    override?: { observed?: string; turnLog?: string; line?: number; store?: string; at?: number; offset?: number },
  ) => {
    if (!canManageWorkspaceContent(authSession.peek())) return
    if (!isEpochCurrent(epoch)) return
    const payloadRes = buildMemoryRecoveryPayload({
      action: kind,
      observed: override?.observed ?? actObserved,
      turnLog: override?.turnLog ?? actTurnLog,
      line: override?.line ?? actLine,
      store: override?.store ?? actStore,
      at: override?.at ?? actAt,
      offset: override?.offset ?? actOffset,
    })
    if (!payloadRes.ok) {
      setActFeedback({ kind: 'err', message: payloadRes.error })
      return
    }
    setActBusy(`${keeper}:${kind}`)
    setActFeedback(null)
    const res = await apiMutate<unknown>(
      'POST',
      `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/act`,
      payloadRes.value,
    )
    if (!isEpochCurrent(epoch)) return
    setActBusy(null)
    if (!res.ok) {
      const isRefused = res.error.status === 409
      setActFeedback({
        kind: isRefused ? 'warn' : 'err',
        message: `${keeper} (${kind}) ${isRefused ? '거부됨' : '실패'}: ${res.error.message}`,
      })
      return
    }
    const summary = typeof res.value === 'string' ? res.value : JSON.stringify(res.value)
    setActFeedback(null)
    pushShellToast(`${keeper} → ${kind}: ${summary}`, 'success')
    resourceCache.invalidateTopic('memory')
    await refresh()
  }

  const flowChartData = useMemo<uPlot.AlignedData>(() => {
    if (!diving || !diffData) return [[], [], []]
    const s = buildMemoryFlowSeries(diffData)
    return s.netTotal === null
      ? [s.timestamps, s.added, s.retracted]
      : [s.timestamps, s.added, s.retracted, s.netTotal]
  }, [diving, diffData])
  const hasFlowTotal = flowChartData.length === 4

  const worldCategories = useMemo(() => {
    if (!diving || !world) return []
    const counts = new Map<string, number>()
    for (const c of world.claims) {
      const cat = normalizeCategory(c.category ?? 'fact')
      counts.set(cat, (counts.get(cat) ?? 0) + 1)
    }
    return [...counts.entries()]
      .map(([category, count]) => ({ category, count }))
      .sort((a, b) => b.count - a.count || a.category.localeCompare(b.category))
  }, [diving, world])

  const worldAtlasSnapshot = useMemo(() => world && ({
    claims: world.claims,
    edges: worldEdges,
    activeConflicts: world.activeConflicts,
  }), [world, worldEdges])
  // The map is drawn only in the dive view; the atlas snapshot can warm off the main thread before that.
  const worldGraphSnapshot = useMemo(
    () => diving && worldAtlasSnapshot ? prepareWorldRelationGraph(worldAtlasSnapshot) : null,
    [diving, worldAtlasSnapshot],
  )
  const fullWorldGraph = worldGraphSnapshot?.layout ?? null
  const readWorldBundles = useMemo(() => fullWorldGraph ? () => indexWorldMemoryBundles(fullWorldGraph) : null,
    [fullWorldGraph])
  const worldParticipation = useMemo(() => world ? indexWorldMemoryParticipation(world.claims) : null, [world])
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
      : { ...selection, claimId: null, dated: selection.dated?.origin === 'reply-link' ? null : selection.dated })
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
    revealLinkedChange.current = false
    setMemorySelection((selection) => selection.claimId === claimId ? selection : { claimId, dated: null })
  }, [])
  const selectWorldEvent = (event: WorldMemoryChronicleEvent, origin?: WorldMemoryChronologySelection['origin']) => {
    revealLinkedChange.current = false
    setMemorySelection((current) => {
      if (current.dated?.origin && (event.seq !== null || current.dated.snapshot === diffData)
        && sameChronicleRecord(event, current.dated.event)) {
        return current.claimId === event.currentClaimId ? current : { ...current, claimId: event.currentClaimId }
      }
      const recorded = event.relation && !event.relation.retiredPredecessor ? { ...event, relation: undefined } : event
      return { claimId: event.currentClaimId, dated: { event: recorded, snapshot: event.seq === null ? diffData : null, origin } }
    })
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
  const hasFreshWorld = worldObs.kind === 'value' && !worldObs.stale
  const freshWorldRevision = canReadMember && hasFreshWorld ? world?.observedRev : undefined
  const currentHistoryRevision = diffObs.kind === 'value' && !diffObs.stale && diffData?.observedRev === freshWorldRevision
    ? freshWorldRevision : undefined
  useEffect(() => {
    const previous = consumedLink.current
    if (previous && (previous.link !== routeLink || previous.epoch !== epoch || !canReadMember)) {
      consumedLink.current = null
      if (!lastLinkedLocation.current) setFocusClaimReq(null)
      setReplyContext(null)
      setVerifiedReply(null)
      setMemorySelection((selection) => selection.replyLink === previous.link ? EMPTY_MEMORY_SELECTION : selection)
    }
    if (!routeLink || !canReadMember || !hasFreshWorld || !world || consumedLink.current?.link === routeLink) return
    const openedLink = { link: routeLink, epoch }
    consumedLink.current = openedLink
    setReplyContext(openedLink)
    // The link's claim and recorded change live on the map, which the dive view shows.
    setDiveEpoch(epoch)
    const claimId = world.claims.some((claim) => claim.claimId === routeLink.claimId) ? routeLink.claimId : null
    setMemorySelection({ claimId, dated: null, replyLink: routeLink })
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
    // A link names a claim or a Keeper scope on the map, which lives in the dive view.
    setDiveEpoch(epoch)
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
    const openReplacement = event.relation?.kind === 'supersedes' && event.seq !== null && event.timestampSec !== null
    focusGraphClaim(event.currentClaimId, openReplacement ? 'replacement' : undefined)
  }
  const openReadingDive = (button: HTMLButtonElement, claim?: WorldClaimRow, event?: WorldMemoryChronicleEvent) => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    opener.current = button
    setDiveEpoch(epoch)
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
  const chronology = useMemo(
    () => diffData ? buildWorldMemoryChronology(diffData, world?.claims ?? [], worldEdges, currentHistoryRevision) : null,
    [diffData, world?.claims, worldEdges, currentHistoryRevision],
  )
  const revealChronology = useCallback((focusRecord = false) => setChronologyRequest(({ sequence, byView }) => ({
    sequence: sequence + 1,
    byView: { ...byView, [chronologyView]: sequence + 1 },
    focusRecord,
  })), [chronologyView])
  const openWorldRelation = (ref: WorldMemoryRelationRevisionRef, mapClaimId?: string) => {
    const edge = worldEdges.find(({ createdSeq, fromFactId }) => createdSeq === ref.seq && fromFactId === ref.factId)
    if (!edge || !world || !describeWorldMemoryRelation(edge, (id) => world.claims.find((claim) => claim.claimId === id))) return
    const claimId = mapClaimId === edge.toFactId ? mapClaimId : ref.factId
    revealLinkedChange.current = false
    const event = chronology && findDatedWorldMemoryRelation(chronology.events, ref)
    setMemorySelection(event
      ? { claimId, dated: rememberRelationRevision(event) }
      : { claimId, dated: null, lookup: { status: 'loading', ref, epoch } })
    setFocusClaimReq(null)
    revealChronology()
  }
  const relationLookup = memorySelection.lookup?.epoch === epoch ? memorySelection.lookup : undefined
  const relationRef = relationLookup?.ref
  const periodRelation = useMemo(() => chronology && relationRef
    ? findDatedWorldMemoryRelation(chronology.events, relationRef)
    : undefined, [chronology, relationRef])
  useEffect(() => {
    if (!relationLookup) return
    if (periodRelation) {
      setMemorySelection((current) => current.lookup === relationLookup
        ? { claimId: current.claimId, dated: rememberRelationRevision(periodRelation) }
        : current)
      return
    }
    if (relationLookup.status !== 'loading') return
    const { ref } = relationLookup
    const abort = new AbortController()
    const revision = String(ref.seq)
    const params = new URLSearchParams({ scope: 'world', from_rev: revision, to_rev: revision })
    void apiGetV2(`/api/v1/memory/diff?${params}`, {
      signal: abort.signal,
      decode: (raw) => {
        const decoded = decodeWorldDiff(raw)
        if (!decoded.ok) throw new Error(decoded.error)
        return findDatedWorldMemoryRelation(buildWorldMemoryChronology(decoded.value, [], [], freshWorldRevision).events, ref)
      },
    }).then((response) => {
      if (abort.signal.aborted || !isEpochCurrent(epoch)) return
      setMemorySelection((current) => {
        if (current.lookup !== relationLookup) return current
        if (!response.ok || !response.value) {
          return { ...current, lookup: { ...relationLookup, status: response.ok ? 'unavailable' : 'failed' } }
        }
        return { claimId: current.claimId, dated: rememberRelationRevision(response.value) }
      })
    })
    return () => abort.abort()
  }, [relationLookup, periodRelation, epoch, freshWorldRevision])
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
    const dates = new Map<number, { readonly factId: string; readonly date: Date }>()
    for (const event of chronology.events) {
      if (event.relation?.kind === 'supersedes' && event.seq !== null && event.factId !== null && event.timestampSec !== null) {
        dates.set(event.seq, { factId: event.factId, date: new Date(event.timestampSec * 1000) })
      }
    }
    return dates
  }, [chronology, hasSelection])
  const replacementDate = useCallback((ref: WorldMemoryRelationRevisionRef) => {
    const record = replacementDates?.get(ref.seq)
    return record?.factId === ref.factId ? record.date : undefined
  }, [replacementDates])
  const linkedClaim = activeReplyLink ? world?.claims.find((claim) => claim.claimId === activeReplyLink.claimId) : undefined
  const verifiedReplyChange = activeReplyLink && verifiedReply?.context === replyContext && verifiedReply.world === world
    ? verifiedReply.event : null
  const datedSelection = useMemo(() => {
    const selection = memorySelection.dated ?? (periodRelation ? rememberRelationRevision(periodRelation) : null)
    if (!selection) return null
    if (selection.origin === 'claim-date' && !selectedClaim) return null
    if (selection.origin === 'reply-link') return selection.event === verifiedReplyChange ? selection : null
    const { event, snapshot } = selection
    const inWindow = event.seq !== null || snapshot === diffData
      ? chronology?.events.find((current) => sameChronicleRecord(event, current))
      : undefined
    if (event.kind !== 'edge_added') return inWindow ? { ...selection, event: inWindow } : selection
    const findClaim = (id: string | null) => world?.claims.find((claim) => claim.claimId === id)
    const current = findClaim(event.factId)
    const edge = inWindow || event.seq === null ? undefined
      : worldEdges.find(({ createdSeq, fromFactId }) => createdSeq === event.seq && fromFactId === event.factId)
    const retained = !inWindow && currentHistoryRevision !== undefined
      && event.relation?.retiredPredecessor?.observedRev === currentHistoryRevision ? event.relation : undefined
    const relation = inWindow?.relation ?? retained ?? (edge && describeWorldMemoryRelation(edge, findClaim))
    return {
      ...selection,
      event: {
        ...(inWindow ?? event),
        relation,
        currentClaimId: current?.claimId ?? null,
        category: current?.category ?? null,
      },
    }
  }, [memorySelection.dated, periodRelation, chronology, diffData, selectedClaim, verifiedReplyChange, world, worldEdges, currentHistoryRevision])
  const selectedDatedEvent = datedSelection?.event
  const replacementSeq = selectedDatedEvent?.relation?.kind === 'supersedes' && selectedDatedEvent.timestampSec !== null
    ? selectedDatedEvent.seq : null
  const replacementFactId = selectedDatedEvent?.factId
  const replacementEdge = useMemo(() => replacementSeq === null ? undefined
    : worldEdges.find((edge) => edge.kind === 'supersedes'
      && edge.createdSeq === replacementSeq && edge.fromFactId === replacementFactId),
  [worldEdges, replacementSeq, replacementFactId])
  const focusReplacementRoute = useCallback(() => {
    replacementRouteRef.current?.focus({ preventScroll: true })
    replacementRouteRef.current?.scrollIntoView?.({ block: 'center', behavior: 'instant' })
  }, [])
  const focusChronologyRecord = useCallback(() => {
    chronologyRecordRef.current?.focus({ preventScroll: true })
    chronologyRecordRef.current?.scrollIntoView?.({ block: 'center', behavior: 'instant' })
  }, [])
  const retiredPredecessor = selectedDatedEvent?.relation?.retiredPredecessor
  const successorId = retiredPredecessor ? selectedDatedEvent?.currentClaimId : replacementEdge?.fromFactId
  const replacementRoute = selectedDatedEvent && successorId ? {
    content: html`<${WorldMemoryReplacementRoute}
      anchor=${replacementRouteRef} event=${selectedDatedEvent}
      priorId=${retiredPredecessor ? null : replacementEdge?.toFactId ?? null} successorId=${successorId}
      selectedClaimId=${selectedClaimId}
      onFocusClaim=${(claimId: string) => {
        setMemorySelection((current) => current === memorySelection ? { ...current, claimId } : current)
        focusGraphClaim(claimId, 'preserve')
      }}
      onShowRecord=${() => {
        setMemorySelection((current) => current !== memorySelection || current.dated?.origin === 'reply-link'
          ? current : { ...current, dated: rememberRelationRevision(selectedDatedEvent) })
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
  const linkedEvent = datedSelection?.origin === 'reply-link' ? datedSelection.event : null
  const linkedReplacement = activeReplyLink && !linkedClaim && chronology?.events.find(
    (event) => event.relation?.retiredPredecessor?.factId === activeReplyLink.claimId,
  )
  const revealedLinkedEvent = useRef<WorldMemoryChronicleEvent | null>(null)
  useEffect(() => {
    if (!linkedEvent || revealedLinkedEvent.current === linkedEvent) return
    revealedLinkedEvent.current = linkedEvent
    if (!revealLinkedChange.current) return
    revealLinkedChange.current = false
    setFocusClaimReq(null)
    revealChronology()
  }, [linkedEvent, revealChronology])
  const openLinkedChange = (event: WorldMemoryChronicleEvent) => {
    if (!activeReplyLink || !replyContext || consumedLink.current !== replyContext || !isEpochCurrent(epoch)) return
    // The verified public record remains available in the chronology even when browsing takes focus first.
    setVerifiedReply({ context: replyContext, world, event })
    const shouldOpen = revealLinkedChange.current || memorySelection.replyLink === activeReplyLink
    setMemorySelection((current) => current === memorySelection && shouldOpen ? {
      claimId: event.currentClaimId, replyLink: activeReplyLink, dated: { event, snapshot: null, origin: 'reply-link' },
    } : current)
  }
  const clearMemorySelection = () => {
    revealLinkedChange.current = false
    setFocusClaimReq(null)
    setMemorySelection(EMPTY_MEMORY_SELECTION)
  }
  const selectionContext = selectedClaim || selectedDatedEvent ? {
    content: html`<${WorldMemorySelectionCaption} claim=${selectedClaim} event=${selectedDatedEvent}
      linked=${datedSelection?.origin === 'reply-link'} />`,
    onClear: clearMemorySelection,
  } : undefined
  const renderReplyRail = (onDismiss?: () => void) => activeReplyLink ? html`
    <${WorldMemoryLinkContext} key=${JSON.stringify([epoch, activeReplyLink])} link=${activeReplyLink} claim=${linkedClaim}
      onOpenReplacement=${linkedReplacement ? () => {
        revealLinkedChange.current = false
        setMemorySelection({ claimId: linkedReplacement.currentClaimId, replyLink: activeReplyLink,
          dated: rememberRelationRevision(linkedReplacement) })
        setFocusClaimReq(null)
        revealChronology(true)
      } : undefined}
      railRef=${replyContextRef} showCurrentText=${selectedClaimId !== activeReplyLink.claimId || linkedEvent !== null}
      diff=${linkedClaim && hasFreshWorld && diffObs.kind === 'value' && !diffObs.stale ? diffData : null}
      isWorldCurrent=${() => {
        const latest = worldRead.peek()
        return world === (latest.kind === 'value' ? latest.data.world : null)
      }}
      claims=${world?.claims ?? []} onStartChange=${() => { revealLinkedChange.current = true }} onOpenChange=${openLinkedChange}
      onOpenClaim=${() => {
        if (!linkedClaim) return
        revealLinkedChange.current = false
        setMemorySelection((selection) => ({ claimId: linkedClaim.claimId, replyLink: activeReplyLink,
          dated: selection.replyLink === activeReplyLink ? selection.dated : null }))
        focusGraphClaim(linkedClaim.claimId)
      }}
      onClose=${() => {
        revealLinkedChange.current = false
        setReplyContext(null)
        setVerifiedReply(null)
        if (memorySelection.replyLink === activeReplyLink) clearMemorySelection()
        onDismiss?.()
      }} />
  ` : null
  const chronologyStatus = diffObs.kind === 'value' ? 'ready'
    : diffObs.kind === 'failed' ? 'failed'
      : diffObs.kind === 'absent' || diffObs.kind === 'unreported' ? 'unavailable' : 'loading'
  const claimDates = selectedClaim && html`<${WorldMemoryClaimDates} claimId=${selectedClaim.claimId}
    chronology=${chronology} status=${chronologyStatus} window=${activeWin} selectedChange=${datedSelection}
    snapshot=${diffData} partialCoverage=${hasPartialWorldHistory(diffData?.historyCoverage)}
    onOpen=${(event: WorldMemoryChronicleEvent) => {
      if (event.currentClaimId !== selectedClaim.claimId) return
      selectWorldEvent(event, 'claim-date')
      revealChronology()
    }} />`
  const chronologyPane = html`
    <${WorldMemoryChronology}
      key=${epoch}
      chronology=${chronology}
      diff=${diffData}
      window=${activeWin}
      onWindowChange=${setTimeWindow}
      status=${chronologyStatus}
      onOpenEventClaim=${openChronologyClaim}
      view=${chronologyView}
      onViewChange=${setChronologyView}
      revealRequest=${chronologyRequest.byView[chronologyView]}
      selectedRecordAnchor=${chronologyRecordRef}
      selectedChange=${datedSelection}
    replyChange=${verifiedReplyChange}
      selectedClaimId=${selectedClaimId}
      relationLookup=${relationLookup && !periodRelation ? { status: relationLookup.status, seq: relationLookup.ref.seq } : undefined}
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
            <span className="mono kn-sub-id">
              ${r.claimId}${r.category ? ` · ${r.category}` : ''}${r.scope ? ` · ${r.scope}` : ''}
            </span>
            <button
              type="button"
              className="btn-ghost kn-btn-compact"
              onClick=${() => openGraphClaim(r.claimId)}
            >
              그래프 보기
            </button>
          </div>
        </div>
      `,
    },
    {
      id: 'stage',
      header: 'Stage',
      sortable: true,
      accessor: (r) => r.stage,
      cell: (r) => html`<span className="kn-badge">${r.stage}</span>`,
    },
    {
      id: 'supportCount',
      header: 'Support',
      numeric: true,
      sortable: true,
      sortValue: (r) => r.supportCount,
      observed: (r) => observedValue(r.supportCount),
    },
    {
      id: 'sourceBound',
      header: '근거 유형',
      cell: (r) => r.hasSourceBound
        ? html`<span className="kn-badge kn-badge--ok">Source-Bound</span>`
        : html`<span className="kn-badge kn-badge--idle">Ordinary</span>`,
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

  const writerColumns = useMemo<readonly DataTableColumn<LibrarianWriterRow>[]>(() => [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (r) => r.keeper,
      cell: (r) => html`<${KeeperBadge} id=${r.keeper} portrait=${true} />`,
    },
    {
      id: 'state',
      header: 'Writer State',
      sortable: true,
      accessor: (r) => r.state,
      cell: (r) => {
        const tone = r.state === 'open' || r.state === 'idle'
          ? 'ok'
          : r.state === 'stopped' || r.state === 'refused_at_bottom'
            ? 'err'
            : 'warn'
        return html`
          <span className=${`kn-badge kn-badge--${tone}`}>
            ${r.state}${r.stopReason ? ` (${r.stopReason})` : ''}
          </span>
        `
      },
    },
    {
      id: 'snapshot',
      header: 'Snapshot File',
      cell: (r) => r.snapshotFault
        ? html`<span className="kn-badge kn-badge--err">Fault: ${r.snapshotFault}</span>`
        : r.snapshotSha
          ? html`<span className="mono kn-sub-id">${r.snapshotSha.slice(0, 12)}… (${formatBytes(r.snapshotBytes)})</span>`
          : html`<span className="dtable-absent">없음</span>`,
    },
    {
      id: 'recovery',
      header: '메모리 복구',
      cell: (r) => canAdminRecovery
        ? html`
            <div className="kn-actions">
              <button
                type="button"
                className="btn-ghost kn-btn-compact"
                disabled=${actBusy !== null}
                onClick=${() => void executeRecoveryAct(r.keeper, 'resume')}
              >
                resume
              </button>
              ${r.snapshotSha && html`
                <button
                  type="button"
                  className="kn-btn-warn kn-btn-compact"
                  disabled=${actBusy !== null}
                  onClick=${() => void executeRecoveryAct(r.keeper, 'adopt', { observed: r.snapshotSha! })}
                >
                  adopt
                </button>
              `}
              <button
                type="button"
                className="btn-ghost kn-btn-compact"
                onClick=${() => {
                  setActKeeper(r.keeper)
                  setActKind(r.snapshotSha ? 'adopt' : 'restart_reading')
                  setActObserved(r.snapshotSha ?? '')
                  setActTurnLog('')
                  setActLine('0')
                  setActStore('')
                  setActAt('')
                  setActOffset('0')
                }}
              >
                고급 복구…
              </button>
            </div>
          `
        : html`<span className="dtable-absent" data-testid="memory-recovery-admin-locked">
            ${recoveryUnavailable ? '조회 전용' : '관리자 전용'}
          </span>`,
    },
  ], [actBusy, epoch, canAdminRecovery, recoveryUnavailable])

  const flowBucketSizeSec = useMemo(
    () => (diving && diffData ? computeWorldFlowBucketSizeSec(diffData.revisions) : null),
    [diving, diffData],
  )

  const activeDiffEntries = useMemo(() => {
    if (!diving || !diffData) return []
    const rawList = diffSubTab === 'added'
      ? diffData.added
      : diffSubTab === 'updated'
        ? diffData.updated
        : diffData.retracted
    const structured = rawList.map((entry, idx) => parseStructuredDiffEntry(entry, diffSubTab, idx))
    if (!brushRange) return structured
    return structured.filter((item) => matchesWorldFlowBrushRange(item.timestampSec, brushRange, flowBucketSizeSec))
  }, [diving, diffData, diffSubTab, brushRange, flowBucketSizeSec])

  const syncPill = (() => {
    const worldLoading = worldObs.kind === 'loading'
    const diffLoading = diffObs.kind === 'loading'
    const parts: string[] = []
    if (worldLoading && diffLoading) {
      parts.push('World Memory · Diff 불러오는 중…')
    } else if (worldLoading) {
      parts.push('World Memory 불러오는 중…')
    } else if (diffLoading) {
      parts.push(`${activeWin} 메모리 Diff 불러오는 중…`)
    }
    if (worldLate && diffLate) {
      parts.push('마지막 조회')
    } else if (worldLate) {
      parts.push('World Memory · 마지막 조회')
    } else if (diffLate) {
      parts.push(`${activeWin} Diff · 마지막 조회`)
    }
    if (parts.length === 0) return null
    return {
      tone: (worldLate || diffLate ? 'warn' : 'info') as 'warn' | 'info',
      loading: worldLoading || diffLoading,
      text: parts.join(' · '),
    }
  })()

  const filteredClaims = useMemo(() => {
    const all = world?.claims ?? []
    const needle = claimQuery.trim().toLowerCase()
    if (needle === '') return all
    return all.filter((row) =>
      row.claim.toLowerCase().includes(needle)
      || row.claimId.toLowerCase().includes(needle)
      || (row.category?.toLowerCase().includes(needle) ?? false))
  }, [world, claimQuery])

  useLayoutEffect(() => {
    const root = memoryRootRef.current
    if (!root || !diving) return
    if (root.querySelector('[data-shortcut-search="true"]')) return
    const firstSearch = root.querySelector<HTMLInputElement>('input[type="search"]')
    firstSearch?.setAttribute('data-shortcut-search', 'true')
  }, [diving, visibleSection])

  return html`
    <div ref=${memoryRootRef} className="kn-scroll-body">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.memory)}</h1>
      <div className="kn-toolbar wm-provenance">
        <div className="kn-chips">
          ${world?.ledgerSha256 && html`
            <span className="mono kn-sub-id">
              sha256:${world.ledgerSha256.slice(0, 12)}
            </span>
          `}
        </div>
        <div className="kn-toolbar-status-slot">
          ${syncPill && html`
            <span className=${`kn-status-pill kn-status-pill--${syncPill.tone}`} role="status" title=${syncPill.text}>
              ${syncPill.loading && html`<${InlineSpinner} size="xs" />`}
              <span className="kn-status-pill-text">${syncPill.text}</span>
            </span>
          `}
        </div>
        <div className="kn-actions">
          <${RefreshButton} onRefresh=${refresh} />
        </div>
      </div>

      ${worldObs.kind === 'failed' && html`<div className="kn-notice kn-notice--err" role="alert">World Memory 조회 실패. ${worldObs.error.message}</div>`}
      ${(worldObs.kind === 'absent' || worldObs.kind === 'unreported') && html`<p role="status">서버에서 World Memory를 확인할 수 없습니다.</p>`}
      ${linkedTargetAvailable === false && html`
        <p className="kn-notice" role="status" data-testid="world-memory-link-unavailable">
          ${linkedKind === 'keeper'
            ? '이 Keeper의 공개 월드 메모리 기여가 없습니다.'
            : '현재 공개 월드 메모리에서 링크의 기억을 찾을 수 없습니다.'}
        </p>
      `}

      ${diffObs.kind === 'failed' && html`<div className="kn-notice kn-notice--err" role="alert">${activeWin} 메모리 Diff 조회 실패. ${diffObs.error.message}</div>`}
      ${(diffObs.kind === 'absent' || diffObs.kind === 'unreported') && html`<p role="status">서버에서 ${activeWin} 메모리 Diff를 확인할 수 없습니다.</p>`}

      <div ref=${readingRegion} hidden=${diving}>
        <${WorldMemoryReading} key=${epoch} claims=${world?.claims} participation=${worldParticipation?.byClaim}
          chronology=${chronology} diff=${diffData} window=${activeWin} onWindowChange=${setTimeWindow}
          historyStatus=${chronologyStatus}
          currentStatus=${worldObs.kind === 'value' ? 'ready' : worldObs.kind === 'loading' ? 'loading'
            : worldObs.kind === 'failed' ? 'failed' : 'unavailable'}
          onDive=${openReadingDive} />
      </div>
      ${diving && html`
      <button type="button" className="btn-ghost" ref=${returnButton} onClick=${() => setDiveEpoch(null)}>← 기억 목록으로</button>
      ${world && worldGraphLayout && fullWorldGraph && readWorldBundles && worldParticipation && html`
        <${MemoryGraphView}
          primaryLayout=${worldGraphLayout}
          chronologyPane=${chronologyPane}
          prewarmWorldBundles=${hasFreshWorld && diffObs.kind === 'value' && !diffObs.stale ? readWorldBundles : undefined}
          worldAtlasSnapshot=${graphProjection === null ? worldAtlasSnapshot : null}
          overviewSubtitle=${`공개 기억 ${world.claims.length.toLocaleString('ko-KR')}건`}
          chronologyRequest=${chronologyRequest.sequence}
          focusChronologyRecord=${chronologyRequest.focusRecord ? focusChronologyRecord : undefined}
          onSelectView=${() => { revealLinkedChange.current = false }}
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
            <div className="wc-matrix-period">
              <${WorldMemoryHistoryCoverage} coverage=${diffData?.historyCoverage} />
              <${WorldMemoryPeriodPicker} window=${activeWin} onWindowChange=${setTimeWindow} />
            </div>
            ${changedClaimIds !== null ? html`
              <${WorldMemoryRelationMatrix} key=${epoch} layout=${fullWorldGraph} changedClaimIds=${changedClaimIds}
                window=${activeWin} position=${browsePosition.matrix}
                selectedClaimId=${selectedClaimId} onSelectClaim=${selectWorldClaim} />
            ` : html`<p className="wc-empty" role="status">${chronologyStatus === 'loading'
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
            const pinned = toggleWorldMemorySelection(current.pinned, id)
            return { ...current, pinned, pinnedOnly: current.pinnedOnly && pinned.size > 0 }
          })}
          focusRequest=${memorySelection === storedSelection ? focusClaimReq : null}
          testIdPrefix="world-mg"
        />
      `}
      ${!worldGraphLayout && renderReplyRail()}
      ${!worldGraphLayout && chronologyPane}

      ${(world || diffData) && html`
        <div className="ov-kpis wm-totals">
          ${world && html`
            <div className="ov-kpi">
              <div className="ov-kpi-k">Claims</div>
              <div className="ov-kpi-v">${world.ledgerState === 'missing' ? '없음' : String(world.claimsCount)}</div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">Facts</div>
              <div className="ov-kpi-v">${world.ledgerState === 'missing' ? '없음' : String(world.factsCount)}</div>
            </div>
            <div className="ov-kpi">
              <div className="ov-kpi-k">Active Conflicts</div>
              <div className=${`ov-kpi-v ${world.conflictsCount > 0 ? 'warn' : 'ok'}`}>${String(world.conflictsCount)}</div>
            </div>
          `}
          <div className="ov-kpi">
            <div className="ov-kpi-k">Window Diff (${activeWin})</div>
            <div className="ov-kpi-v kn-kpi-compact">
              ${formatObserved(diffObs, diff => `+${diff.counts.added} / ~${diff.counts.updated} / -${diff.counts.retracted}`)}
            </div>
          </div>
          <div className="ov-kpi">
            <div className="ov-kpi-k">Retrieval Heat (H/W/C/0x)</div>
            <div className="ov-kpi-v kn-kpi-compact">
              ${formatObserved(diffObs, ({ retrievalHeat }) => retrievalHeat
                ? `${retrievalHeat.hot}/${retrievalHeat.warm}/${retrievalHeat.cold}/${retrievalHeat.neverRetrieved}`
                : 'Retrieval history unavailable')}
            </div>
          </div>
          ${world?.worldMvcc && html`
            <div className="ov-kpi">
              <div className="ov-kpi-k">MVCC Rev / Edges</div>
              <div className="ov-kpi-v kn-kpi-compact">
                r${world.worldMvcc.digestRevision ?? '없음'} · ${world.worldMvcc.edgesCount}
              </div>
            </div>
          `}
        </div>
      `}

      ${diffData && html`<${UPlotChart}
          id="world-memory-flow"
          title=${`Memory Flow (Added ▲ / Retracted ▼${hasFlowTotal ? ' vs Net Total' : ''} · ${activeWin})`}
          subtitle=${html`<span className="mono kn-sub-id">scope=world · window=${activeWin}
            ${!hasFlowTotal && flowChartData[0].length > 0 && ' · 구간 끝 수량을 확인할 수 없어 증감만 표시합니다.'}</span>`}
          data=${flowChartData}
          series=${hasFlowTotal ? MEMORY_FLOW_SERIES : MEMORY_FLOW_SERIES.slice(0, 2)}
          height=${210}
          brushRange=${brushRange}
          onBrushRange=${setBrushRange}
          brushHint="드래그 범위 필터 · 핀치 확대 · 좌우 스와이프"
          emptyLabel="선택한 기간 내 메모리 변동 틱이 없습니다."
      />`}

      ${world && html`
        <section className="kn-section" aria-label="World Briefing">
          <div className="kn-section-head">
            <h3 className="kn-section-title">World Briefing</h3>
            <div className="kn-chips">
              <span className=${`kn-badge ${world.briefing.status === 'current' ? 'kn-badge--ok' : world.briefing.status === 'stale' ? 'kn-badge--warn' : 'kn-badge--idle'}`}>
                ${world.briefing.status}
              </span>
              <span className="kn-badge">Sources: ${world.briefing.sourceIdsCount}</span>
              ${world.briefing.buildingTarget !== null && html`
                <span className="kn-badge kn-badge--info">
                  ${world.briefing.buildingRemaining === null
                    ? '브리핑 생성 중'
                    : `브리핑 생성 중 · ${world.briefing.buildingTarget - world.briefing.buildingRemaining}/${world.briefing.buildingTarget}`}
                </span>
              `}
            </div>
          </div>
          ${world.briefing.error && html`<div className="kn-notice kn-notice--err">${world.briefing.error}</div>`}
          ${world.briefing.text
            ? html`<${MarkdownContent} class="kn-body-md" text=${world.briefing.text} />`
            : html`<span className="dtable-absent">World Briefing 본문이 아직 생성되지 않았습니다.</span>`}
        </section>
      `}

      ${(world || diffData) && html`
        <div className="kn-chips" ...${sectionTabs.list} aria-label="World Memory 상세 섹션">
          ${world && html`
            <button type="button" ...${sectionTabs.tab('claims')} className="btn-ghost btn-sm" onClick=${() => setSection('claims')}>
              Claims <span className="kn-count">${world.claims.length}</span>
            </button>
            <button type="button" ...${sectionTabs.tab('conflicts')} className="btn-ghost btn-sm" onClick=${() => setSection('conflicts')}>
              Active Conflicts <span className="kn-count">${world.activeConflicts.length}</span>
            </button>
          `}
          <button type="button" ...${sectionTabs.tab('diff')} className="btn-ghost btn-sm" onClick=${() => setSection('diff')}>
            Temporal Diff (${activeWin})
          </button>
          ${world && html`<button type="button" ...${sectionTabs.tab('writers')} className="btn-ghost btn-sm" onClick=${() => setSection('writers')}>
            Librarian Writers <span className="kn-count">${world.writers.length}</span>
          </button>`}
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
            caption="World Memory Claims 목록"
            emptyLabel=${claimQuery.trim() !== '' ? '조건에 맞는 World Claim이 없습니다.' : '기록된 World Claim이 없습니다.'}
          />
        `}

        ${world && visibleSection === 'conflicts' && html`
          <div className="kn-stack-2" role="region" aria-label="Side-by-Side Active Conflicts Inspector">
            <div className="kn-notice kn-notice--info" role="note">
              읽기 전용 충돌 검사기 (Read-Only): 현재 서버에는 World Memory 충돌 해소 쓰기 API가 노출되어 있지 않습니다. 허위 해소 버튼을 제공하지 않으며, 각 Keeper의 원천 사실과 경합 주장을 나란히 비교할 수 있습니다.
            </div>
            ${world.activeConflicts.length === 0
              ? html`<div className="kn-section"><span className="dtable-absent">활성 메모리 충돌이 없습니다 (0).</span></div>`
              : world.activeConflicts.map((cf) => html`
                  <section key=${cf.conflictId} className="kn-section">
                    <div className="kn-section-head">
                      <strong>${cf.description || cf.conflictId}</strong>
                      <span className="kn-badge kn-badge--warn">경합 주장 ${cf.memberCount}건</span>
                    </div>
                    <div className="kn-conflict-grid">
                      ${cf.competingClaims.map((cc, idx) => html`
                        <article key=${`${cc.keeperId}-${cc.claimSha256}-${idx}`} className="kn-conflict-card">
                          <div className="kn-row-top">
                            <${KeeperBadge} id=${cc.keeperId} />
                            <span className="kn-badge">${cc.storeKind}</span>
                          </div>
                          <${MarkdownContent} class="kn-body-md" text=${cc.claim ?? '(원문 미해석)'} />
                          <div className="kn-row-meta mono">
                            <span>sha:${cc.claimSha256.slice(0, 10)}</span>
                            ${cc.path && html`<span>${cc.path}</span>`}
                            ${cc.resolved && html`<span className="kn-badge kn-badge--ok">resolved</span>`}
                          </div>
                        </article>
                      `)}
                    </div>
                  </section>
                `)}
          </div>
        `}

        ${visibleSection === 'diff' && html`
          <section className="kn-section" aria-label="Temporal Memory Diff">
            <div className="kn-toolbar">
              <div className="kn-chips" role="group" aria-label="Diff 유형">
                <button type="button" className="btn-ghost btn-sm" aria-pressed=${diffSubTab === 'added'} onClick=${() => setDiffSubTab('added')}>
                  Added <span className="kn-count">${diffData ? diffData.counts.added : '—'}</span>
                </button>
                <button type="button" className="btn-ghost btn-sm" aria-pressed=${diffSubTab === 'updated'} onClick=${() => setDiffSubTab('updated')}>
                  Updated <span className="kn-count">${diffData ? diffData.counts.updated : '—'}</span>
                </button>
                <button type="button" className="btn-ghost btn-sm" aria-pressed=${diffSubTab === 'retracted'} onClick=${() => setDiffSubTab('retracted')}>
                  Retracted <span className="kn-count">${diffData ? diffData.counts.retracted : '—'}</span>
                </button>
              </div>
              ${diffData && (diffData.counts.incompleteBatches > 0 || diffData.counts.abortedBatches > 0) && html`
                <span className="kn-badge kn-badge--warn">
                  Incomplete: ${diffData.counts.incompleteBatches} · Aborted: ${diffData.counts.abortedBatches}
                </span>
              `}
            </div>
            ${brushRange && html`
              <div className="mg-brush-banner" role="status">
                <span>차트 선택 범위 필터: <strong className="mono">${formatBrushRangeLabel(brushRange)}</strong> (${activeDiffEntries.length}건)</span>
                <button type="button" className="mg-zoom-btn" onClick=${() => setBrushRange(null)}>필터 해제</button>
              </div>
            `}
            ${diffData !== null && (activeDiffEntries.length === 0
              ? html`<span className="dtable-absent">${activeWin} 기간 내 ${diffSubTab} 항목이 없습니다.</span>`
              : activeDiffEntries.map((item) => html`
                  <details key=${item.key} className="ap-disclosure" data-testid="memory-diff-entry">
                    <summary className="ap-disclosure-trigger">
                      <span className="kn-diff-summary-text">${item.summary}</span>
                      <span className="kn-chips">
                        ${item.authorKeeper && html`<${KeeperBadge} id=${item.authorKeeper} />`}
                        ${item.seq !== null && html`<span className="mono kn-sub-id">#${item.seq}</span>`}
                        <span className="mono kn-sub-id">Before/After ▸</span>
                      </span>
                    </summary>
                    <div className="ap-disclosure-body mg-diff-card">
                      <div className="mg-diff-head">
                        <span className="mono">${item.factId ?? item.key}</span>
                        ${item.recordedAt && html`<span className="mono">${item.recordedAt}</span>`}
                      </div>
                      <div className="mg-diff-grid">
                        ${item.beforeText && html`
                          <div className="mg-diff-pane mg-diff-pane--before">
                            <span className="mg-diff-label">Before</span>
                            <p className="mg-diff-text">${item.beforeText}</p>
                          </div>
                        `}
                        ${item.afterText && html`
                          <div className="mg-diff-pane mg-diff-pane--after">
                            <span className="mg-diff-label">After</span>
                            <p className="mg-diff-text">${item.afterText}</p>
                          </div>
                        `}
                      </div>
                      <details className="ap-disclosure mg-diff-raw">
                        <summary className="ap-disclosure-trigger">원본 JSON</summary>
                        <div className="ap-disclosure-body">
                          <${StructuredPayloadView} value=${item.rawJson} defaultCollapsed=${false} testId="memory-diff-payload" />
                        </div>
                      </details>
                    </div>
                  </details>
                `))}
          </section>
        `}

        ${world && visibleSection === 'writers' && html`
          <section className="kn-section" aria-label="Librarian Writers 상태 및 복구">
            <div className="kn-section-head">
              <h3 className="kn-section-title">Librarian Writer 상태 · 메모리 복구</h3>
              <div className="kn-chips">
                <span className=${`kn-badge ${world.writersMode === 'running' ? 'kn-badge--ok' : 'kn-badge--idle'}`}>
                  ${world.writersMode}
                </span>
                <span className="kn-badge kn-badge--err">Errors: ${world.writersErrorCount}</span>
                <span className="kn-badge kn-badge--warn">Warns: ${world.writersWarnCount}</span>
              </div>
            </div>

            ${actFeedback && html`
              <div className=${`kn-notice kn-notice--${actFeedback.kind}`} role="alert">${actFeedback.message}</div>
            `}

            <${DataTable}
              data=${world.writers}
              columns=${writerColumns}
              getRowId=${(r: LibrarianWriterRow) => r.keeper}
              caption="Librarian Writer 상태 및 복구 작업"
              emptyLabel="이 프로세스에서 실행 중인 Librarian Writer가 없습니다."
            />

            ${canAdminRecovery && actKeeper && html`
              <form
                className="kn-section kn-recovery-box"
                onSubmit=${(e: SyntheticEvent) => {
                  e.preventDefault()
                  void executeRecoveryAct(actKeeper, actKind)
                }}
              >
                <div className="kn-section-head">
                  <strong>Librarian 메모리 복구 — ${actKeeper}</strong>
                  <button type="button" className="btn-ghost" onClick=${() => setActKeeper(null)}>닫기</button>
                </div>
                <div className="kn-grid-auto">
                  <select
                    className="kn-select"
                    value=${actKind}
                    onChange=${(e: SyntheticEvent) => setActKind((e.target as HTMLSelectElement).value as RecoveryActKind)}
                    aria-label="메모리 복구 작업 선택"
                  >
                    <option value="resume">resume</option>
                    <option value="adopt">adopt (snapshot sha256)</option>
                    <option value="restart_reading">restart_reading (turn_log id)</option>
                    <option value="skip_item">skip_item (target)</option>
                    <option value="skip_line">skip_line (byte offset)</option>
                  </select>

                  ${(actKind === 'adopt' || actKind === 'restart_reading') && html`
                    <input
                      type="text"
                      className="kn-input mono"
                      placeholder=${actKind === 'adopt' ? 'snapshot SHA-256' : 'turn_log Log_started ID'}
                      value=${actObserved}
                      onInput=${(e: SyntheticEvent) => setActObserved((e.target as HTMLInputElement).value)}
                      aria-label="observed 값"
                    />
                  `}

                  ${actKind === 'skip_item' && html`
                    <input
                      type="text"
                      className="kn-input mono"
                      placeholder="turn_log ID"
                      value=${actTurnLog}
                      onInput=${(e: SyntheticEvent) => setActTurnLog((e.target as HTMLInputElement).value)}
                      aria-label="turn_log ID"
                    />
                    <input
                      type="number"
                      min="0"
                      className="kn-input tnum"
                      placeholder="line offset"
                      value=${actLine}
                      onInput=${(e: SyntheticEvent) => setActLine((e.target as HTMLInputElement).value)}
                      aria-label="line offset"
                    />
                    <input
                      type="text"
                      className="kn-input mono"
                      placeholder="store (head_item일 때만)"
                      value=${actStore}
                      onInput=${(e: SyntheticEvent) => setActStore((e.target as HTMLInputElement).value)}
                      aria-label="store"
                    />
                    <input
                      type="number"
                      min="0"
                      className="kn-input tnum"
                      placeholder="at index (head_item일 때만)"
                      value=${actAt}
                      onInput=${(e: SyntheticEvent) => setActAt((e.target as HTMLInputElement).value)}
                      aria-label="at index"
                    />
                  `}

                  ${actKind === 'skip_line' && html`
                    <input
                      type="number"
                      min="0"
                      className="kn-input tnum"
                      placeholder="byte offset"
                      value=${actOffset}
                      onInput=${(e: SyntheticEvent) => setActOffset((e.target as HTMLInputElement).value)}
                      aria-label="byte offset"
                    />
                  `}
                </div>
                <div className="kn-actions">
                  <button type="submit" className="kn-btn-warn" disabled=${actBusy !== null}>
                    ${actBusy ? '실행 중…' : `${actKind} 실행`}
                  </button>
                </div>
              </form>
            `}
          </section>
        `}
        </div>
      `}
      `}
    </div>
  `
}
