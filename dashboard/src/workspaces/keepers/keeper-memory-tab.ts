import { memoryDateKey, memoryInstant } from '../knowledge/memory-time'
import { buildMemoryRecoveryPayload } from '../../lib/memory-recovery'
/**
 * Entity Tab 2: `Memory` (`/keepers/:name/memory`)
 *
 * - `Query.keeperMemoryFacts` (`ordinary` & `source_bound` are unions of absent, present and read error)
 * - `Query.keeperMemoryJournal` with the activity events
 * - `Query.keeperMemoryOsInternals` (compaction, canonical_turns, memory_digest, librarian_molt)
 * - `POST /keepers/:k/memory/act` recovery (`resume|adopt|restart_reading|skip_item|skip_line`)
 * - `POST /keepers/:k/memory/retractions` cleanup CRUD with TargetLockedAction safety
 * - `POST /keepers/:k/memory/corrections` one fact's text, by a form (keeper-memory-correction.ts)
 * - `Query.keeperPersonalMemory` per-account facts, read when opened (keeper-personal-memory.ts)
 */

import { signal } from '@preact/signals-react'
import { KEEPER_GROUP_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { isDismissEscape } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { pendingRecovery, recoveryMessage, recoveryRead, retractionInFlight, startRetraction } from './keeper-retraction-recovery'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { UPlotChart, type UPlotBrushRange, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import { activeWorkspaceId, authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import type { ResolvedRoute } from '../../routes/router'
import { worldMemoryHash } from '../knowledge/world-memory-location'
import { pushShellToast } from '../../shell/shell-state'
import { canAccessKeeperChat, canAccessKeeperPrivateContent, isOperatorKeeper, isPersonKeeper } from './keeper-access'
import {
  buildCategoryDistribution,
  buildKeeperCategoryGraphLayout,
  buildKeeperMergePipelineLayout,
  buildKeeperMergeVelocityData,
  labelForActivityKind,
  normalizeCategory,
  toneForActivityKind,
} from '../knowledge/memory-graph-model'
import { MemoryGraphView, type MemoryGraphFocusRequest } from '../knowledge/memory-graph-view'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { KeeperMemoryReading } from './keeper-memory-reading'
import { KeeperMemoryCorrection } from './keeper-memory-correction'
import { fetchKeeperPromptCapturesApi } from './keeper-prompt-api'
import {
  FactClaim,
  FactDigest,
  FactLineageCell,
  FactSeen,
  ordinaryFactKey,
  sourceBoundFactKey,
  withToggled,
} from './keeper-memory-fact-cells'
import { KeeperMemoryPostcards } from './keeper-memory-postcards'
import { ordinaryMemoryIdPattern } from './keeper-memory-postcards-api'
import { personalMemoryIdPattern } from './keeper-personal-memory-api'
import { KeeperPersonalMemory } from './keeper-personal-memory'
import { readKeeperMemoryFacts } from './keeper-memory-facts-read'
import { readKeeperMemoryInternals } from './keeper-memory-internals-read'
import { readKeeperMemoryJournal } from './keeper-memory-journal-read'
import { toKeeperGraphFacts, type RichOrdinaryMemoryFact } from './keeper-memory-graph-data'
import { postKeeperMemoryAct, postKeeperMemoryRetractions } from './keeper-memory-actions-api'
import { keeperMemoryEvidenceChanged } from './keeper-observer-events'
import type { KeeperOwnership, SourceBoundMemoryFact } from './types'

const KEEPER_MERGE_VELOCITY_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '생성 · 재관측', colorToken: '--ok-fg', width: 1.75, fillAlpha: 0.14 },
  { label: '병합 · 수정', colorToken: '--brass-1', width: 2.0, fillAlpha: 0.16 },
  { label: '철회 · 무효화', colorToken: '--err-fg', width: 1.75, fillAlpha: 0.12 },
]

export interface KeeperMemoryTabProps {
  /** The address the Keepers screen is drawn for. */
  readonly route: ResolvedRoute
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}

function summarizeMemoryValue(v: unknown): string | null {
  if (v === null || v === undefined) return null
  if (typeof v === 'string') return v.trim() || null
  if (typeof v === 'number' || typeof v === 'boolean') return String(v)
  if (typeof v === 'object' && !Array.isArray(v)) {
    const rec = v as Record<string, unknown>
    const parts: string[] = []
    for (const key of ['state', 'kind', 'status', 'stop', 'reason', 'error']) {
      if (typeof rec[key] === 'string' && (rec[key] as string).trim()) {
        parts.push(`${key}=${(rec[key] as string).trim()}`)
      }
    }
    if (parts.length > 0) return parts.join(' · ')
    const keys = Object.keys(rec)
    return keys.length > 0 ? `{${keys.slice(0, 3).join(', ')}}` : null
  }
  if (Array.isArray(v)) return v.length > 0 ? `${v.length}건` : null
  return null
}

export function KeeperMemoryTab(props: KeeperMemoryTabProps) {
  const session = authSession.value
  if (!canAccessKeeperPrivateContent(props.ownership, session)) {
    if (isPersonKeeper(props.ownership)) {
      return html`
        <section className="kp-scroll-pane" data-keeper-tab="memory" aria-label="Keeper 메모리">
          <div className="kp-card" data-testid="keeper-memory-owner-only" role="status">
            <h3>${resolveCopy(KEEPER_GROUP_COPY.memory)}</h3>
            <p>개인 Keeper의 메모리 Facts·Journal 조회 및 복구/철회는 소유자 전용입니다.</p>
          </div>
        </section>
      `
    }
    if (!isOperatorKeeper(props.ownership)) {
      return html`
        <section className="kp-scroll-pane" data-keeper-tab="memory" aria-label="Keeper 메모리">
          <div className="kp-card" data-testid="keeper-memory-ownership-unknown" role="status">
            <h3>${resolveCopy(KEEPER_GROUP_COPY.memory)}</h3>
            <p>Keeper 소유권을 확인할 수 없어 메모리 Facts·Journal 조회 및 복구/철회가 차단되었습니다.</p>
          </div>
        </section>
      `
    }
    return html`
      <section className="kp-scroll-pane" data-keeper-tab="memory" aria-label="Keeper 메모리">
        <div className="kp-card" data-testid="keeper-memory-admin-locked" role="status">
          <h3>${resolveCopy(KEEPER_GROUP_COPY.memory)}</h3>
          <p>Keeper 메모리 Facts·Journal 조회 및 복구/철회는 관리자 전용입니다.</p>
        </div>
      </section>
    `
  }
  const { route } = props
  const id = route.query.postcard
  const postcardId = route.workspace === 'keepers' && route.entityId === props.keeperName
    && route.entityTab === 'memory' && id && (ordinaryMemoryIdPattern.test(id) || personalMemoryIdPattern.test(id)) ? id : undefined
  return html`<${KeeperMemoryView} key=${JSON.stringify([sessionEpoch.value, props.keeperName])}
    ...${props} postcardId=${postcardId} />`
}

type MemoryActionState =
  | { readonly kind: 'pending' }
  | { readonly kind: 'error'; readonly text: string }

function MemoryActionNotice({ state, pending }: {
  readonly state: MemoryActionState | null
  readonly pending: string
}) {
  if (state?.kind === 'pending') return html`<span className="sr-only" role="status">${pending}</span>`
  if (state?.kind === 'error') return html`<div className="ap-error" role="alert">${state.text}</div>`
  return null
}

function KeeperMemoryView(props: KeeperMemoryTabProps & { readonly postcardId?: string }) {
  const { keeperName, postcardId } = props
  const [diveOpen, setDiveOpen] = useState(Boolean(postcardId))
  const memRootRef = useRef<HTMLDivElement>(null)
  const returnToReading = useRef<HTMLElement | null>(null)
  useShortcutSearchTarget(memRootRef)
  useEffect(() => {
    if (!diveOpen && returnToReading.current) {
      if (returnToReading.current.isConnected) returnToReading.current.focus()
      returnToReading.current = null
    }
  }, [diveOpen])
  useEffect(() => { if (postcardId) setDiveOpen(true) }, [postcardId])
  const personalLink = postcardId && personalMemoryIdPattern.test(postcardId) ? postcardId : undefined
  const postcardSelection = useMemo(() => signal<string | null>(postcardId ?? null), [postcardId])
  const factsRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => readKeeperMemoryFacts(keeperName, { signal }), [keeperName],
  ))
  const internalsRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => readKeeperMemoryInternals(keeperName, { signal }), [keeperName],
  ), false, diveOpen)
  const capturesRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperPromptCapturesApi(keeperName, 100, signal), [keeperName],
  ))
  const journalRead = useKeeperRead(useCallback(
    (signal: AbortSignal) => readKeeperMemoryJournal(keeperName, 150, { signal }), [keeperName],
  ))
  const recovery = pendingRecovery(keeperName, 'ordinary')
  const facts = recovery ? null : factsRead.data
  const { data: internals } = internalsRead
  const { data: journal } = journalRead
  const [search, setSearch] = useState('')
  const [readingSearch, setReadingSearch] = useState('')
  const [categoryFilter, setCategoryFilter] = useState<string | null>(null)
  const [brushRange, setBrushRange] = useState<UPlotBrushRange | null>(null)
  const [focusFactReq, setFocusFactReq] = useState<MemoryGraphFocusRequest | null>(null)
  const [showAllJournal, setShowAllJournal] = useState(false)
  const [showAllActivity, setShowAllActivity] = useState(false)
  const [toolsOpen, setToolsOpen] = useState(false)

  // The claims the reader opened, by fact, for the keeper shown. Kept here and
  // not in the cell: a row that scrolls out of a windowed table is unmounted,
  // and it has to come back the way it was left.
  const [openClaims, setOpenClaims] = useState<ReadonlySet<string>>(() => new Set())
  const toggleClaim = useCallback((key: string) => setOpenClaims((open) => withToggled(open, key)), [])

  // memory/act controls
  const [actKind, setActKind] = useState<'resume' | 'adopt' | 'restart_reading' | 'skip_line' | 'skip_item'>('resume')
  const [actObserved, setActObserved] = useState('')
  const [actOffset, setActOffset] = useState('0')
  const [actStore, setActStore] = useState('')
  const [actAt, setActAt] = useState('')
  const [actFeedback, setActFeedback] = useState<MemoryActionState | null>(null)

  // memory/retractions cleanup controls
  const [retractId, setRetractId] = useState('')
  const [retractReason, setRetractReason] = useState('')
  const [retractFeedback, setRetractFeedback] = useState<MemoryActionState | null>(null)
  const [correcting, setCorrecting] = useState<RichOrdinaryMemoryFact | null>(null)

  const actRequest = useRef<AbortController | null>(null)
  const mounted = useRef(false)
  const retracting = retractionInFlight(keeperName)
  const joined = useRef(retracting)

  // The three reads start together. The promise ends when all have ended: the
  // refresh button waits on it.
  const { refresh: refreshFacts } = factsRead
  const { refresh: refreshInternals } = internalsRead
  const { refresh: refreshJournal } = journalRead
  const { refresh: refreshCaptures } = capturesRead
  const loadAll = useCallback(
    () => Promise.all([refreshFacts(), refreshJournal(), refreshCaptures(), ...(diveOpen ? [refreshInternals()] : [])]),
    [refreshFacts, refreshInternals, refreshJournal, refreshCaptures, diveOpen],
  )

  // A re-opened tab can have read its rows while a detached POST was
  // committing. Its original component cannot refresh this resource.
  useEffect(() => {
    if (!joined.current || retracting) return
    joined.current = false
    if (!recovery) void loadAll()
  }, [retracting, recovery, loadAll])

  useEffect(() => {
    const epoch = currentSessionEpoch()
    let active = true
    let pending = false
    let running = false
    const refresh = async () => {
      pending = true
      if (running) return
      running = true
      try {
        while (pending && active && isEpochCurrent(epoch)) {
          pending = false
          await loadAll()
        }
      } finally { running = false }
    }
    const offFrame = subscribeObserverFrames(frame => {
      if (keeperMemoryEvidenceChanged(frame.data, keeperName)) void refresh()
    })
    const offReconnect = subscribeObserverReconnect(() => { void refresh() })
    const offResync = subscribeObserverResync(reason => { if (reason === 'observer_resync_required') void refresh() })
    return () => { active = false; offFrame(); offReconnect(); offResync() }
  }, [keeperName, loadAll])

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      actRequest.current?.abort()
    }
  }, [])

  const graphFacts = useMemo(
    () => (diveOpen && facts && facts.ordinary.state === 'present' ? toKeeperGraphFacts(facts.ordinary.facts) : []),
    [diveOpen, facts],
  )

  const categoryBuckets = useMemo(
    () => buildCategoryDistribution(graphFacts, internals?.librarian_molt.pending_molt_categories ?? []),
    [graphFacts, internals],
  )

  const categoryGraphLayout = useMemo(() => {
    if (!diveOpen || !facts || facts.ordinary.state !== 'present') return null
    return buildKeeperCategoryGraphLayout({
      keeper: keeperName,
      revision: facts.ordinary.revision,
      facts: graphFacts,
      pendingMoltCategories: internals?.librarian_molt.pending_molt_categories ?? [],
      invalidations: facts.ordinary.support_invalidations,
      categoryFilter,
      searchQuery: search,
    })
  }, [diveOpen, facts, keeperName, graphFacts, internals, categoryFilter, search])

  const mergePipelineLayout = useMemo(() => {
    const act = journal?.activity
    if (!diveOpen || !act) return null
    const mergedCats = new Map(journal.factCategories)
    for (const f of graphFacts) mergedCats.set(f.memoryId, normalizeCategory(f.category))
    const liveFactIds = facts && facts.ordinary.state === 'present'
      ? new Set(facts.ordinary.facts.map((f) => f.memory_id))
      : undefined
    return buildKeeperMergePipelineLayout({
      keeper: keeperName,
      events: act.events,
      factCategories: mergedCats,
      liveFactIds,
      brushRange,
      notes: act.dropped_unknown_events > 0
        ? [...act.notes, `알 수 없는 활동 이벤트 ${act.dropped_unknown_events}건이 제외되었습니다.`]
        : act.notes,
    })
  }, [diveOpen, journal, facts, graphFacts, keeperName, brushRange])

  const mergeVelocityData = useMemo(
    () => buildKeeperMergeVelocityData(diveOpen ? journal?.activity?.events ?? [] : []),
    [diveOpen, journal],
  )

  const visibleActivityEvents = useMemo(() => {
    const events = journal?.activity?.events ?? []
    if (!brushRange) return events
    return events.filter((ev) => memoryInstant(ev.recordedAt) !== null
      && ev.recordedAt >= brushRange.fromSec && ev.recordedAt <= brushRange.toSec)
  }, [journal, brushRange])

  const filteredOrdinary = useMemo<readonly RichOrdinaryMemoryFact[]>(() => {
    if (!facts || facts.ordinary.state !== 'present') return []
    const q = search.trim().toLowerCase()
    const cat = categoryFilter ? normalizeCategory(categoryFilter) : null
    return facts.ordinary.facts.filter((f) => {
      if (cat && normalizeCategory(f.category) !== cat) return false
      if (!q) return true
      return f.claim.toLowerCase().includes(q)
        || f.category.toLowerCase().includes(q)
        || f.memory_id.toLowerCase().includes(q)
    })
  }, [facts, search, categoryFilter])

  const eligiblePostcards = useMemo(() => filteredOrdinary.filter(f =>
    ordinaryMemoryIdPattern.test(f.memory_id) && f.claim.trim().length > 0), [filteredOrdinary])
  const pickedId = postcardSelection.value
  const ordinaryId = pickedId && ordinaryMemoryIdPattern.test(pickedId) ? pickedId : null
  const ordinaryCard = factsRead.received && facts?.ordinary.state === 'present'
    ? facts.ordinary.facts.find(f => f.memory_id === ordinaryId)
    : undefined
  const closeOrdinary = useCallback(() => { postcardSelection.value = null }, [postcardSelection])
  const onOrdinaryAccessLost = useCallback(() => {
    closeOrdinary()
    void refreshFacts()
  }, [closeOrdinary, refreshFacts])

  // The same response carries two independently versioned snapshots. An
  // ordinary retraction leaves the source-bound snapshot unchanged.
  const sourceBound = factsRead.data?.source_bound
  const filteredSourceBound = useMemo<readonly SourceBoundMemoryFact[]>(() => {
    if (sourceBound?.state !== 'present') return []
    const q = search.trim().toLowerCase()
    if (!q) return sourceBound.facts
    return sourceBound.facts.filter(
      (f) => f.claim.toLowerCase().includes(q) || f.path.toLowerCase().includes(q),
    )
  }, [sourceBound, search])

  useEffect(() => {
    if (recovery) {
      setRetractId('')
      setRetractReason('')
      setRetractFeedback(null)
      setToolsOpen(true)
    }
  }, [recovery])

  const selectFactForRetract = useCallback((memoryId: string) => {
    if (pendingRecovery(keeperName, 'ordinary') || retractionInFlight(keeperName)) return
    setRetractId(memoryId)
    setRetractReason((prev) => prev || 'operator_cleanup')
    setToolsOpen(true)
  }, [keeperName])

  const ordinaryColumns = useMemo<readonly DataTableColumn<RichOrdinaryMemoryFact>[]>(() => [
    {
      id: 'category',
      header: '카테고리',
      width: '9.5rem',
      accessor: (r) => r.category,
      cell: (r) => html`<span className="kp-mem-clip" title=${r.category}>${r.category}</span>`,
      sortable: true,
    },
    {
      id: 'claim',
      header: 'Claim',
      cell: (r) => html`
        <${FactClaim} open=${openClaims.has(ordinaryFactKey(r))} onToggle=${() => toggleClaim(ordinaryFactKey(r))}>
          <${MarkdownContent} text=${r.claim} />
        <//>
      `,
    },
    {
      id: 'lineage',
      header: '근거',
      width: '12.5rem',
      cell: (r) => html`
        <${FactLineageCell}
          fact=${r}
          onFocusGraph=${(id: string) => {
            const factCat = normalizeCategory(r.category)
            setCategoryFilter((cur) => (cur && normalizeCategory(cur) !== factCat ? null : cur))
            setFocusFactReq((prev) => ({ rawId: id, seq: (prev?.seq ?? 0) + 1 }))
          }}
        />
      `,
    },
    {
      id: 'last_seen',
      header: '마지막 확인',
      width: '6.5rem',
      cell: (r) => html`<${FactSeen} seenAt=${r.last_seen} firstSeenAt=${r.first_seen} />`,
      sortable: true,
      sortValue: (r) => memoryDateKey(r.last_seen),
    },
    { id: 'memory_id', header: 'ID', width: '6rem', cell: (r) => html`<${FactDigest} digest=${r.memory_id} />` },
    {
      id: 'act',
      header: '작업',
      width: '8rem',
      cell: (r) => html`
        <button
          type="button"
          className="btn-ghost btn-compact"
          disabled=${retracting}
          onClick=${() => selectFactForRetract(r.memory_id)}
        >
          철회 선택
        </button>
        <button type="button" className="btn-ghost btn-compact" onClick=${() => setCorrecting(r)}>고치기</button>
        ${ordinaryMemoryIdPattern.test(r.memory_id) && r.claim.trim() && html`
          <button type="button" className="btn-ghost btn-compact" disabled=${!factsRead.received}
            onClick=${() => { postcardSelection.value = r.memory_id }}>엽서</button>
        `}
      `,
    },
  ], [selectFactForRetract, retracting, openClaims, toggleClaim, factsRead.received, postcardSelection])

  const sourceBoundColumns = useMemo<readonly DataTableColumn<SourceBoundMemoryFact>[]>(() => [
    { id: 'path', header: '파일', width: '18rem', accessor: (r) => r.path, sortable: true },
    {
      id: 'claim',
      header: 'Claim',
      cell: (r) => html`
        <${FactClaim} open=${openClaims.has(sourceBoundFactKey(r))} onToggle=${() => toggleClaim(sourceBoundFactKey(r))}>
          <${MarkdownContent} text=${r.claim} />
        <//>
      `,
    },
    {
      id: 'first_seen',
      header: '처음 적음',
      width: '6.5rem',
      cell: (r) => html`<${FactSeen} seenAt=${r.first_seen} />`,
      sortable: true,
      sortValue: (r) => memoryDateKey(r.first_seen),
    },
    { id: 'sha', header: 'SHA256', width: '6rem', cell: (r) => html`<${FactDigest} digest=${r.sha256} />` },
  ], [openClaims, toggleClaim])

  const handleRunAct = async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(props.ownership, cur)) return
    if (actRequest.current) return
    const parsedPayload = buildMemoryRecoveryPayload({
      action: actKind,
      observed: actObserved,
      turnLog: actObserved,
      line: actOffset,
      offset: actOffset,
      store: actStore,
      at: actAt,
    })
    if (!parsedPayload.ok) {
      setActFeedback({ kind: 'error', text: parsedPayload.error })
      return
    }
    const payload = parsedPayload.value
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    actRequest.current = controller
    setActFeedback({ kind: 'pending' })
    const res = await postKeeperMemoryAct(keeperName, payload, controller.signal)
    if (controller.signal.aborted || !isEpochCurrent(epoch)) return
    actRequest.current = null
    if (!res.ok) {
      setActFeedback({ kind: 'error', text: res.error.message })
      return
    }
    setActFeedback(null)
    pushShellToast(`${payload.action} 적용 완료`, 'success')
    void loadAll()
  }

  const verifyRecovery = async () => {
    if (!recovery) return
    const result = await refreshFacts()
    if (result?.kind !== 'received' || result.data?.ordinary.state !== 'present') return
    const revision = result.data.ordinary.observedRevision
    if (mounted.current && revision !== undefined && recoveryRead(keeperName, 'ordinary', recovery, revision)) {
      void refreshJournal()
    }
  }

  const handleRetract = async () => {
    const cur = authSession.peek()
    if (!canAccessKeeperPrivateContent(props.ownership, cur)) return
    if (retractionInFlight(keeperName) || pendingRecovery(keeperName, 'ordinary')) return
    const id = retractId.trim()
    const reason = retractReason.trim()
    if (!id || !reason) {
      setRetractFeedback({ kind: 'error', text: 'memory_id와 사유를 모두 입력하세요.' })
      return
    }
    const epoch = currentSessionEpoch()
    const finish = startRetraction(keeperName, 'ordinary')
    if (!finish) return
    setRetractFeedback({ kind: 'pending' })
    const res = await postKeeperMemoryRetractions(keeperName, [{ memory_id: id, reason }])
    if (!finish(res.ok ? undefined : res.error.recovery) || !isEpochCurrent(epoch)) return
    if (!mounted.current) {
      if (!res.ok) pushShellToast(res.error.message, 'info')
      return
    }
    if (!res.ok) {
      if (res.error.recovery) return
      setRetractFeedback({ kind: 'error', text: res.error.message })
      return
    }
    const receipt = res.value.find(row => row.memoryId === id)
    if (!receipt) {
      setRetractFeedback({ kind: 'error', text: `${id}의 철회 결과를 확인할 수 없습니다.` })
      return
    }
    setRetractFeedback(null)
    pushShellToast(
      receipt.outcome === 'retracted' ? `철회 완료 · ${id}` : `현재 메모리에 없는 항목 · ${id}`,
      receipt.outcome === 'retracted' ? 'success' : 'info',
    )
    setRetractId(current => current.trim() === id ? '' : current)
    void loadAll()
  }

  const revision = factsRead.received && facts?.ordinary.state === 'present'
    ? facts.ordinary.revision
    : '미관측'
  const recoveryNotice = recovery && html`
    <div role="alert">${recoveryMessage(recovery)}</div>
    <button type="button" className="btn-ghost" disabled=${factsRead.loading} onClick=${() => void verifyRecovery()}>
      저널 확인 후 일반 기억 다시 읽기
    </button>
  `

  return html`
    <div ref=${memRootRef} className="kp-scroll-pane" data-keeper-tab="memory">
      <div className="kp-card-head">
        <h3>${resolveCopy(KEEPER_GROUP_COPY.memory)}</h3>
        <div className="kp-pill-row kp-mem-toolbar">
          <button type="button" className="btn-ghost" aria-expanded=${diveOpen}
            onClick=${() => setDiveOpen(!diveOpen)}>${diveOpen ? '기억 읽기로' : '자세히 보기'}</button>
          <input
            type="search"
            className="kp-input kp-mem-search"
            data-shortcut-search="true"
            placeholder="기억 찾기"
            aria-label="기억 찾기"
            value=${diveOpen ? search : readingSearch}
            onInput=${(e: SyntheticEvent) => (diveOpen ? setSearch : setReadingSearch)((e.currentTarget as HTMLInputElement).value)}
            onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
              if (!isDismissEscape(e)) return
              const current = diveOpen ? search : readingSearch
              if (current !== '') {
                e.preventDefault()
                e.stopPropagation()
                if (diveOpen) setSearch('')
                else setReadingSearch('')
              } else {
                e.currentTarget.blur()
              }
            }}
          />
          <${RefreshButton} targetLabel="일반 기억" onRefresh=${loadAll} />
        </div>
      </div>

      <a className="btn-ghost" href=${worldMemoryHash({ kind: 'keeper', id: keeperName })}>
        공유 기억 기여 보기
      </a>

      <div hidden=${diveOpen}>
        ${!diveOpen && html`${recoveryNotice}
          <${KeeperReadNotice} label="기억별 턴 캡처" read=${capturesRead} />
          <${KeeperReadNotice} label="메모리 사실" read=${factsRead} />
          <${KeeperReadNotice} label="기억 변화 저널" read=${journalRead} />
          ${facts?.ordinary.state === 'read_error' && html`<p className="ap-error" role="alert">${facts.ordinary.read_error}</p>`}`}
        <${KeeperMemoryReading} keeper=${keeperName} query=${readingSearch}
          facts=${facts} journal=${journal} captures=${capturesRead.data}
          canReadChat=${!diveOpen && canAccessKeeperChat(props.ownership, authSession.value)}
          correct=${setCorrecting}
          dive=${(id: string) => {
            returnToReading.current = document.activeElement instanceof HTMLElement ? document.activeElement : null
            setSearch('')
            setCategoryFilter(null)
            setFocusFactReq(prev => ({ rawId: id, seq: (prev?.seq ?? 0) + 1 }))
            setDiveOpen(true)
          }} />
      </div>

      ${diveOpen && html`
      ${categoryGraphLayout && html`
        <${MemoryGraphView}
          primaryLayout=${categoryGraphLayout}
          mergeLayout=${mergePipelineLayout}
          availableCategories=${categoryBuckets.map((b) => ({ category: b.category, count: b.total, pendingMolt: b.pendingMolt }))}
          activeCategoryFilter=${categoryFilter}
          primarySearchQuery=${search}
          onCategoryFilterChange=${setCategoryFilter}
          focusRequest=${focusFactReq}
          onSelectForRetract=${selectFactForRetract}
          brushRange=${brushRange}
          brushAppliesTo="merge"
          onClearBrush=${() => setBrushRange(null)}
          testIdPrefix="keeper-mg"
        />
      `}

      <!-- Memory OS Internals (4 Sections) -->
      <${KeeperReadNotice} label="Memory OS 내부 상태" read=${internalsRead} />
      ${internals && (() => {
        const { compaction } = internals
        const compactionDetail = compaction.read_error ?? (compaction.present
          ? [
              `archived ${compaction.archived_turns_count}`,
              `observations ${compaction.observations_count}`,
              compaction.archived_epochs_through === null ? null : `archived through epoch ${compaction.archived_epochs_through}`,
              compaction.covers_through_turn === null ? null : `covers ${compaction.covers_through_turn}`,
            ].filter(part => part !== null).join(' · ')
          : null)
        const writerStateLabel = summarizeMemoryValue(internals.librarian_molt.writer_state)
        const pendingMoltLabel = summarizeMemoryValue(internals.librarian_molt.pending_molt)
        const hasInternalsError = Boolean(compaction.read_error || internals.canonical_turns.read_error)
        return html`
          <details
            className="ap-disclosure"
            data-testid="keeper-memory-internals-disclosure"
            open=${hasInternalsError || undefined}
          >
            <summary className="ap-disclosure-trigger">
              <span>
                Memory OS 내부 상태
                ${hasInternalsError && html` <span className="kp-pill" data-tone="warn">⚠ 읽기 오류</span>`}
              </span>
            </summary>
            <div className="ap-disclosure-body">
            <section className="kp-grid-4" aria-label="Memory OS 내부 상태">
            <div className="kp-kv-box">
              <span className="kp-kv-k">Compaction</span>
              <span className="kp-kv-v">
                ${compaction.read_error
                  ? '⚠ 읽기 오류'
                  : compaction.present
                    ? `${compaction.epoch_count} epochs`
                    : '없음'}
              </span>
              ${compactionDetail !== null && html`<span
                className=${compaction.read_error ? 'kp-roster-sub kp-wrap-text' : 'kp-roster-sub'}
                title=${compactionDetail}
              >
                ${compactionDetail}
              </span>`}
            </div>
            <div className="kp-kv-box">
              <span className="kp-kv-k">Canonical Turns</span>
              <span className="kp-kv-v">
                ${internals.canonical_turns.read_error
                  ? '⚠ 읽기 오류'
                  : internals.canonical_turns.present
                    ? internals.canonical_turns.turn_count
                    : '없음'}
              </span>
              <span
                className=${internals.canonical_turns.read_error ? 'kp-roster-sub kp-wrap-text' : 'kp-roster-sub'}
                title=${internals.canonical_turns.read_error ?? `watermark ${internals.canonical_turns.compaction_watermark_seq ?? '없음'} · resets ${internals.canonical_turns.history_resets_count}`}
              >
                ${internals.canonical_turns.read_error
                  ? internals.canonical_turns.read_error
                  : `watermark ${internals.canonical_turns.compaction_watermark_seq ?? '없음'} · resets ${internals.canonical_turns.history_resets_count}`}
              </span>
            </div>
            <div className="kp-kv-box">
              <span className="kp-kv-k">Memory Digest</span>
              <span className="kp-kv-v">${internals.memory_digest.present ? `${internals.memory_digest.fact_count} facts` : '없음'}</span>
              <span className="kp-roster-sub">
                rev ${internals.memory_digest.revision ?? '없음'} · ${internals.memory_digest.bytes} B
              </span>
            </div>
            <div className="kp-kv-box">
              <span className="kp-kv-k">Librarian Molt</span>
              <span
                className="kp-kv-v"
                title=${`${internals.librarian_molt.writer_kind}${writerStateLabel ? ` · ${writerStateLabel}` : ''}`}
              >
                ${internals.librarian_molt.writer_kind}${writerStateLabel ? ` · ${writerStateLabel}` : ''}
              </span>
              <span
                className="kp-roster-sub kp-wrap-text"
                title=${`${pendingMoltLabel ? `대기 molt: ${pendingMoltLabel} · ` : ''}${internals.librarian_molt.pending_molt_categories.length > 0 ? `정리 대기: ${internals.librarian_molt.pending_molt_categories.join(', ')} · ` : ''}acts: ${internals.librarian_molt.available_acts.length > 0 ? internals.librarian_molt.available_acts.join(', ') : '없음'}`}
              >
                ${pendingMoltLabel ? `대기 molt: ${pendingMoltLabel} · ` : ''}${internals.librarian_molt.pending_molt_categories.length > 0 ? `molt 대상 ${internals.librarian_molt.pending_molt_categories.length}개 · ` : ''}acts: ${internals.librarian_molt.available_acts.length > 0 ? internals.librarian_molt.available_acts.join(', ') : '없음'}
              </span>
            </div>
          </section>
            </div>
          </details>
        `
      })()}

      <${KeeperReadNotice} label="메모리 사실" read=${factsRead} />
      ${facts && (facts.events_read_error || facts.events_unreadable_lines > 0) && html`
        <div className="ap-error sev-warn" role="alert">
          ${facts.events_read_error
            ? `메모리 이벤트 로그 읽기 오류 · ${facts.events_read_error}`
            : `메모리 이벤트 로그 해독 불가 줄 ${facts.events_unreadable_lines}건 감지`}
          ${facts.events_read_error && facts.events_unreadable_lines > 0
            ? ` (해독 불가 ${facts.events_unreadable_lines}줄)`
            : ''}
        </div>
      `}

      <!-- Category Distribution & Merge Velocity Timeline (Chart Brushing) -->
      ${categoryBuckets.length > 0 && (() => {
        const totalObserved = categoryBuckets.reduce((s, b) => s + b.observed, 0)
        const totalDerived = categoryBuckets.reduce((s, b) => s + b.derived, 0)
        const pendingMoltCount = categoryBuckets.filter((b) => b.pendingMolt).length
        const invalidationsCount = facts && facts.ordinary.state === 'present'
          ? facts.ordinary.support_invalidations.length
          : 0
        return html`
          <section className="kp-card mg-cat-dist" aria-label="카테고리 분포">
            <div className="kp-card-head">
              <h3>Category Distribution (${categoryBuckets.length})</h3>
              <div className="kp-pill-row">
                <span className="kp-pill" data-tone="ok">관측 ${totalObserved}</span>
                <span className="kp-pill" data-tone="info">유도 ${totalDerived}</span>
                ${pendingMoltCount > 0 && html`
                  <span className="kp-pill" data-tone="warn">정리 대기 ${pendingMoltCount}개 카테고리</span>
                `}
                ${invalidationsCount > 0 && html`
                  <span className="kp-pill" data-tone="bad">근거 상실 ${invalidationsCount}건</span>
                `}
                ${categoryFilter && html`
                  <button type="button" className="btn-ghost btn-compact" onClick=${() => setCategoryFilter(null)}>
                    필터 해제 (${categoryFilter})
                  </button>
                `}
              </div>
            </div>
            <div className="mg-cat-bar" role="img" aria-label="카테고리별 기억 비율 막대">
              ${categoryBuckets.map((b) => {
                const totalFacts = graphFacts.length || 1
                const pct = Math.max(4, Math.round((b.total / totalFacts) * 100))
                return html`
                  <div
                    key=${b.category}
                    className=${`mg-cat-bar-seg mg-cat-bar-seg--${b.tone}`}
                    style=${{ width: `${pct}%` }}
                    title=${`${b.category}: ${b.total}건 (관측 ${b.observed} · 유도 ${b.derived})${b.pendingMolt ? ' · 정리 대기' : ''}`}
                  />
                `
              })}
            </div>
            <div className="mg-cat-row" role="group" aria-label="카테고리 필터">
              ${categoryBuckets.map((b) => html`
                <button
                  key=${b.category}
                  type="button"
                  className=${`mg-cat-btn ${b.pendingMolt ? 'mg-cat-btn--molt' : ''}`}
                  aria-pressed=${categoryFilter === b.category}
                  onClick=${() => setCategoryFilter((cur) => cur === b.category ? null : b.category)}
                >
                  <span>${b.category}</span>
                  <span className="mg-seg-count">${b.total} (${b.observed}/${b.derived})${b.pendingMolt ? ' ⚠' : ''}</span>
                </button>
              `)}
            </div>
          </section>
        `
      })()}

      ${mergeVelocityData[0].length > 0 && html`
        <${UPlotChart}
          id=${`keeper-memory-merge-${keeperName}`}
          title="Librarian Merge & Consolidation Velocity"
          subtitle=${html`<span className="kp-roster-sub mono">events ${journal?.activity?.events.length ?? 0}건</span>`}
          data=${mergeVelocityData}
          series=${KEEPER_MERGE_VELOCITY_SERIES}
          height=${170}
          brushRange=${brushRange}
          onBrushRange=${setBrushRange}
          brushHint="드래그 범위 필터 · 핀치 확대 · 좌우 스와이프"
          emptyLabel="관측된 병합 활동 틱이 없습니다."
        />
      `}

      <!-- Ordinary Memory Facts (3-way discriminated) -->
      <section className="kp-card" aria-label="Ordinary Memory Facts">
        <div className="kp-card-head">
          <h3>Ordinary Facts</h3>
          ${recovery && html`<div role="status">${recoveryMessage(recovery)}</div>`}
          ${factsRead.received && eligiblePostcards.length > 0 && html`
            <button type="button" className="btn-ghost btn-compact" onClick=${() => {
              const choices = eligiblePostcards.length > 1
                ? eligiblePostcards.filter(f => f.memory_id !== ordinaryId) : eligiblePostcards
              const picked = choices[Math.floor(Math.random() * choices.length)]
              if (picked) postcardSelection.value = picked.memory_id
            }}>기억 하나 골라 보기</button>
          `}
          ${factsRead.received && facts?.ordinary.state === 'present' && html`
            <span className="kp-pill" data-tone="ok">
              rev ${facts.ordinary.revision} · ${facts.ordinary.facts.length}건
            </span>
          `}
        </div>
        ${facts && (facts.ordinary.state === 'absent'
            ? html`<div className="kp-empty" data-branch="absent">스냅샷 없음 (present: false)</div>`
            : facts.ordinary.state === 'read_error'
              ? html`<div className="ap-error" data-branch="read_error" role="alert">Ordinary 읽기 오류: ${facts.ordinary.read_error}</div>`
              : html`
                  <${DataTable}
                    data=${filteredOrdinary}
                    columns=${ordinaryColumns}
                    getRowId=${ordinaryFactKey}
                    initialSort=${{ id: 'last_seen', desc: true }}
                    selectedRowId=${retractId || null}
                    estimateRowHeight=${96}
                    maxHeight=${360}
                    className="kp-mem-facts"
                    emptyLabel="Ordinary fact 없음"
                    caption="Keeper Ordinary Memory Facts"
                  />
                  ${ordinaryCard && html`<${KeeperMemoryPostcards} key=${ordinaryCard.memory_id}
                    keeper=${keeperName} fact=${ordinaryCard} onClose=${closeOrdinary} onAccessLost=${onOrdinaryAccessLost} />`}
                  ${facts.ordinary.support_invalidations.length > 0 && html`
                    <div className="ap-error sev-warn">
                      근거를 잃은 기억 ${facts.ordinary.support_invalidations.length}건
                    </div>
                  `}
                `)}
      </section>

      ${!recovery && factsRead.received && ordinaryId && !ordinaryCard && facts?.ordinary.state !== 'read_error' && html`
        <p role="status">이 엽서에 연결된 기억을 현재 목록에서 찾을 수 없습니다.</p>
      `}

      <!-- Source-Bound Memory Facts (3-way discriminated) -->
      <section className="kp-card" aria-label="Source-Bound Memory Facts">
        <div className="kp-card-head">
          <h3>Source-Bound Facts</h3>
          ${factsRead.received && sourceBound?.state === 'present' && html`
            <span className="kp-pill" data-tone="info">
              rev ${sourceBound.revision} · ${sourceBound.facts.length} facts
            </span>
          `}
        </div>
        ${sourceBound && (sourceBound.state === 'absent'
            ? html`<div className="kp-empty" data-branch="absent">Source-bound 스냅샷 없음 (present: false)</div>`
            : sourceBound.state === 'read_error'
              ? html`<div className="ap-error" data-branch="read_error" role="alert">Source-bound 읽기 오류: ${sourceBound.read_error}</div>`
              : html`
                  <${DataTable}
                    data=${filteredSourceBound}
                    columns=${sourceBoundColumns}
                    getRowId=${sourceBoundFactKey}
                    initialSort=${{ id: 'first_seen', desc: true }}
                    maxHeight=${220}
                    className="kp-mem-facts"
                    emptyLabel="Source-bound fact 없음"
                    caption="Keeper Source-Bound Memory Facts"
                  />
                  ${sourceBound.invalidations.length > 0 && html`
                    <div className="ap-error sev-warn">
                      파일이 달라져 쓰지 않는 기억: ${sourceBound.invalidations.map((i) => `${i.source_path} (${i.reason})`).join(', ')}
                    </div>
                  `}
                `)}
      </section>

      <!-- Personal facts of each Discord account, read only when opened -->
      <${KeeperPersonalMemory} key=${postcardId ?? ''} keeperName=${keeperName} postcardSelection=${postcardSelection}
        ownership=${props.ownership} initialPostcardId=${personalLink} onRetracted=${loadAll} />

      <!-- Memory Recovery (memory/act) & Retraction Cleanup (memory/retractions) -->
      <details
        className="ap-disclosure"
        data-testid="memory-tools-disclosure"
        open=${toolsOpen}
        onToggle=${(e: SyntheticEvent) => setToolsOpen((e.currentTarget as HTMLDetailsElement).open)}
      >
        <summary className="ap-disclosure-trigger">
          <span>메모리 복구 · 철회 도구</span>
        </summary>
        <div className="ap-disclosure-body">
          <div className="kp-grid-2">
            <section className="kp-card" aria-label="Librarian 메모리 복구">
              <div className="kp-card-head">
                <h3>Librarian 메모리 복구</h3>
              </div>
              <select
                className="kp-input"
                aria-label="메모리 복구 작업 선택"
                value=${actKind}
                onChange=${(e: SyntheticEvent) => setActKind((e.currentTarget as HTMLSelectElement).value as typeof actKind)}
              >
                <option value="resume">resume</option>
                <option value="adopt">adopt</option>
                <option value="restart_reading">restart_reading</option>
                <option value="skip_line">skip_line</option>
                <option value="skip_item">skip_item</option>
              </select>
              ${(actKind === 'adopt' || actKind === 'restart_reading' || actKind === 'skip_item') && html`
                <input
                  type="text"
                  className="kp-input"
                  placeholder=${actKind === 'adopt' ? 'observed digest sha256' : 'turn_log id'}
                  value=${actObserved}
                  onInput=${(e: SyntheticEvent) => setActObserved((e.currentTarget as HTMLInputElement).value)}
                />
              `}
              ${(actKind === 'skip_line' || actKind === 'skip_item') && html`
                <input
                  type="number"
                  className="kp-input"
                  placeholder="offset / line"
                  value=${actOffset}
                  onInput=${(e: SyntheticEvent) => setActOffset((e.currentTarget as HTMLInputElement).value)}
                />
              `}
              ${actKind === 'skip_item' && html`
                <input type="text" className="kp-input" placeholder="store (head_item일 때)" aria-label="store" value=${actStore} onInput=${(e: SyntheticEvent) => setActStore((e.currentTarget as HTMLInputElement).value)} />
                ${(actStore.trim() || actAt.trim()) && html`<input type="number" min="0" className="kp-input" placeholder="항목 인덱스" aria-label="항목 인덱스" value=${actAt} onInput=${(e: SyntheticEvent) => setActAt((e.currentTarget as HTMLInputElement).value)} />`}
              `}
              <button
                type="button"
                className="btn-primary"
                disabled=${actFeedback?.kind === 'pending'}
                onClick=${() => void handleRunAct()}
              >
                ${actFeedback?.kind === 'pending' ? html`<${InlineSpinner} size="xs" /> 복구 적용 중…` : '메모리 복구 적용'}
              </button>
              <${MemoryActionNotice} state=${actFeedback} pending="메모리 복구 적용 중…" />
            </section>

            <section className="kp-card" aria-label="Memory Retraction Cleanup">
              <div className="kp-card-head">
                <h3>Fact Retraction Cleanup</h3>
              </div>
              ${recoveryNotice}
              <${TargetLockedAction}
                target=${{
                  workspaceId: activeWorkspaceId.value,
                  keeper: keeperName,
                  requestId: `memory-retract:${keeperName}`,
                  revision,
                }}
              >
                <input
                  type="text"
                  className="kp-input"
                  placeholder="memory_id"
                  aria-label="철회할 memory_id"
                  disabled=${!!recovery}
                  value=${retractId}
                  onInput=${(e: SyntheticEvent) => setRetractId((e.currentTarget as HTMLInputElement).value)}
                />
                <input
                  type="text"
                  className="kp-input"
                  placeholder="철회 사유 (필수)"
                  aria-label="철회 사유"
                  disabled=${!!recovery}
                  value=${retractReason}
                  onInput=${(e: SyntheticEvent) => setRetractReason((e.currentTarget as HTMLInputElement).value)}
                />
                <button
                  type="button"
                  className="kp-btn-danger"
                  disabled=${!!recovery || retracting || retractFeedback?.kind === 'pending'}
                  onClick=${() => void handleRetract()}
                >
                  ${retractFeedback?.kind === 'pending'
                    ? html`<${InlineSpinner} size="xs" /> 철회 요청 중…`
                    : 'Fact 철회'}
                </button>
              <//>
              <${MemoryActionNotice} state=${retractFeedback} pending="메모리 철회 요청 중…" />
            </section>
          </div>
        </div>
      </details>

      <!-- Memory Journal & Activity -->
      <${KeeperReadNotice} label="메모리 저널" read=${journalRead} />
      <details
        className="ap-disclosure"
        data-testid="keeper-memory-journal-disclosure"
        open=${((journal && journal.undecodable_lines > 0) || Boolean(journalRead.error)) || undefined}
      >
        <summary className="ap-disclosure-trigger">
          <span>
            Memory Journal 및 활동 로그 (${journalRead.received ? journal?.returned ?? '—' : '—'})
            ${journal && journal.undecodable_lines > 0 && html`
              <span className="kp-pill" data-tone="warn">⚠ undecodable ${journal.undecodable_lines}</span>
            `}
          </span>
        </summary>
        <div className="ap-disclosure-body">
      <section className="kp-card" aria-label="Memory Journal 및 활동 로그">
        <div className="kp-card-head">
          <h3>Memory Journal (${journalRead.received ? journal?.returned ?? '—' : '—'})</h3>
          ${journal && journal.undecodable_lines > 0 && html`
            <span className="kp-pill" data-tone="warn">
              ⚠ undecodable ${journal.undecodable_lines}
            </span>
          `}
        </div>
        ${journalRead.received && journal?.entries.length === 0 && html`<div className="kp-empty">메모리 저널 기록 없음</div>`}
        ${journal && journal.entries.length > 0 && html`
              ${journal.entries.length > 12 && html`
                <div className="kp-card-head">
                  <span className="kp-roster-sub">
                    ${showAllJournal
                      ? `전체 ${journal.entries.length}건 표시`
                      : `상위 12건 표시 (전체 ${journal.entries.length}건)`}
                  </span>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => setShowAllJournal((v) => !v)}
                  >
                    ${showAllJournal ? '12건만 보기' : `전체 ${journal.entries.length}건 보기`}
                  </button>
                </div>
              `}
              <div className="kp-grid-2">
                ${(showAllJournal ? journal.entries : journal.entries.slice(0, 12)).map((entry, idx) => html`
                  <div key=${entry.structural_id || idx} className="kp-kv-box">
                    <div className="kp-card-head">
                      <span className="kp-roster-name">
                        ${entry.ok ? `rev ${entry.revision} · ${entry.source_kind}` : '저널 오류'}
                      </span>
                      <span className="kp-pill" data-tone=${entry.ok ? 'ok' : 'bad'}>
                        ${entry.ok ? `+${entry.added} / -${entry.removed}` : 'error'}
                      </span>
                    </div>
                    <span
                      className=${entry.ok ? 'kp-roster-sub' : 'kp-roster-sub kp-wrap-text'}
                      title=${entry.ok ? `retained ${entry.retained} · invalidated ${entry.invalidated}` : entry.error}
                    >
                      ${entry.ok ? `retained ${entry.retained} · invalidated ${entry.invalidated}` : entry.error}
                    </span>
                  </div>
                `)}
              </div>
            `}
        ${visibleActivityEvents.length > 0 && html`
          <div>
            <div className="kp-card-head">
              <span className="kp-kv-k">
                Merge & Evolution Activity (${showAllActivity ? visibleActivityEvents.length : Math.min(8, visibleActivityEvents.length)} / ${visibleActivityEvents.length})
              </span>
              ${visibleActivityEvents.length > 8 && html`
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setShowAllActivity((v) => !v)}
                >
                  ${showAllActivity ? '접기' : '전체 보기'}
                </button>
              `}
            </div>
            <div className="kp-grid-2" data-testid="keeper-activity-cards">
              ${(showAllActivity ? visibleActivityEvents : visibleActivityEvents.slice(0, 8)).map((ev, i) => {
                const tone = toneForActivityKind(ev.kind)
                const pillTone = tone === 'err' ? 'bad' : tone === 'warn' || tone === 'brass' ? 'warn' : tone === 'ok' ? 'ok' : 'info'
                return html`
                  <div key=${ev.identity || i} className="kp-kv-box">
                    <div className="kp-card-head">
                      <span className="kp-pill" data-tone=${pillTone}>${labelForActivityKind(ev.kind)}</span>
                      <span className="kp-roster-sub mono">r${ev.revision} · ${ev.before.length} → ${ev.kind === 'relation_unavailable' ? '?' : ev.after.length}</span>
                    </div>
                    ${ev.reason && html`<span className="kp-roster-sub kp-wrap-text">${ev.reason}</span>`}
                    ${ev.after[0]?.claim && html`
                      <span className="kp-mem-clip" title=${ev.after[0].claim}>${ev.after[0].claim}</span>
                    `}
                  </div>
                `
              })}
            </div>
          </div>
        `}
      </section>
        </div>
      </details>
      `}
      ${correcting && html`<${KeeperMemoryCorrection} key=${correcting.memory_id} keeper=${keeperName}
        fact=${correcting} facts=${facts?.ordinary.state === 'present' ? facts.ordinary.facts : []}
        onChanged=${() => { if (mounted.current) void loadAll() }} onClose=${() => setCorrecting(null)} />`}
    </div>
  `
}
