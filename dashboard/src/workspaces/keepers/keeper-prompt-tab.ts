/**
 * Keeper → Prompt Time-Machine: multi-turn assembled prompt & context history,
 * per-turn Context Window & Prompt Cache breakdown, structural/line-level
 * cross-turn Diff viewer, and per-turn Provider Input inspection.
 *
 * - `GET /prompt-captures?limit=60` lists captured turns newest-first without
 *   opening content blobs; adjacent SHA-256 block digests drive instant
 *   timeline delta badges (`+a / -r / ~c`).
 * - `GET /prompt-capture?turn_ref=` hydrates one exact turn's blocks, issued
 *   system prompt, partition receipt, and assembled extra context.
 * - `GET /prompt-diff?from=&to=` computes structural + Hirschberg line-level
 *   hunks between any two captured turns without opening unchanged blobs.
 * - `GET /turn-records?limit=60` enriches
 *   each turn with context-window occupancy, measured cache reads over inclusive input,
 *   latency, and digest fallback for turns predating prompt capture.
 * - `GET /provider-input?turn_ref=` + `/provider-input/part` inspect the
 *   selected turn's last provider request on demand.
 */

import { BLOCK_NAMES, MEMORY_BLOCK_IDS } from './keeper-prompt-blocks'
import './keeper-prompt-tab.css'
import { KEEPER_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { ROUTE } from '../../routes/paths'
import {
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
  type Observed,
} from '../../core'
import { useFollowedReads } from '../../core/followed-reads'
import { noticeNamesFor } from '../../core/observer-notice'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { USAGE_SCOPE_LABELS } from '../../components/common/turn-usage-scope'
import { turnContextWindow } from '../../lib/turn-context-window'
import { canAccessKeeperChat, canAccessKeeperPrivateContent, isOperatorKeeper, isPersonKeeper } from './keeper-access'
import type { KeeperOwnership } from './types'
import type { ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { contextSeverityTone } from '../../api/keeper-diagnostics'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import {
  PROMPT_BLOCK_IDS,
  type PromptBlockId,
  type TurnRecordRow,
  type TurnRecordsResponse,
} from '../../api/dashboard-turn-records'
import { formatSharePercent } from '../../lib/format-metrics'
import { TurnCachePanel } from './turn-cache-panel'
import { checkedPromptRecord, checkedReading, rememberCacheCheck, type CacheChecks } from './prompt-cache-checks'
import {
  describeCachePoint, preparationUsage, TURN_RECORD_ORIGIN, type RecordLink,
} from './prompt-cache-reading'
import {
  keeperTurnRecordsCacheKey,
  turnCacheHitPromptBadgeTone,
} from './turn-cache-hit'
import {
  fetchKeeperPromptCaptureApi,
  fetchKeeperPromptCapturesApi,
  fetchKeeperPromptDiffApi,
  fetchKeeperProviderInputApi,
  fetchKeeperProviderInputPartApi,
  fetchKeeperTurnRecordsApi,
} from './keeper-prompt-api'
import {
  compareIndexEntries,
  matchesCapture,
  providerPreparation,
  movedBlock,
  type BlockChangeBadge,
  type BlockDestination,
  type BlockDiff,
  type CarrierDiff,
  type DiffHunk,
  type IndexDiffSummary,
  type PromptCapture,
  type PromptCaptureIndexEntry,
  type PromptCaptureIndexPage,
  type PromptDiff,
} from './prompt-capture-wire'

const BLOCK_TONE_COUNT = 5

function CurrentConstitution() {
  return html`<p className="kpt-note">
    <a href=${`#${ROUTE.knowledgeConstitution}`} target="_blank" rel="noopener">현재 세계 헌법 펼치기 ↗</a>
    이 턴 이후에 바뀐 조항이 있을 수 있습니다.
  </p>`
}

function blockToneIndex(id: PromptBlockId): number {
  return PROMPT_BLOCK_IDS.indexOf(id) % BLOCK_TONE_COUNT
}

type View = 'blocks' | 'diff' | 'system' | 'assembled' | 'provider'
type BlockFilter = 'all' | 'memory' | 'system' | 'extra' | 'unverified' | 'changed'

const VIEWS: readonly (readonly [View, string])[] = [
  ['blocks', '블록'],
  ['diff', '턴 비교 Diff'],
  ['system', 'System prompt'],
  ['assembled', '추가 맥락'],
  ['provider', 'Provider 요청'],
]

const DESTINATION_LABELS: Readonly<Record<BlockDestination, string>> = {
  system_prompt: 'System prompt',
  extra_context: '추가 맥락',
  unverified: '위치 미확인',
}

const CHANGE_STATUS_LABELS: Readonly<Record<BlockChangeBadge, string>> = {
  added: '추가됨',
  removed: '제거됨',
  changed: '변경됨',
  unchanged: '동일',
}

type PartText =
  | { readonly kind: 'loading' }
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'failed'; readonly why: string }

interface TurnDiffCounts {
  readonly added: number
  readonly removed: number
  readonly changed: number
  readonly reordered: boolean
}

interface TimelineTurn {
  readonly turnRef: string
  readonly traceId: string
  readonly absoluteTurn: number
  readonly ts: number
  readonly indexEntry: PromptCaptureIndexEntry | null
  readonly turnRow: TurnRecordRow | null
  readonly recordLink: RecordLink
  readonly recordsAvailable: boolean
  readonly cacheChecks: CacheChecks
  readonly prevCapturedRef: string | null
  readonly turnDiffCounts: TurnDiffCounts | null
}

const LIMIT_STEPS = [60, 180, 500] as const
type TurnLimit = (typeof LIMIT_STEPS)[number]

const HISTORY_READS = ['keeper_prompts'] as const
const HISTORY_TOPICS = noticeNamesFor(HISTORY_READS)
type PromptReadReason = 'mount' | 'manual' | 'sse'

function retryableDetail(key: string, detail: Observed<unknown>) {
  return detail.kind === 'failed' && detail.retryable && !resourceCache.accessDenied(key)
}

const indexKey = (keeper: string, limit: number) => `keeper:${keeper}:prompt-captures:${limit}`
const turnRecordsKey = (keeper: string, limit: number) => keeperTurnRecordsCacheKey(keeper, limit)
// A retry can replace the first-round capture without changing the turn.
const captureVersion = (entry: PromptCaptureIndexEntry | null) =>
  entry === null ? '' : `${entry.turn_ref}@${entry.capture_id ?? entry.captured_at}`
const captureKey = (keeper: string, entry: PromptCaptureIndexEntry | null) =>
  `keeper:${keeper}:prompt-capture:${captureVersion(entry)}`
const diffKey = (keeper: string, from: PromptCaptureIndexEntry | null, to: PromptCaptureIndexEntry | null) =>
  `keeper:${keeper}:prompt-diff:${captureVersion(from)}->${captureVersion(to)}`
// The final provider request can replace the one visible during execution,
// and another attempt can prepare the very same turn again.
function providerKey(keeper: string, turn: TimelineTurn | null) {
  if (!turn) return `keeper:${keeper}:provider-input`
  const record = turn.turnRow?.record
  const version = record
    ? `record:${record.ts}:${record.prompt_capture_id === null ? 'unsaved' : record.prompt_capture_id ?? 'legacy'}`
    : `prepared:${turn.ts}`
  return `keeper:${keeper}:provider-input:${turn.turnRef}@${version}:${captureVersion(turn.indexEntry)}`
}

function loadIndex(keeper: string, limit: number, reason: PromptReadReason) {
  return resourceCache.fetch<PromptCaptureIndexPage>(
    indexKey(keeper, limit),
    (signal) => fetchKeeperPromptCapturesApi(keeper, limit, signal),
    { ttlMs: 30_000, topics: HISTORY_TOPICS, reason },
  )
}

function loadTurnRecords(keeper: string, limit: number, reason: PromptReadReason) {
  return resourceCache.fetch<TurnRecordsResponse>(
    turnRecordsKey(keeper, limit),
    (signal) => fetchKeeperTurnRecordsApi(keeper, limit, signal),
    { ttlMs: 30_000, topics: HISTORY_TOPICS, reason },
  )
}

function loadCapture(keeper: string, entry: PromptCaptureIndexEntry, reason: PromptReadReason) {
  return resourceCache.fetch<PromptCapture>(
    captureKey(keeper, entry),
    (signal) => fetchKeeperPromptCaptureApi(keeper, entry.turn_ref, signal),
    { ttlMs: 60_000, topics: ['keeper-prompt'], reason },
  )
}

function loadDiff(keeper: string, from: PromptCaptureIndexEntry, to: PromptCaptureIndexEntry, reason: PromptReadReason) {
  return resourceCache.fetch<PromptDiff>(
    diffKey(keeper, from, to),
    (signal) => fetchKeeperPromptDiffApi(keeper, from.turn_ref, to.turn_ref, signal),
    { ttlMs: 60_000, topics: ['keeper-prompt'], reason },
  )
}

function loadProviderInput(keeper: string, turn: TimelineTurn, reason: PromptReadReason) {
  return resourceCache.fetch<ProviderInputSnapshot>(
    providerKey(keeper, turn),
    (signal) => fetchKeeperProviderInputApi(keeper, turn.turnRef, signal),
    { ttlMs: 30_000, topics: ['keeper-prompt'], reason },
  )
}

function buildTimeline(
  indexEntries: readonly PromptCaptureIndexEntry[],
  records: TurnRecordsResponse | null,
  cacheChecks: CacheChecks,
): readonly TimelineTurn[] {
  const byRef = new Map<string, { indexEntry: PromptCaptureIndexEntry | null; rows: TurnRecordRow[] }>()
  for (const entry of indexEntries) {
    byRef.set(entry.turn_ref, { indexEntry: entry, rows: [] })
  }
  for (const row of records?.entries ?? []) {
    const existing = byRef.get(row.record.turn_ref)
    if (existing) existing.rows.push(row)
    else byRef.set(row.record.turn_ref, { indexEntry: null, rows: [row] })
  }
  const ordered = [...byRef.entries()]
    .map(([turnRef, { indexEntry, rows }]) => {
      const { row: turnRow, link: recordLink } = checkedPromptRecord(indexEntry, rows, cacheChecks)
      const identity = indexEntry ?? turnRow?.record ?? rows[rows.length - 1]!.record
      const traceId = identity.trace_id
      const absoluteTurn = identity.absolute_turn
      const ts = indexEntry?.captured_at ?? (turnRow ?? rows[rows.length - 1]!).record.ts
      return { turnRef, traceId, absoluteTurn, ts, indexEntry, turnRow, recordLink }
    })
    .sort((a, b) => (a.ts !== b.ts ? a.ts - b.ts : a.absoluteTurn - b.absoluteTurn))

  // A Keeper can reset its turn counter. Each trace has its own predecessor.
  const prior = new Map<string, PromptCaptureIndexEntry>()
  return ordered.map((item) => {
    const prevCaptured = item.indexEntry ? prior.get(item.traceId) ?? null : null
    if (item.indexEntry) prior.set(item.traceId, item.indexEntry)
    const indexDelta =
      item.indexEntry !== null && prevCaptured !== null
        ? compareIndexEntries(prevCaptured, item.indexEntry)
        : null
    const recordDiff = item.turnRow?.diff_vs_prev ?? null
    const turnDiffCounts: TurnDiffCounts | null =
      indexDelta !== null
        ? {
            added: indexDelta.added, removed: indexDelta.removed, changed: indexDelta.changed,
            reordered: indexDelta.added + indexDelta.removed + indexDelta.changed === 0
              && indexDelta.leading.after !== null,
          }
        : item.indexEntry === null && recordDiff !== null
          ? {
              added: recordDiff.added.length,
              removed: recordDiff.removed.length,
              changed: recordDiff.changed.length,
              reordered: false,
            }
          : null
    return {
      ...item,
      recordsAvailable: records !== null,
      cacheChecks,
      prevCapturedRef: prevCaptured?.turn_ref ?? null,
      turnDiffCounts,
    }
  }).reverse()
}

// The active body is observed by the tab. Reuse it even after switching
// turns, without opening any body that the operator has not requested.
function timelineUsage(keeper: string, turn: TimelineTurn) {
  const record = turn.turnRow?.record ?? null
  const index = turn.indexEntry
  if (!turn.recordsAvailable || !index) return preparationUsage(record, turn.recordLink, undefined)
  const result = resourceCache.peek<PromptCapture>(captureKey(keeper, index))
  const body = result?.kind === 'value' ? result.data : null
  return preparationUsage(record, turn.recordLink, checkedReading(index, body, turn.turnRef, turn.cacheChecks))
}

function formatShortTime(tsSec: number): string {
  if (!Number.isFinite(tsSec) || tsSec <= 0) return '—'
  return new Date(tsSec * 1000).toLocaleTimeString('ko-KR', { hour12: false, hour: '2-digit', minute: '2-digit', second: '2-digit' })
}

function formatBytes(n: number): string {
  return `${n.toLocaleString('en-US')} bytes`
}

function formatSignedBytes(delta: number): string {
  return `${delta > 0 ? '+' : ''}${delta.toLocaleString('en-US')} B`
}

function sizeChange(delta: number): string {
  return delta === 0 ? '크기 동일' : `크기 ${formatSignedBytes(delta)}`
}

function blockChange(status: Exclude<BlockChangeBadge, 'unchanged'>, delta: number): string {
  const size = status === 'changed' ? `· ${sizeChange(delta)}` : formatSignedBytes(delta)
  return `${CHANGE_STATUS_LABELS[status]} ${size}`
}

function providerSummary(obs: Observed<ProviderInputSnapshot>): string {
  switch (obs.kind) {
    case 'value': {
      const count = (kind: ProviderInputPart['kind']) => obs.data.parts.filter((p) => p.kind === kind).length
      const scope = obs.data.promptCaptureId === undefined ? '턴 기준 · ' : ''
      return `${scope}${obs.data.wire.provider}/${obs.data.wire.model} · system ${count('system_prompt')} · message ${count('message')} · tool ${count('tool_schema')} · ${obs.data.wire.bodyBytes.toLocaleString('en-US')} bytes`
    }
    case 'loading':
      return '불러오는 중…'
    case 'absent':
    case 'unreported':
      return obs.reason ?? '이 턴의 요청 기록이 없습니다'
    case 'failed':
      return '읽지 못했습니다'
  }
}

function TurnTimeline({
  turns,
  selectedTurnRef,
  following,
  keeper,
  compareBaseRef,
  compareBaseMode,
  missingBase,
  capturedTurns,
  indexStatus,
  nextLimit,
  loadingMore,
  onLoadMore,
  onSelectTurn,
  onChangeCompareBase,
}: {
  readonly turns: readonly TimelineTurn[]
  readonly selectedTurnRef: string | null
  readonly following: boolean
  readonly keeper: string
  readonly compareBaseRef: string | null
  readonly compareBaseMode: 'auto' | string
  readonly missingBase: boolean
  readonly capturedTurns: readonly TimelineTurn[]
  readonly indexStatus: Observed<PromptCaptureIndexPage>['kind']
  readonly nextLimit: TurnLimit | null
  readonly loadingMore: boolean
  readonly onLoadMore: () => void
  readonly onSelectTurn: (turnRef: string | null) => void
  readonly onChangeCompareBase: (mode: 'auto' | string) => void
}) {
  const timelineRef = useRef<HTMLDivElement>(null)
  const newest = turns[0]?.turnRef
  // Keep the selected chip in sight when a turn is inserted to its left.
  // A notice must not scroll the page away from the text being inspected.
  useLayoutEffect(() => {
    const list = timelineRef.current
    const selected = list?.querySelector<HTMLElement>('[aria-selected="true"]')
    if (!list || !selected) return
    const viewport = list.getBoundingClientRect()
    const item = selected.getBoundingClientRect()
    // WebKit scrolls by whole pixels and drops the rest of the distance.
    if (item.left < viewport.left) list.scrollLeft += Math.floor(item.left - viewport.left)
    else if (item.right > viewport.right) list.scrollLeft += Math.ceil(item.right - viewport.right)
  }, [newest, selectedTurnRef, following])
  const known = indexStatus === 'value' || indexStatus === 'absent'
  const count = known ? `${capturedTurns.length}건` : indexStatus === 'loading' ? '확인 중' : '미상'
  const handleKeyDown = (e: ReactKeyboardEvent) => {
    if (!isUnmodifiedKeyDown(e) || turns.length === 0) return
    const idx = turns.findIndex((t) => t.turnRef === selectedTurnRef)
    let nextIdx: number | null = null
    if (e.key === 'ArrowLeft') nextIdx = Math.max(0, idx - 1)
    else if (e.key === 'ArrowRight') nextIdx = Math.min(turns.length - 1, idx + 1)
    else if (e.key === 'Home') nextIdx = 0
    else if (e.key === 'End') nextIdx = turns.length - 1
    if (nextIdx !== null && nextIdx !== idx) {
      e.preventDefault()
      onSelectTurn(turns[nextIdx]!.turnRef)
    }
  }

  return html`
    <div className="kpt-timeline-section">
      <div className="kpt-timeline-bar">
        <span className="kpt-timeline-title">
          턴 타임라인 (${turns.length}턴 · 캡처 ${count})
          <span className="kpt-note-muted">← 최신 · 이전 턴 →</span>
        </span>
        <div className="kpt-compare-controls">
          <label className="kpt-follow">
            <input type="checkbox" checked=${following} data-testid="keeper-prompt-follow"
              onChange=${(e: SyntheticEvent<HTMLInputElement>) => onSelectTurn(e.currentTarget.checked ? null : selectedTurnRef)} />
            최신 턴 따라가기
          </label>
          ${(loadingMore || nextLimit !== null) && html`
            <button
              type="button"
              className="btn-ghost btn-sm"
              data-testid="keeper-prompt-load-more"
              disabled=${loadingMore}
              onClick=${onLoadMore}
            >
              ${loadingMore ? '이전 턴 불러오는 중…' : `이전 턴 더 보기 (${nextLimit}턴)`}
            </button>
          `}
          ${(capturedTurns.length >= 2 || compareBaseMode !== 'auto') && html`
            <label className="kpt-compare-controls">
              <span>비교 기준:</span>
              <select
                className="kpt-compare-select"
                data-testid="keeper-prompt-compare-select"
                aria-label="비교 기준 턴"
                value=${compareBaseMode}
                onChange=${(e: SyntheticEvent) => onChangeCompareBase((e.currentTarget as HTMLSelectElement).value)}
              >
                <option value="auto">자동 (같은 트레이스의 직전 캡처)</option>
                ${missingBase && html`<option disabled value=${compareBaseMode}>선택한 기준 턴이 목록에 없습니다</option>`}
                ${capturedTurns
                  .filter((t) => t.turnRef !== selectedTurnRef)
                  .map((t) => html`
                    <option key=${t.turnRef} value=${t.turnRef}>
                      #${t.absoluteTurn} · ${formatShortTime(t.ts)} (${t.indexEntry!.block_count}블록)
                    </option>
                  `)}
              </select>
            </label>
          `}
        </div>
      </div>
      <div
        ref=${timelineRef}
        className="kpt-timeline"
        role="listbox"
        tabIndex="0"
        aria-label="턴 히스토리 타임라인"
        data-testid="keeper-prompt-timeline"
        onKeyDown=${handleKeyDown}
      >
        ${turns.map((t) => {
          const isSelected = t.turnRef === selectedTurnRef
          const isBase = t.turnRef === compareBaseRef && !isSelected
          const cache = timelineUsage(keeper, t)
          const { record } = cache
          const fill = record ? turnContextWindow(record).percent : null
          const cacheHit = cache.range === 'session' ? null : cache.main
          const latency = record?.request_latency_ms
          const delta = t.turnDiffCounts
          const hasChanges = delta !== null && (delta.added > 0 || delta.removed > 0 || delta.changed > 0 || delta.reordered)
          return html`
            <button
              key=${t.turnRef}
              type="button"
              role="option"
              aria-selected=${isSelected ? 'true' : 'false'}
              data-testid="keeper-prompt-turn-chip"
              data-turn-ref=${t.turnRef}
              className=${`kpt-turn-option ${isSelected ? 'is-selected' : ''} ${isBase ? 'is-base' : ''} ${t.indexEntry === null ? 'is-uncaptured' : ''}`}
              onClick=${() => onSelectTurn(t.turnRef)}
            >
              <div className="kpt-turn-option-top">
                <span className="kpt-turn-num">#${t.absoluteTurn}</span>
                <span className="kpt-turn-time">${formatShortTime(t.ts)}</span>
              </div>
              <div className="kpt-turn-meta">
                ${fill !== null && html`<span className="kpt-badge" data-tone="info">Ctx ${formatSharePercent(fill)}</span>`}
                ${cache.range === 'unmatched' && html`
                  <span className="kpt-badge" data-tone="unchanged" title=${cache.note}>Cache 준비본 미확인</span>
                `}
                ${cache.range === 'conflict' && html`
                  <span className="kpt-badge" data-tone="unchanged" title=${cache.note}>Cache 집계 불일치</span>
                `}
                ${cache.range === 'session' && html`
                  <span className="kpt-badge" data-tone="unchanged" title=${cache.note}>Cache 턴 범위 미확인</span>
                `}
                ${cacheHit !== null && html`
                  <data
                    className="kpt-badge"
                    data-testid="keeper-prompt-turn-cache-hit"
                    value=${cacheHit.hitPct}
                    data-tone=${turnCacheHitPromptBadgeTone(cacheHit.hitPct)}
                    title=${describeCachePoint(cacheHit)}
                  >
                    Cache ${formatSharePercent(cacheHit.hitPct)} · ${cacheHit.label}
                  </data>
                `}
                ${latency !== undefined && html`<span>${Math.round(latency)}ms</span>`}
                ${record && t.recordLink === 'turn' && html`
                  <span className="kpt-badge" data-tone="unchanged" title=${TURN_RECORD_ORIGIN}>턴 기준</span>
                `}
                ${known && t.indexEntry === null && html`<span className="kpt-badge" data-tone="unchanged">목록에 캡처 없음</span>`}
              </div>
              <div className="kpt-turn-meta">
                ${cache.first && html`
                  <span className="kpt-badge" title=${describeCachePoint(cache.first)}>
                    첫 실측 ${formatSharePercent(cache.first.hitPct)}
                  </span>
                `}
                ${isBase && html`<span className="kpt-badge" data-tone="info">비교 기준</span>`}
                ${delta !== null && (hasChanges
                  ? html`
                      ${delta.added > 0 && html`<span className="kpt-badge" data-tone="added">+${delta.added}</span>`}
                      ${delta.removed > 0 && html`<span className="kpt-badge" data-tone="removed">-${delta.removed}</span>`}
                      ${delta.changed > 0 && html`<span className="kpt-badge" data-tone="changed">~${delta.changed}</span>`}
                      ${delta.reordered && html`<span className="kpt-badge" data-tone="changed">순서 변경</span>`}
                    `
                  : html`<span className="kpt-badge" data-tone="unchanged">동일</span>`)}
              </div>
            </button>
          `
        })}
      </div>
    </div>
  `
}

function AssemblyComparison({ leading }: { readonly leading: IndexDiffSummary['leading'] }) {
  const { before, after, count, bytes } = leading
  const label = (block: typeof before) => block ? BLOCK_NAMES[block.id].label : '끝'
  return html`
    <div className="kpt-client-reading" data-testid="keeper-prompt-leading-blocks">
      <div className="kpt-ctx-sub">
        <strong>앞에서부터 같은 블록</strong>
        <span>${count}개 · 본문 ${bytes.toLocaleString('ko-KR')} B</span>
      </div>
      ${(before || after) && html`
        <div className="kpt-ctx-sub">
          <span>첫 차이 · ${before?.id === after?.id
            ? label(after)
            : `${label(before)} → ${label(after)}`}</span>
        </div>
      `}
      <span className="kpt-note-muted">조립 순서 기준입니다. 블록별 캐시 적중 여부는 알 수 없습니다.</span>
    </div>
  `
}

function TurnContextStrip({ turn, keeper, comparison }: {
  readonly turn: TimelineTurn
  readonly keeper: string
  readonly comparison: IndexDiffSummary | null
}) {
  const cache = timelineUsage(keeper, turn)
  const { record } = cache
  const ctx = record ? turnContextWindow(record) : null
  // The index describes the first-round assembly even while its body loads.
  // A final tool round can legitimately have a different set of blocks.
  const memoryBlocks = (turn.indexEntry?.blocks
    ?? record?.blocks.map(b => ({ id: b.block, bytes: b.bytes }))
    ?? []).filter(b => MEMORY_BLOCK_IDS.has(b.id))
  const memoryBytes = memoryBlocks.reduce((sum, b) => sum + b.bytes, 0)
  const fillPct = ctx?.percent ?? null
  const fillTone = contextSeverityTone(fillPct)

  return html`
    <div className="kpt-ctx-strip" data-testid="keeper-prompt-context-strip">
      ${record !== null && html`
        <div className="kpt-ctx-box">
          <div className="kpt-ctx-head">
            <span>Context Window</span>
            <span>${fillPct !== null ? formatSharePercent(fillPct) : '미상'}</span>
          </div>
          ${fillPct !== null && html`
            <div className="kpt-meter" role="progressbar" aria-label="컨텍스트 윈도우 사용률" aria-valuenow=${fillPct} aria-valuetext=${formatSharePercent(fillPct)} aria-valuemin="0" aria-valuemax="100">
              <div className="kpt-meter-fill" data-level=${fillTone} style=${{ width: `${Math.min(100, Math.max(0, fillPct))}%` }} />
            </div>
          `}
          <div className="kpt-ctx-sub">
            ${record.usage_scope === 'per_request'
              ? html`<span>${record.input_provenance === 'context_estimate' ? '추정' : record.input_provenance === 'agent_held_context' ? '세션 보유' : '입력'} ${record.input_tokens?.toLocaleString('en-US') ?? '미상'} / ${ctx?.window?.toLocaleString('en-US') ?? '미상'} tok</span>`
              : html`<span>${USAGE_SCOPE_LABELS[record.usage_scope]} · 점유율 미상</span>`}
            <span>출력 ${record.output_tokens?.toLocaleString('en-US') ?? '미상'} tok</span>
            ${record.request_latency_ms !== undefined && html`<span>지연 ${Math.round(record.request_latency_ms)}ms</span>`}
            ${turn.recordLink === 'turn' && html`<span data-testid="keeper-record-origin">${TURN_RECORD_ORIGIN}</span>`}
            ${record.selected_model && html`<span className="mono">${record.selected_model}</span>`}
          </div>
        </div>
      `}
      <${TurnCachePanel} turnRef=${turn.turnRef} cache=${cache} />
      ${!record && cache.unreported && html`
        <div className="kpt-ctx-box" data-testid="keeper-prompt-no-usage" role="status">
          <strong>Prompt Cache</strong>
          <div className="kpt-note-muted">이 준비본에 해당하는 사용량이 없습니다. 정산 기록이 도착하면 갱신됩니다.</div>
        </div>
      `}
      <div className="kpt-ctx-box">
        <div className="kpt-ctx-head">
          <span>회상·기억 블록 · ${turn.indexEntry ? '첫 요청 조립본' : '턴 기록'}</span>
          <span className="kpt-badge" data-tone=${memoryBlocks.length > 0 ? 'info' : 'unchanged'}>
            ${memoryBlocks.length}개 · ${memoryBytes.toLocaleString('en-US')} B
          </span>
        </div>
        <div className="kpt-ctx-sub">
          ${memoryBlocks.length === 0
            ? html`<span>이 기록에 회상·기억 블록 없음</span>`
            : memoryBlocks.map((b) => html`
                <span key=${b.id}>${BLOCK_NAMES[b.id].label} (${b.bytes.toLocaleString('en-US')} B)</span>
              `)}
        </div>
        ${comparison && html`<${AssemblyComparison} leading=${comparison.leading} />`}
      </div>
    </div>
  `
}

function Composition({ blocks }: { readonly blocks: readonly { readonly id: PromptBlockId; readonly bytes: number }[] }) {
  const total = blocks.reduce((sum, b) => sum + b.bytes, 0)
  if (total === 0) return null
  return html`
    <div className="kpt-composition" data-testid="keeper-prompt-composition" role="img" aria-label="블록별 바이트 비율">
      ${blocks.map((b, i) => html`
        <span
          key=${`${i}:${b.id}`}
          className="kpt-comp-seg"
          data-tone=${blockToneIndex(b.id)}
          title=${`${BLOCK_NAMES[b.id].label} · ${b.bytes} bytes`}
          style=${{ width: `${(b.bytes / total) * 100}%` }}
        />
      `)}
    </div>
  `
}

function Flow({ capture, providerObs }: { readonly capture: PromptCapture; readonly providerObs: Observed<ProviderInputSnapshot> }) {
  const sum = (where: BlockDestination) =>
    capture.blocks
      .filter((b) => b.destination === where)
      .reduce((acc, b) => ({ count: acc.count + 1, bytes: acc.bytes + b.bytes }), { count: 0, bytes: 0 })
  const toSystem = sum('system_prompt')
  const toExtra = sum('extra_context')
  const unknown = sum('unverified')
  const box = (testid: string, title: string, body: string) => html`
    <div className="kp-kv-box kpt-flow-box" data-testid=${testid}>
      <div className="kpt-flow-title">${title}</div>
      <div className="kpt-note">${body}</div>
    </div>
  `
  const system = box(
    'keeper-prompt-flow-system', 'System prompt',
    capture.system_prompt === null ? '기록 없음' : formatBytes(new TextEncoder().encode(capture.system_prompt).length),
  )
  const extra = box(
    'keeper-prompt-flow-extra', '추가 맥락',
    capture.assembled === null ? '기록 없음' : formatBytes(capture.assembled_bytes),
  )
  const arrow = html`<span className="kpt-flow-arrow" aria-hidden="true">→</span>`
  return html`
    <div className="kpt-flow" data-testid="keeper-prompt-flow">
      <div className="kpt-flow-col">
        ${unknown.count > 0
          ? html`
            <div className="kpt-flow-row">${system}${extra}</div>
            <div className="kpt-flow-row">
              ${box(
                'keeper-prompt-flow-unverified',
                `위치 미확인 · 블록 ${unknown.count}개 · ${formatBytes(unknown.bytes)}`,
                '조립 위치가 확인되지 않아 영역별 블록 수는 표시하지 않습니다.',
              )}
            </div>
          `
          : html`
            <div className="kpt-flow-row">
              ${box('keeper-prompt-flow-system-blocks', `블록 ${toSystem.count}개`, formatBytes(toSystem.bytes))}
              ${arrow}${system}
            </div>
            <div className="kpt-flow-row">
              ${box('keeper-prompt-flow-extra-blocks', `블록 ${toExtra.count}개`, formatBytes(toExtra.bytes))}
              ${arrow}${extra}
            </div>
          `}
      </div>
      ${box('keeper-prompt-flow-provider', '마지막 Provider 요청 기록', providerSummary(providerObs))}
    </div>
  `
}

function Blocks({
  capture,
  indexDelta,
  filter,
  onChangeFilter,
  onOpenDiff,
}: {
  readonly capture: PromptCapture
  readonly indexDelta: IndexDiffSummary | null
  readonly filter: BlockFilter
  readonly onChangeFilter: (f: BlockFilter) => void
  readonly onOpenDiff: () => void
}) {
  const total = capture.blocks.reduce((sum, b) => sum + b.bytes, 0)
  if (capture.blocks.length === 0) return html`<div className="kp-empty">이 턴에 기록된 블록이 없습니다.</div>`

  const unresolved = capture.blocks.filter(b => b.destination === 'unverified').length
  const activeFilter: BlockFilter =
    (filter === 'changed' && indexDelta === null) || (filter === 'unverified' && unresolved === 0)
      ? 'all' : filter

  const filtered = capture.blocks.filter((b) => {
    const dest = b.destination
    if (activeFilter === 'memory') return MEMORY_BLOCK_IDS.has(b.id)
    if (activeFilter === 'system') return dest === 'system_prompt'
    if (activeFilter === 'extra') return dest === 'extra_context'
    if (activeFilter === 'unverified') return dest === 'unverified'
    if (activeFilter === 'changed') {
      const badge = indexDelta?.byBlock.get(b.id)?.status
      return badge !== undefined && badge !== 'unchanged'
    }
    return true
  })

  const memCount = capture.blocks.filter((b) => MEMORY_BLOCK_IDS.has(b.id)).length
  const changedCount = indexDelta ? indexDelta.added + indexDelta.changed : 0

  return html`
    <div className="kpt-stack-col">
      <div className="kpt-filter-row" role="group" aria-label="블록 필터">
        <button type="button" className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'all' ? 'true' : 'false'} onClick=${() => onChangeFilter('all')}>
          전체 (${capture.blocks.length})
        </button>
        <button
          type="button"
          data-testid="keeper-prompt-filter-memory"
          className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'memory' ? 'true' : 'false'}
          onClick=${() => onChangeFilter('memory')}
        >
          기억·회상 (${memCount})
        </button>
        <button type="button" className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'system' ? 'true' : 'false'} onClick=${() => onChangeFilter('system')}>
          System prompt
        </button>
        <button type="button" data-testid="keeper-prompt-filter-extra" className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'extra' ? 'true' : 'false'} onClick=${() => onChangeFilter('extra')}>
          추가 맥락
        </button>
        ${unresolved > 0 && html`
          <button type="button" data-testid="keeper-prompt-filter-unverified"
            className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'unverified'} onClick=${() => onChangeFilter('unverified')}>
            위치 미확인 (${unresolved})
          </button>
        `}
        ${indexDelta !== null && html`
          <button
            type="button"
            data-testid="keeper-prompt-filter-changed"
            className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'changed' ? 'true' : 'false'}
            onClick=${() => onChangeFilter('changed')}
          >
            변경됨만 (${changedCount})
          </button>
        `}
        ${indexDelta !== null && indexDelta.removed > 0 && html`
          <button type="button" className="btn-ghost btn-sm" onClick=${onOpenDiff}>
            제거된 블록 ${indexDelta.removed}개 보기 →
          </button>
        `}
      </div>
      ${filtered.length === 0
        ? html`<div className="kp-empty">선택한 필터에 해당하는 블록이 없습니다.</div>`
        : html`
            <ol className="kpt-block-list">
              ${filtered.map((b) => {
                const idx = capture.blocks.indexOf(b)
                const change = indexDelta?.byBlock.get(b.id)
                return html`
                  <li key=${`${idx}:${b.id}`} data-testid="keeper-prompt-block">
                    <details>
                      <summary className="kpt-block-summary">
                        <span className="kpt-block-dot" data-tone=${blockToneIndex(b.id)} aria-hidden="true" />
                        <strong className="kpt-block-title">${idx + 1}. ${BLOCK_NAMES[b.id].label}</strong>
                        <span className="mono kpt-block-id">${b.id}</span>
                        <span className="kpt-note">
                          ${b.bytes.toLocaleString('en-US')} bytes${total > 0 ? ` · ${formatSharePercent((b.bytes / total) * 100)}` : ''}
                        </span>
                        <span data-testid="keeper-prompt-block-destination" className="kpt-note-muted">
                          → ${DESTINATION_LABELS[b.destination]}
                        </span>
                        ${change && change.status !== 'unchanged' && html`
                          <span className="kpt-badge" data-tone=${change.status}>
                            ${blockChange(change.status, change.deltaBytes)}
                          </span>
                        `}
                        <span className="kpt-note-muted">${BLOCK_NAMES[b.id].what}</span>
                      </summary>
                      ${b.id === 'constitution_amendments' && html`<${CurrentConstitution} />`}
                      ${b.text === ''
                        ? html`<div className="kp-empty">비어 있습니다.</div>`
                        : html`<pre className="mono kpt-pre" tabIndex=${0} role="region" aria-label=${`${BLOCK_NAMES[b.id].label} 본문`}>${b.text}</pre>`}
                    </details>
                  </li>
                `
              })}
            </ol>
          `}
    </div>
  `
}

function TurnRecordBlocks({
  turnRow,
  filter,
  onChangeFilter,
  onOpenDiff,
  onOpenSystem,
  onOpenProvider,
}: {
  readonly turnRow: TurnRecordRow | null
  readonly filter: BlockFilter
  readonly onChangeFilter: (f: BlockFilter) => void
  readonly onOpenDiff: () => void
  readonly onOpenSystem: () => void
  readonly onOpenProvider: () => void
}) {
  const blocks = turnRow?.record.blocks ?? []
  const diffVsPrev = turnRow?.diff_vs_prev ?? null
  if (blocks.length === 0) {
    return html`<div className="kp-empty" data-testid="keeper-prompt-record-blocks">이 턴에 기록된 프롬프트 블록 메타데이터가 없습니다.</div>`
  }

  const activeFilter: 'all' | 'memory' | 'changed' =
    filter === 'memory'
      ? 'memory'
      : filter === 'changed' && diffVsPrev !== null
        ? 'changed'
        : 'all'

  const diffByBlock = new Map<
    PromptBlockId,
    { readonly status: 'added'; readonly deltaBytes: number } | { readonly status: 'changed'; readonly deltaBytes: number }
  >()
  if (diffVsPrev !== null) {
    for (const added of diffVsPrev.added) {
      diffByBlock.set(added.block, { status: 'added', deltaBytes: added.bytes })
    }
    for (const changed of diffVsPrev.changed) {
      diffByBlock.set(changed.next.block, { status: 'changed', deltaBytes: changed.next.bytes - changed.prev.bytes })
    }
  }

  const total = blocks.reduce((sum, b) => sum + b.bytes, 0)
  const memCount = blocks.filter((b) => MEMORY_BLOCK_IDS.has(b.block)).length
  const changedCount = diffVsPrev !== null ? blocks.filter((b) => diffByBlock.has(b.block)).length : 0

  const filtered = blocks.filter((b) => {
    if (activeFilter === 'memory') return MEMORY_BLOCK_IDS.has(b.block)
    if (activeFilter === 'changed') return diffByBlock.has(b.block)
    return true
  })

  return html`
    <div className="kpt-stack-col" data-testid="keeper-prompt-record-blocks">
      <div className="kpt-filter-row">
        <span className="kpt-note">
          턴 기록에 남은 블록 크기와 다이제스트를 표시합니다.
        </span>
        <button type="button" className="btn-ghost btn-sm" onClick=${onOpenSystem}>
          System prompt 보기 →
        </button>
        <button type="button" className="btn-ghost btn-sm" onClick=${onOpenProvider}>
          Provider 요청 보기 →
        </button>
      </div>
      <div className="kpt-filter-row" role="group" aria-label="블록 필터">
        <button type="button" className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'all' ? 'true' : 'false'} onClick=${() => onChangeFilter('all')}>
          전체 (${blocks.length})
        </button>
        <button
          type="button"
          data-testid="keeper-prompt-filter-memory"
          className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'memory' ? 'true' : 'false'}
          onClick=${() => onChangeFilter('memory')}
        >
          기억·회상 (${memCount})
        </button>
        ${diffVsPrev !== null && html`
          <button
            type="button"
            data-testid="keeper-prompt-filter-changed"
            className="btn-ghost btn-sm" aria-pressed=${activeFilter === 'changed' ? 'true' : 'false'}
            onClick=${() => onChangeFilter('changed')}
          >
            변경됨만 (${changedCount})
          </button>
        `}
        ${diffVsPrev !== null && diffVsPrev.removed.length > 0 && html`
          <button type="button" className="btn-ghost btn-sm" onClick=${onOpenDiff}>
            제거된 블록 ${diffVsPrev.removed.length}개 보기 →
          </button>
        `}
      </div>
      ${filtered.length === 0
        ? html`<div className="kp-empty">선택한 필터에 해당하는 블록이 없습니다.</div>`
        : html`
            <ol className="kpt-block-list">
              ${filtered.map((b) => {
                const idx = blocks.indexOf(b)
                const change = diffByBlock.get(b.block)
                return html`
                  <li key=${`${idx}:${b.block}`} data-testid="keeper-prompt-record-block">
                    <div className="kpt-block-summary kpt-block-summary--static">
                      <span className="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                      <strong className="kpt-block-title">${idx + 1}. ${BLOCK_NAMES[b.block].label}</strong>
                      <span className="mono kpt-block-id">${b.block}</span>
                      <span className="kpt-note">
                        ${b.bytes.toLocaleString('en-US')} bytes${total > 0 ? ` · ${formatSharePercent((b.bytes / total) * 100)}` : ''}
                      </span>
                      <span className="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                      ${change !== undefined && html`
                        <span className="kpt-badge" data-tone=${change.status}>
                          ${blockChange(change.status, change.deltaBytes)}
                        </span>
                      `}
                      <span className="kpt-note-muted">${BLOCK_NAMES[b.block].what}</span>
                    </div>
                  </li>
                `
              })}
            </ol>
          `}
    </div>
  `
}

function HunksView({ hunks }: { readonly hunks: readonly DiffHunk[] }) {
  if (hunks.length === 0) return html`<div className="kp-empty">본문 줄 차이가 없습니다.</div>`
  return html`
    <div className="kpt-diff-hunks mono" tabIndex=${0} role="region" aria-label="프롬프트 본문 비교">
      ${hunks.map((hunk, hIdx) => html`
        <div key=${hIdx}>
          <div className="kpt-hunk-head">
            @@ -${hunk.old_start},${hunk.old_count} +${hunk.new_start},${hunk.new_count} @@
          </div>
          ${hunk.lines.map((line, lIdx) => {
            const oldNum = line.kind === 'added' ? '' : String(line.old_line)
            const newNum = line.kind === 'removed' ? '' : String(line.new_line)
            const mark = line.kind === 'added' ? '+' : line.kind === 'removed' ? '-' : ' '
            return html`
              <div key=${lIdx} className="kpt-diff-line" data-kind=${line.kind}>
                <span className="kpt-diff-ln">${oldNum}</span>
                <span className="kpt-diff-ln">${newNum}</span>
                <span className="kpt-diff-mark">${mark}</span>
                <span>${line.text}</span>
              </div>
            `
          })}
        </div>
      `)}
    </div>
  `
}

function CarrierDiffCard({ carrier, diff }: {
  readonly carrier: 'system_prompt' | 'assembled'
  readonly diff: CarrierDiff
}) {
  const title = carrier === 'system_prompt' ? 'System prompt' : '추가 맥락'
  if (diff.status === 'both_absent' || diff.status === 'same') return html`
    <div className="kpt-diff-card" data-carrier=${carrier}>
      <div className="kpt-diff-card-head">
        <strong>${title}</strong>
        ${diff.status === 'same'
          ? html`<span>전체 동일 · <data value=${diff.bytes}>${diff.bytes.toLocaleString('ko-KR')} B</data></span>`
          : html`<span className="kpt-note-muted">두 턴 모두 본문 없음</span>`}
      </div>
    </div>
  `
  const label =
    diff.status === 'added'
      ? `추가됨 +${diff.to_bytes.toLocaleString('en-US')} B (+${diff.added_lines}줄)`
      : diff.status === 'removed'
        ? `제거됨 -${diff.from_bytes.toLocaleString('en-US')} B (-${diff.removed_lines}줄)`
        : `${blockChange(diff.status, diff.delta_bytes)} (+${diff.added_lines}/-${diff.removed_lines}줄)`
  return html`
    <details className="kpt-diff-card" data-carrier=${carrier}>
      <summary className="kpt-diff-card-head">
        <strong>${title}</strong>
        <span className="kpt-badge" data-tone=${diff.status}>${label}</span>
        ${diff.status === 'changed' && html`
          <span>${diff.from_bytes.toLocaleString('ko-KR')} B → ${diff.to_bytes.toLocaleString('ko-KR')} B</span>
          <span>공통 앞부분 ${diff.common_prefix_bytes === undefined
            ? '미보고'
            : html`<data value=${diff.common_prefix_bytes}>${diff.common_prefix_bytes.toLocaleString('ko-KR')} B</data>`}</span>
        `}
      </summary>
      <${HunksView} hunks=${diff.hunks} />
    </details>
  `
}

function BlockDiffCard({ item, defaultOpen }: { readonly item: BlockDiff; readonly defaultOpen: boolean }) {
  const meta = BLOCK_NAMES[item.id]
  if (item.status === 'unchanged') {
    return html`
      <div className="kpt-diff-card" data-testid="keeper-prompt-diff-block" data-status="unchanged">
        <div className="kpt-diff-card-head">
          <span className="kpt-block-dot" data-tone=${blockToneIndex(item.id)} aria-hidden="true" />
          <strong>${meta.label}</strong>
          <span className="mono kpt-block-id">${item.id}</span>
          <span className="kpt-badge" data-tone="unchanged">동일 · ${item.bytes.toLocaleString('en-US')} B</span>
          <span className="kpt-note-muted">→ ${DESTINATION_LABELS[item.destination]}</span>
        </div>
      </div>
    `
  }

  const badgeText =
    item.status === 'added'
      ? `추가됨 +${item.to_bytes.toLocaleString('en-US')} B (+${item.added_lines}줄)`
      : item.status === 'removed'
        ? `제거됨 -${item.from_bytes.toLocaleString('en-US')} B (-${item.removed_lines}줄)`
        : `${blockChange(item.status, item.delta_bytes)} (+${item.added_lines}/-${item.removed_lines}줄)`

  const destNote =
    item.status === 'changed' && movedBlock(item.from_destination, item.to_destination)
      ? `조립 위치 변경 · ${DESTINATION_LABELS[item.from_destination]} → ${DESTINATION_LABELS[item.to_destination]}`
      : item.status === 'added'
        ? `→ ${DESTINATION_LABELS[item.to_destination]}`
        : item.status === 'removed'
          ? `이전: ${DESTINATION_LABELS[item.from_destination]}`
          : `→ ${DESTINATION_LABELS[item.to_destination]}`

  return html`
    <details className="kpt-diff-card" open=${defaultOpen} data-testid="keeper-prompt-diff-block" data-status=${item.status}>
      <summary className="kpt-diff-card-head">
        <span className="kpt-block-dot" data-tone=${blockToneIndex(item.id)} aria-hidden="true" />
        <strong>${meta.label}</strong>
        <span className="mono kpt-block-id">${item.id}</span>
        <span className="kpt-badge" data-tone=${item.status}>${badgeText}</span>
        <span className="kpt-note-muted">${destNote}</span>
      </summary>
      <${HunksView} hunks=${item.hunks} />
    </details>
  `
}

function PromptDiffView({
  diffObs,
  selectedTurn,
  compareBaseRef,
}: {
  readonly diffObs: Observed<PromptDiff> | null
  readonly selectedTurn: TimelineTurn
  readonly compareBaseRef: string | null
}) {
  const [showUnchanged, setShowUnchanged] = useState(false)

  if (selectedTurn.indexEntry === null) {
    const fallback = selectedTurn.turnRow?.diff_vs_prev ?? null
    const isEmptyFallback =
      fallback !== null
      && fallback.added.length === 0
      && fallback.removed.length === 0
      && fallback.changed.length === 0
    return html`
      <div className="kpt-diff-wrap" data-testid="keeper-prompt-diff-fallback">
        <p className="kpt-note">턴 기록에 남은 블록 다이제스트 변화를 표시합니다.</p>
        ${fallback === null
          ? html`<div className="kp-empty">비교할 직전 Turn Record 차이가 없습니다.</div>`
          : html`
              <div className="kpt-diff-summary">
                <div className="kpt-diff-stats">
                  <span className="kpt-badge" data-tone="added">추가됨 ${fallback.added.length}</span>
                  <span className="kpt-badge" data-tone="removed">제거됨 ${fallback.removed.length}</span>
                  <span className="kpt-badge" data-tone="changed">변경됨 ${fallback.changed.length}</span>
                </div>
              </div>
              ${isEmptyFallback
                ? html`<div className="kp-empty">직전 턴과 모든 프롬프트 블록 다이제스트가 동일합니다.</div>`
                : html`
                    ${fallback.added.map((b, idx) => html`
                      <div key=${`added:${idx}:${b.block}`} className="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="added">
                        <div className="kpt-diff-card-head">
                          <span className="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[b.block].label}</strong>
                          <span className="mono kpt-block-id">${b.block}</span>
                          <span className="kpt-badge" data-tone="added">
                            추가됨 +${b.bytes.toLocaleString('en-US')} B
                          </span>
                          <span className="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                        </div>
                      </div>
                    `)}
                    ${fallback.removed.map((b, idx) => html`
                      <div key=${`removed:${idx}:${b.block}`} className="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="removed">
                        <div className="kpt-diff-card-head">
                          <span className="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[b.block].label}</strong>
                          <span className="mono kpt-block-id">${b.block}</span>
                          <span className="kpt-badge" data-tone="removed">
                            제거됨 -${b.bytes.toLocaleString('en-US')} B
                          </span>
                          <span className="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                        </div>
                      </div>
                    `)}
                    ${fallback.changed.map((c, idx) => html`
                      <div key=${`changed:${idx}:${c.next.block}`} className="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="changed">
                        <div className="kpt-diff-card-head">
                          <span className="kpt-block-dot" data-tone=${blockToneIndex(c.next.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[c.next.block].label}</strong>
                          <span className="mono kpt-block-id">${c.next.block}</span>
                          <span className="kpt-badge" data-tone="changed">
                            ${blockChange('changed', c.next.bytes - c.prev.bytes)} (${c.prev.bytes.toLocaleString('en-US')} B → ${c.next.bytes.toLocaleString('en-US')} B)
                          </span>
                          <span className="mono kpt-note-muted" title=${`${c.prev.digest} → ${c.next.digest}`}>
                            ${c.prev.digest.slice(0, 8)} → ${c.next.digest.slice(0, 8)}
                          </span>
                        </div>
                      </div>
                    `)}
                  `}
            `}
      </div>
    `
  }

  if (compareBaseRef === null || diffObs === null) {
    return html`<div className="kp-empty">비교할 이전 캡처 턴이 없습니다.</div>`
  }
  if (diffObs.kind === 'loading') return html`<div className="kp-empty">턴 비교 Diff 계산 중…</div>`
  if (diffObs.kind === 'absent' || diffObs.kind === 'unreported') {
    return html`<div className="kp-empty">선택한 두 턴의 비교 데이터를 찾지 못했습니다.</div>`
  }
  if (diffObs.kind === 'failed') {
    return html`<div className="ap-error" role="alert">턴 비교 Diff를 읽지 못했습니다: ${diffObs.error.message}</div>`
  }

  const diff = diffObs.data
  const visibleBlocks = showUnchanged
    ? diff.blocks
    : diff.blocks.filter((b) => b.status !== 'unchanged')

  return html`
    <div className="kpt-diff-wrap" data-testid="keeper-prompt-diff-view">
      <div className="kpt-diff-summary">
        <div className="kpt-diff-stats">
          <span className="mono">${diff.from_turn_ref} → ${diff.to_turn_ref}</span>
          <span className="kpt-badge" data-tone=${diff.summary.delta_bytes > 0 ? 'added' : diff.summary.delta_bytes < 0 ? 'removed' : 'unchanged'}>
            블록 합계 · ${sizeChange(diff.summary.delta_bytes)}
          </span>
          <span className="kpt-badge" data-tone="added">추가됨 ${diff.summary.blocks_added}</span>
          <span className="kpt-badge" data-tone="removed">제거됨 ${diff.summary.blocks_removed}</span>
          <span className="kpt-badge" data-tone="changed">변경됨 ${diff.summary.blocks_changed}</span>
          <span className="kpt-badge" data-tone="unchanged">동일 ${diff.summary.blocks_unchanged}</span>
        </div>
        ${diff.summary.blocks_unchanged > 0 && html`
          <button
            type="button"
            className="btn-ghost btn-sm"
            onClick=${() => setShowUnchanged((v) => !v)}
          >
            ${showUnchanged ? '동일 블록 숨기기' : `동일 블록 ${diff.summary.blocks_unchanged}개 표시`}
          </button>
        `}
      </div>
      <div className="kpt-note">블록 합계는 본문 크기만 더합니다. 공통 앞부분은 각 조립본의 시작부터 연속으로 같은 UTF-8 바이트로, 구분자와 변경된 블록 안의 일부도 포함합니다. 캐시 읽기량은 입력 토큰으로 따로 집계합니다.</div>
      <${CarrierDiffCard} carrier="system_prompt" diff=${diff.system_prompt} />
      <${CarrierDiffCard} carrier="assembled" diff=${diff.assembled} />
      ${visibleBlocks.length === 0
        ? html`<div className="kp-empty">추가·삭제되거나 내용과 목적지가 달라진 개별 블록이 없습니다.</div>`
        : visibleBlocks.map((item) => html`
            <${BlockDiffCard}
              key=${`${item.status}:${item.id}`}
              item=${item}
              defaultOpen=${item.status !== 'unchanged'}
            />
          `)}
    </div>
  `
}

function ProviderView({ keeper, turnRef, obs }: { readonly keeper: string; readonly turnRef: string; readonly obs: Observed<ProviderInputSnapshot> }) {
  switch (obs.kind) {
    case 'value':
      return html`
        <div className="kpt-stack-col">
          ${obs.data.promptCaptureId === undefined && html`<div className="kpt-note">턴 기준 기록입니다. 어느 준비본과 연결되는지 확인되지 않았습니다.</div>`}
          <div className="kpt-note">${obs.data.wire.provider}/${obs.data.wire.model} · ${obs.data.wire.httpCodec} · ${obs.data.runtimeProfile}</div>
          <div className="kpt-note">
            ${obs.data.replyRequest === null
              ? '이 턴의 요청 스냅샷입니다. 최종 답변을 만든 호출인지는 확인할 수 없습니다.'
              : '최종 답변을 생성한 호출의 입력 기록입니다.'}
          </div>
          <${KeeperProviderInputParts} key=${`${keeper}:${turnRef}:${obs.data.wire.bodySha256}`} snapshot=${obs.data} />
        </div>
      `
    case 'loading':
      return html`<div className="kp-empty">불러오는 중…</div>`
    case 'absent':
    case 'unreported':
      return html`<div className="kp-empty" data-testid="keeper-prompt-provider-absent">${obs.reason ?? '이 턴의 Provider 요청 기록이 없습니다.'}</div>`
    case 'failed':
      return html`<div className="ap-error" role="alert">이 턴의 Provider 요청을 읽지 못했습니다: ${obs.error.message}</div>`
  }
}

function ProviderSystemPromptFallback({
  keeper,
  turnRef,
  providerObs,
}: {
  readonly keeper: string
  readonly turnRef: string
  readonly providerObs: Observed<ProviderInputSnapshot>
}) {
  const epoch = sessionEpoch.value
  const sysPart =
    providerObs.kind === 'value'
      ? providerObs.data.parts.find((p) => p.kind === 'system_prompt') ?? null
      : null
  const cacheKey = sysPart !== null ? `${epoch}:${keeper}:${turnRef}:${sysPart.index}:${sysPart.sha256}` : null

  const mountedRef = useRef(true)
  const cacheRef = useRef(new Map<string, PartText>())
  const [entries, setEntries] = useState<ReadonlyMap<string, PartText>>(cacheRef.current)
  const [retryNonce, setRetryNonce] = useState(0)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    if (sysPart === null || cacheKey === null) return
    const existing = cacheRef.current.get(cacheKey)
    if (existing !== undefined) return

    let cancelled = false
    const startEpoch = currentSessionEpoch()
    const put = (value: PartText) => {
      const next = new Map(cacheRef.current)
      next.set(cacheKey, value)
      cacheRef.current = next
      setEntries(next)
    }

    put({ kind: 'loading' })
    void fetchKeeperProviderInputPartApi(keeper, turnRef, sysPart).then((res) => {
      if (cancelled || !mountedRef.current || !isEpochCurrent(startEpoch)) return
      put(res.ok ? { kind: 'text', text: res.value } : { kind: 'failed', why: res.error.message })
    })

    return () => {
      cancelled = true
      if (cacheRef.current.get(cacheKey)?.kind === 'loading') {
        const next = new Map(cacheRef.current)
        next.delete(cacheKey)
        cacheRef.current = next
      }
    }
  }, [keeper, turnRef, sysPart?.index, sysPart?.bytes, sysPart?.sha256, cacheKey, retryNonce])

  const handleRetry = () => {
    if (cacheKey === null) return
    const next = new Map(cacheRef.current)
    next.delete(cacheKey)
    cacheRef.current = next
    setEntries(next)
    setRetryNonce((n) => n + 1)
  }

  switch (providerObs.kind) {
    case 'loading':
      return html`<div className="kp-empty">제공자 요청에서 System prompt를 불러오는 중…</div>`
    case 'absent':
    case 'unreported':
      return html`
        <div className="kp-empty" data-testid="keeper-prompt-system-fallback-absent">
          이 턴의 System prompt를 캡처 목록과 제공자 요청에서 확인할 수 없습니다${providerObs.reason === undefined ? '.' : `: ${providerObs.reason}`}
        </div>
      `
    case 'failed':
      return html`<div className="ap-error" role="alert">이 턴의 Provider 요청을 읽지 못했습니다: ${providerObs.error.message}</div>`
    case 'value': {
      if (sysPart === null || cacheKey === null) {
        return html`<div className="kp-empty" data-testid="keeper-prompt-system-fallback-absent">이 턴의 Provider 요청에 system_prompt 파트가 없습니다.</div>`
      }
      const state = entries.get(cacheKey)
      if (state === undefined || state.kind === 'loading') {
        return html`<div className="kp-empty">제공자 요청에서 System prompt (#${sysPart.index})를 불러오는 중…</div>`
      }
      if (state.kind === 'failed') {
        return html`
          <div className="kpt-stack-col">
            <div className="ap-error" role="alert">제공자 요청에서 System prompt를 읽지 못했습니다: ${state.why}</div>
            <div>
              <button
                type="button"
                className="btn-ghost btn-sm"
                data-testid="keeper-prompt-system-fallback-retry"
                onClick=${handleRetry}
              >
                다시 시도
              </button>
            </div>
          </div>
        `
      }
      return html`
        <div className="kpt-stack-col">
          <div className="kpt-note">
            캡처 목록에 없어 이 턴의 마지막 Provider 요청(#${sysPart.index} System prompt · ${sysPart.bytes.toLocaleString('en-US')} bytes)에서 복원해 표시합니다.
          </div>
          ${state.text === ''
            ? html`<div className="kp-empty">이 턴의 system prompt가 비어 있습니다.</div>`
            : html`<pre className="mono kpt-pre" tabIndex=${0} role="region" aria-label="시스템 프롬프트 원문" data-testid="keeper-prompt-system-fallback">${state.text}</pre>`}
        </div>
      `
    }
  }
}

export function KeeperPromptView({
  keeperName,
  ownership,
}: {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}) {
  const epoch = sessionEpoch.value
  const allowTokenRead = canAccessKeeperChat(ownership, authSession.value)

  const [limit, setLimit] = useState<TurnLimit>(LIMIT_STEPS[0])
  const [prevLimit, setPrevLimit] = useState<TurnLimit | null>(null)
  const [cacheChecks, setCacheChecks] = useState<CacheChecks>(() => new Map())
  const [selectedTurnRef, setSelectedTurnRef] = useState<string | null>(null)
  const [compareBaseMode, setCompareBaseMode] = useState<'auto' | string>('auto')
  const [view, setView] = useState<View>('blocks')
  const [blockFilter, setBlockFilter] = useState<BlockFilter>('all')

  const indexId = indexKey(keeperName, limit)
  const recordsId = turnRecordsKey(keeperName, limit)
  const rawIndexObs = resourceCache.observeKeepingLastValue<PromptCaptureIndexPage>(indexId).value
  const rawTurnsObs = resourceCache.observeKeepingLastValue<TurnRecordsResponse>(recordsId).value
  // The other half can still have a value. Only a fresh successful read
  // of the refused side can restore the combined view, even after remount.
  const lostAccess = resourceCache.accessDenied(indexId) || (allowTokenRead && resourceCache.accessDenied(recordsId))
  const prevIndexObs =
    prevLimit !== null
      ? resourceCache.observe<PromptCaptureIndexPage>(indexKey(keeperName, prevLimit)).value
      : null
  const prevTurnsObs =
    prevLimit !== null
      ? resourceCache.observe<TurnRecordsResponse>(turnRecordsKey(keeperName, prevLimit)).value
      : null

  const indexExpandFailed =
    prevLimit !== null && rawIndexObs.kind === 'failed' && prevIndexObs?.kind === 'value'
  const turnsExpandFailed =
    allowTokenRead && prevLimit !== null && rawTurnsObs.kind === 'failed' && prevTurnsObs?.kind === 'value'
  const expandFailed = !lostAccess && (indexExpandFailed || turnsExpandFailed)

  const effectiveIndexObs =
    !lostAccess && prevLimit !== null
    && prevIndexObs !== null
    && (rawIndexObs.kind === 'loading' || (rawIndexObs.kind === 'failed' && prevIndexObs.kind === 'value'))
      ? prevIndexObs
      : rawIndexObs
  const effectiveTurnsObs =
    !lostAccess && prevLimit !== null
    && prevTurnsObs !== null
    && (rawTurnsObs.kind === 'loading' || (rawTurnsObs.kind === 'failed' && prevTurnsObs.kind === 'value'))
      ? prevTurnsObs
      : rawTurnsObs

  const indexSettled =
    rawIndexObs.kind === 'value' || rawIndexObs.kind === 'absent' || rawIndexObs.kind === 'unreported'
  const turnsSettled =
    !allowTokenRead
    || rawTurnsObs.kind === 'value'
    || rawTurnsObs.kind === 'absent'
    || rawTurnsObs.kind === 'unreported'

  useEffect(() => {
    if (prevLimit !== null && (lostAccess || (indexSettled && turnsSettled))) {
      setPrevLimit(null)
    }
  }, [prevLimit, lostAccess, indexSettled, turnsSettled])

  useEffect(() => {
    void loadIndex(keeperName, limit, 'mount')
    if (allowTokenRead) void loadTurnRecords(keeperName, limit, 'mount')
  }, [keeperName, epoch, allowTokenRead, limit])

  const indexEntries = !lostAccess && effectiveIndexObs.kind === 'value' ? effectiveIndexObs.data.entries : []
  const records = !lostAccess && allowTokenRead && effectiveTurnsObs.kind === 'value' ? effectiveTurnsObs.data : null

  const timeline = useMemo(
    () => buildTimeline(indexEntries, records, cacheChecks), [indexEntries, records, cacheChecks],
  )
  const capturedTurns = useMemo(() => timeline.filter((t) => t.indexEntry !== null), [timeline])

  const limitIdx = LIMIT_STEPS.indexOf(limit)
  const candidateNextLimit: TurnLimit | null =
    limitIdx >= 0 && limitIdx + 1 < LIMIT_STEPS.length ? LIMIT_STEPS[limitIdx + 1]! : null
  const isLoadingMore =
    prevLimit !== null && (rawIndexObs.kind === 'loading' || (allowTokenRead && rawTurnsObs.kind === 'loading'))
  const nextLimit: TurnLimit | null = expandFailed
    ? limit
    : candidateNextLimit !== null && (indexEntries.length >= limit || (records?.entries.length ?? 0) >= limit)
      ? candidateNextLimit
      : null

  const handleLoadMore = () => {
    if (isLoadingMore) return
    if (expandFailed) {
      if (rawIndexObs.kind === 'failed') void loadIndex(keeperName, limit, 'manual')
      if (allowTokenRead && rawTurnsObs.kind === 'failed') void loadTurnRecords(keeperName, limit, 'manual')
      return
    }
    if (nextLimit === null) return
    setPrevLimit(limit)
    setLimit(nextLimit)
  }

  const activeTurn = selectedTurnRef === null
    ? capturedTurns[0] ?? timeline[0] ?? null
    : timeline.find(t => t.turnRef === selectedTurnRef) ?? null
  const activeTurnRef = activeTurn?.turnRef ?? null
  // Inspecting what is on screen selects that turn even if the operator
  // entered directly on the latest one and never clicked its card.
  const pinTurn = () => {
    if (activeTurnRef !== null) setSelectedTurnRef(activeTurnRef)
  }
  const inspect = (next: View) => {
    pinTurn()
    setView(next)
  }
  const filterBlocks = (next: BlockFilter) => {
    pinTurn()
    setBlockFilter(next)
  }
  const baseMode = compareBaseMode === activeTurnRef ? 'auto' : compareBaseMode
  const requestedBase = baseMode === 'auto' ? activeTurn?.prevCapturedRef : baseMode
  const listedBase = requestedBase ? capturedTurns.find(t => t.turnRef === requestedBase)?.indexEntry : null
  const missingBase = baseMode !== 'auto' && !listedBase
  const currentEntry = activeTurn?.indexEntry ?? null
  const baseEntry = currentEntry ? listedBase ?? null : null
  const compareBaseRef = baseEntry?.turn_ref ?? null
  const activeIndexDelta = useMemo(() =>
    baseEntry && currentEntry ? compareIndexEntries(baseEntry, currentEntry) : null, [baseEntry, currentEntry])

  const captureId = captureKey(keeperName, currentEntry)
  const providerId = providerKey(keeperName, activeTurn)
  const diffId = diffKey(keeperName, baseEntry, currentEntry)
  const captureObs = resourceCache.observe<PromptCapture>(captureId).value
  const rawProvider = resourceCache.observe<ProviderInputSnapshot>(providerId).value
  const diffObs = resourceCache.observe<PromptDiff>(diffId).value

  // The parent keys this view by Keeper and session epoch. Discard the
  // comparison history as soon as access is lost within the same session.
  useEffect(() => {
    if (lostAccess || !allowTokenRead) {
      setCacheChecks(old => old.size ? new Map() : old)
    } else if (currentEntry && captureObs.kind === 'value') {
      setCacheChecks(old => rememberCacheCheck(old, currentEntry, captureObs.data))
    }
  }, [allowTokenRead, lostAccess, currentEntry, captureObs])

  // Keep a successful detail while the two lists update. A new preparation
  // has a different key, even when it retries the same turn.
  const readCapture = useEffectEvent(() => {
    if (currentEntry) void loadCapture(keeperName, currentEntry, 'mount')
  })
  useEffect(() => { readCapture() }, [captureId, epoch])

  const readProvider = useEffectEvent(() => {
    if (activeTurn) void loadProviderInput(keeperName, activeTurn, 'mount')
  })
  useEffect(() => { readProvider() }, [providerId, epoch])

  const readDiff = useEffectEvent(() => {
    if (view === 'diff' && currentEntry && baseEntry) {
      void loadDiff(keeperName, baseEntry, currentEntry, 'mount')
    }
  })
  useEffect(() => { readDiff() }, [view, diffId, epoch])

  const captureChanged = currentEntry && captureObs.kind === 'value'
    && !matchesCapture(currentEntry, captureObs.data)
  const diffChanged = view === 'diff' && currentEntry && baseEntry && diffObs.kind === 'value'
    && (diffObs.data.from_capture_id !== baseEntry.capture_id || diffObs.data.to_capture_id !== currentEntry.capture_id
      || diffObs.data.from_captured_at !== baseEntry.captured_at || diffObs.data.to_captured_at !== currentEntry.captured_at)
  const capture = currentEntry && !captureChanged && captureObs.kind === 'value' ? captureObs.data : null

  const providerLink = rawProvider.kind === 'value'
    ? providerPreparation(currentEntry, rawProvider.data) : null
  const providerObs: Observed<ProviderInputSnapshot> =
    rawProvider.kind === 'value' && (captureChanged || providerLink === 'different' || providerLink === 'unverified')
      ? { kind: 'absent', reason: '현재 준비본과 제공자 입력의 연결을 확인할 수 없습니다.' }
      : rawProvider

  const handleRefresh = async () => {
    // A newer preparation returned by the index has its own detail keys.
    // No continuation can start a private read after a session change.
    const tasks: Promise<unknown>[] = [loadIndex(keeperName, limit, 'manual')]
    if (allowTokenRead) tasks.push(loadTurnRecords(keeperName, limit, 'manual'))
    if (activeTurn) tasks.push(loadProviderInput(keeperName, activeTurn, 'manual'))
    if (currentEntry) {
      tasks.push(loadCapture(keeperName, currentEntry, 'manual'))
      if (view === 'diff' && baseEntry) tasks.push(loadDiff(keeperName, baseEntry, currentEntry, 'manual'))
    }
    await Promise.all(tasks)
  }
  useFollowedReads(HISTORY_READS, cause => {
    if (cause === 'maybe_behind') {
      void handleRefresh()
      return
    }
    // An unknown notice also reaches this view but cannot invalidate a
    // known topic by name. Queue behind a slow read instead of replacing it.
    resourceCache.invalidateKey(indexId)
    void loadIndex(keeperName, limit, 'sse')
    if (allowTokenRead) {
      resourceCache.invalidateKey(recordsId)
      void loadTurnRecords(keeperName, limit, 'sse')
    }
    // One chance per group of notices for a temporary detail failure.
    // Don't reopen other turns, a closed diff, or a denied or missing read.
    if (currentEntry && retryableDetail(captureId, captureObs)) {
      void loadCapture(keeperName, currentEntry, 'sse')
    }
    if (activeTurn && retryableDetail(providerId, rawProvider)) {
      void loadProviderInput(keeperName, activeTurn, 'sse')
    }
    if (view === 'diff' && currentEntry && baseEntry && retryableDetail(diffId, diffObs)) {
      void loadDiff(keeperName, baseEntry, currentEntry, 'sse')
    }
  }, keeperName)

  const refreshError = !lostAccess && ((rawIndexObs.kind === 'value' && rawIndexObs.refreshError)
    || (allowTokenRead && rawTurnsObs.kind === 'value' && rawTurnsObs.refreshError))

  const isInitialLoading =
    timeline.length === 0
    && (effectiveIndexObs.kind === 'loading' || (allowTokenRead && effectiveTurnsObs.kind === 'loading'))

  const showTurnsError =
    allowTokenRead && rawTurnsObs.kind === 'failed' && (lostAccess || prevTurnsObs?.kind !== 'value')

  const showNotCaptured =
    !lostAccess && timeline.length === 0
    && !(allowTokenRead && (rawTurnsObs.kind === 'loading' || rawTurnsObs.kind === 'failed'))
    && (effectiveIndexObs.kind === 'absent'
      || (effectiveIndexObs.kind === 'value' && effectiveIndexObs.data.entries.length === 0))

  const notCapturedMessage =
    `아직 조립한 턴이 없습니다${effectiveIndexObs.kind === 'absent' && effectiveIndexObs.reason ? `: ${effectiveIndexObs.reason}` : '.'}`

  const showUnreported =
    !lostAccess && timeline.length === 0
    && !(allowTokenRead && (rawTurnsObs.kind === 'loading' || rawTurnsObs.kind === 'failed'))
    && effectiveIndexObs.kind === 'unreported'

  const expandErrorMessages: string[] = []
  if (indexExpandFailed && rawIndexObs.kind === 'failed') {
    expandErrorMessages.push(`프롬프트 히스토리(${rawIndexObs.error.message})`)
  }
  if (turnsExpandFailed && rawTurnsObs.kind === 'failed') {
    expandErrorMessages.push(`턴 기록(${rawTurnsObs.error.message})`)
  }

  const missingSelection = (which: 'turn' | 'base' | 'capture') => html`
    <div className="kp-empty" data-testid=${`keeper-prompt-missing-${which}`}>
      <div role="status">
        ${which === 'turn'
          ? '선택한 턴이 현재 목록에 없습니다. 다른 턴을 선택하거나 최신 턴 따라가기를 켜세요.'
          : which === 'base'
            ? '선택한 기준 턴이 현재 캡처 목록에 없습니다. 비교 기준을 바꿀 수 있습니다.'
            : '선택한 턴의 캡처가 없어 지정한 기준과 비교할 수 없습니다.'}
      </div>
      ${isLoadingMore
        ? html`<span>이전 턴을 불러오는 중…</span>`
        : nextLimit !== null && html`
          <button type="button" className="btn-ghost btn-sm" onClick=${handleLoadMore}>
            이전 턴 더 보기 (${nextLimit}턴)
          </button>
        `}
    </div>
  `

  return html`
    <section className="kp-scroll-pane" data-keeper-tab="prompt" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}>
      <div className="kp-card kpt-card" onClickCapture=${(event: SyntheticEvent) => {
        if (event.target instanceof Element && event.target.closest('details:not([open]) > summary')) pinTurn()
      }}>
        <div className="kp-card-head">
          <h3>${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}</h3>
          <${RefreshButton} onRefresh=${handleRefresh} />
        </div>

        ${isInitialLoading && html`<div className="kp-empty">턴 프롬프트 히스토리를 불러오는 중…</div>`}
        ${lostAccess && !isInitialLoading && effectiveIndexObs.kind !== 'failed' && !showTurnsError && html`
          <div className="kp-empty" role="status">다시 조회할 권한을 확인할 때까지 기록을 표시하지 않습니다.</div>
        `}
        ${effectiveIndexObs.kind === 'failed' && html`<div className="ap-error" role="alert">프롬프트 히스토리를 읽지 못했습니다: ${effectiveIndexObs.error.message}</div>`}
        ${refreshError && html`
          <div className="ap-error" role="status" data-testid="keeper-prompt-refresh-error">
            일부 기록을 갱신하지 못해 이전 값을 표시합니다. ${refreshError.message}
          </div>
        `}
        ${expandFailed && html`
          <div className="ap-error" role="alert" data-testid="keeper-prompt-expand-error">
            이전 턴(${limit}턴)을 더 불러오지 못했습니다: ${expandErrorMessages.join(' · ')}. 기존 ${prevLimit}턴 목록을 유지합니다.
          </div>
        `}
        ${showTurnsError && html`
          <div className="ap-error" role="alert" data-testid="keeper-prompt-turns-error">
            턴 기록(/turn-records)을 읽지 못했습니다: ${rawTurnsObs.error.message}
          </div>
        `}
        ${showNotCaptured && html`
          <div className="kp-empty" data-testid="keeper-prompt-not-captured">
            ${notCapturedMessage}
          </div>
        `}
        ${showUnreported && html`
          <div className="kp-empty">서버가 이 Keeper의 프롬프트를 알려 주지 않았습니다${effectiveIndexObs.reason ? `: ${effectiveIndexObs.reason}` : '.'}</div>
        `}

        ${timeline.length > 0 && html`
          <${TurnTimeline}
            turns=${timeline}
            selectedTurnRef=${activeTurnRef}
            following=${selectedTurnRef === null}
            keeper=${keeperName}
            compareBaseRef=${compareBaseRef}
            compareBaseMode=${baseMode}
            missingBase=${missingBase}
            capturedTurns=${capturedTurns}
            indexStatus=${effectiveIndexObs.kind}
            nextLimit=${nextLimit}
            loadingMore=${isLoadingMore}
            onLoadMore=${handleLoadMore}
            onSelectTurn=${setSelectedTurnRef}
            onChangeCompareBase=${(mode: string) => {
              pinTurn()
              setCompareBaseMode(mode)
            }}
          />
          ${!activeTurn && missingSelection('turn')}
        `}
        ${activeTurn !== null && html`
          <div className="kpt-head-meta">
            <strong>Turn #${activeTurn.absoluteTurn}</strong>
            <span>· ${new Date(activeTurn.ts * 1000).toLocaleString('ko-KR')}</span>
            <span className="mono">· ${activeTurn.turnRef}</span>
            ${compareBaseRef !== null && html`
              <span className="kpt-badge" data-tone="info">비교 기준: ${compareBaseRef}</span>
            `}
            ${effectiveIndexObs.kind === 'value' && effectiveIndexObs.data.skipped_rows > 0 && html`
              <span className="kpt-badge" data-tone="changed">손상 행 ${effectiveIndexObs.data.skipped_rows}건 건너뜀</span>
            `}
          </div>

          <${TurnContextStrip} turn=${activeTurn} keeper=${keeperName} comparison=${activeIndexDelta} />

          ${activeTurn.indexEntry !== null && captureObs.kind === 'loading' && html`<div className="kp-empty">선택한 턴(#${activeTurn.absoluteTurn}) 프롬프트를 불러오는 중…</div>`}
          ${(captureChanged || diffChanged) && html`
            <div className="ap-error" role="alert">조회 중 캡처가 바뀌었습니다. 새로고침하면 최신 블록과 비교를 다시 읽습니다.</div>
          `}
          ${activeTurn.indexEntry !== null && captureObs.kind === 'failed' && html`
            <div className="ap-error" role="alert">프롬프트를 읽지 못했습니다: ${captureObs.error.message}</div>
          `}
          ${activeTurn.indexEntry === null && (effectiveIndexObs.kind === 'value' || effectiveIndexObs.kind === 'absent') && html`
            <div className="kp-empty" data-testid="keeper-prompt-turn-uncaptured">
              현재 목록에서 #${activeTurn.absoluteTurn}의 캡처를 찾지 못했습니다. 턴 기록과 제공자 요청은 별도로 확인할 수 있습니다.
            </div>
          `}

          ${capture !== null && html`
            <p className="kpt-note">첫 요청을 준비할 때 조립한 블록입니다. 비율은 블록 본문의 UTF-8 바이트 기준이며, 실제 전송 내용은 클라이언트에 따라 달라집니다. 캐시 읽기량은 입력 토큰 단위로만 보고됩니다.</p>
            <${Flow} capture=${capture} providerObs=${providerObs} />
            <${Composition} blocks=${capture.blocks} />
          `}
          ${activeTurn.indexEntry === null && activeTurn.turnRow !== null && activeTurn.turnRow.record.blocks.length > 0 && html`
            <${Composition}
              blocks=${activeTurn.turnRow.record.blocks.map((b) => ({ id: b.block, bytes: b.bytes }))}
            />
          `}

          <div className="kpt-controls-row">
            <div className="ap-viewseg kpt-viewseg" role="group" aria-label="프롬프트 보기 선택">
              ${VIEWS.map(([id, label]) => html`
                <button
                  key=${id}
                  type="button"
                  data-view=${id}
                  aria-pressed=${view === id}
                  className=${`ap-viewbtn ${view === id ? 'on' : ''}`}
                  onClick=${() => inspect(id)}
                >
                  ${label}
                </button>
              `)}
            </div>
          </div>

          ${view === 'blocks' && capture !== null && html`
            <${Blocks}
              key=${captureId}
              capture=${capture}
              indexDelta=${activeIndexDelta}
              filter=${blockFilter}
              onChangeFilter=${filterBlocks}
              onOpenDiff=${() => inspect('diff')}
            />
          `}
          ${view === 'blocks' && activeTurn.indexEntry === null && html`
            <${TurnRecordBlocks}
              turnRow=${activeTurn.turnRow}
              filter=${blockFilter}
              onChangeFilter=${filterBlocks}
              onOpenDiff=${() => inspect('diff')}
              onOpenSystem=${() => inspect('system')}
              onOpenProvider=${() => inspect('provider')}
            />
          `}
          ${view === 'diff' && !diffChanged && !captureChanged && (
            baseMode !== 'auto' && !baseEntry
              ? missingSelection(missingBase ? 'base' : 'capture')
              : html`
                <${PromptDiffView}
                  key=${diffId}
                  diffObs=${compareBaseRef !== null ? diffObs : null}
                  selectedTurn=${activeTurn}
                  compareBaseRef=${compareBaseRef}
                />
              `
          )}
          ${view === 'assembled' && capture !== null && (capture.assembled === null
            ? html`<div className="kp-empty">이 턴은 추가 맥락을 남기지 않았습니다.</div>`
            : html`<pre className="mono kpt-pre" tabIndex=${0} role="region" aria-label="조립된 추가 맥락 원문" data-testid="keeper-prompt-assembled">${capture.assembled}</pre>`)}
          ${view === 'assembled' && activeTurn.indexEntry === null && html`
            <div className="kp-empty" data-testid="keeper-prompt-assembled-uncaptured">
              <p>현재 캡처 목록에서 추가 맥락 본문을 확인할 수 없습니다.</p>
              ${providerObs.kind === 'value' && html`
                <button
                  type="button"
                  className="btn-ghost btn-sm"
                  data-testid="keeper-prompt-open-provider"
                  onClick=${() => inspect('provider')}
                >
                  제공자 요청 메시지 보기 →
                </button>
              `}
            </div>
          `}
          ${view === 'system' && html`<${CurrentConstitution} />`}
          ${view === 'system' && capture !== null && (capture.system_prompt === null
            ? html`<div className="kp-empty">이 턴은 system prompt를 남기지 않았습니다.</div>`
            : html`<pre className="mono kpt-pre" tabIndex=${0} role="region" aria-label="시스템 프롬프트 원문" data-testid="keeper-prompt-system">${capture.system_prompt}</pre>`)}
          ${view === 'system' && activeTurn.indexEntry === null && activeTurnRef !== null && html`
            <${ProviderSystemPromptFallback}
              keeper=${keeperName}
              turnRef=${activeTurnRef}
              providerObs=${providerObs}
            />
          `}
          ${view === 'provider' && activeTurnRef !== null && html`
            <${ProviderView} keeper=${keeperName} turnRef=${activeTurnRef} obs=${providerObs} />
          `}
        `}
      </div>
    </section>
  `
}

export function KeeperPromptTab({
  keeperName,
  ownership,
}: {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}) {
  const session = authSession.value
  if (session.kind === 'probing') {
    return html`
      <section className="kp-scroll-pane" data-keeper-tab="prompt" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}>
        <div className="kp-card" data-testid="keeper-prompt-session-probing" role="status">
          <h3>${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}</h3>
          <p>세션 권한을 확인하는 중입니다…</p>
        </div>
      </section>
    `
  }
  if (!canAccessKeeperPrivateContent(ownership, session)) {
    if (isPersonKeeper(ownership)) {
      return html`
        <section className="kp-scroll-pane" data-keeper-tab="prompt" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}>
          <div className="kp-card" data-testid="keeper-prompt-owner-only" role="status">
            <h3>${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}</h3>
            <p>개인 Keeper가 받은 프롬프트와 제공자 요청은 소유자 전용입니다.</p>
          </div>
        </section>
      `
    }
    if (!isOperatorKeeper(ownership)) {
      return html`
        <section className="kp-scroll-pane" data-keeper-tab="prompt" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}>
          <div className="kp-card" data-testid="keeper-prompt-ownership-unknown" role="status">
            <h3>${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}</h3>
            <p>Keeper 소유권을 확인할 수 없어 프롬프트와 Provider 요청 조회가 차단되었습니다.</p>
          </div>
        </section>
      `
    }
    return html`
      <section className="kp-scroll-pane" data-keeper-tab="prompt" aria-label=${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}>
        <div className="kp-card" data-testid="keeper-prompt-admin-locked" role="status">
          <h3>${resolveCopy(KEEPER_SEGMENT_COPY.prompt)}</h3>
          <p>Keeper가 받은 프롬프트와 제공자 요청은 관리자 세션에서 볼 수 있습니다.</p>
        </div>
      </section>
    `
  }
  return html`<${KeeperPromptView} key=${`${sessionEpoch.value}:${keeperName}`} keeperName=${keeperName} ownership=${ownership} />`
}
