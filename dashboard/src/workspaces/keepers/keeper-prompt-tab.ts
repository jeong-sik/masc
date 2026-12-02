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
 *   each turn with context-window occupancy, 4-segment prompt cache metrics,
 *   latency, and digest fallback for turns predating prompt capture.
 * - `GET /provider-input?turn_ref=` + `/provider-input/part` inspect the
 *   selected turn's last provider request on demand.
 */

import './keeper-prompt-tab.css'
import { html } from 'htm/preact'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
  type Observed,
} from '../../core'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { USAGE_SCOPE_LABELS } from '../../components/common/turn-usage-scope'
import { turnContextWindow } from '../../lib/turn-context-window'
import { canAccessKeeperChat, canAccessKeeperPrivateContent, isOperatorKeeper, isPersonKeeper } from './keeper-access'
import type { KeeperOwnership } from './types'
import type { ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import type { TurnRecordRow, TurnRecordsResponse } from '../../api/dashboard-turn-records'
import { computePromptCacheSegments } from './keeper-debug-companion'
import {
  computeTurnCacheHit,
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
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
  PROMPT_BLOCK_IDS,
  type BlockChangeBadge,
  type BlockDestination,
  type BlockDiff,
  type CarrierDiff,
  type DiffHunk,
  type IndexDiffSummary,
  type PromptBlockId,
  type PromptCapture,
  type PromptCaptureIndexEntry,
  type PromptCaptureIndexPage,
  type PromptDiff,
} from './prompt-capture-wire'

/** What each injection site carries (`Prompt_block_id`, `keeper_context_assembly.ml`). */
const BLOCK_NAMES: Readonly<Record<PromptBlockId, { readonly label: string; readonly what: string }>> = {
  keeper_instructions: { label: 'Keeper 지시문', what: '렌더한 Keeper 기본 지시문. System observation 을 붙이기 전이에요' },
  dynamic_context: { label: '턴 맥락', what: '이어 받기 스냅샷, skill 경로, worktree, 턴 지시, 최근 실패 기억 같은 나머지 맥락' },
  active_goals: { label: '진행 중 Goal', what: 'Goal 스냅샷과 지금 기준·측정값' },
  direct_input_source: { label: '직접 작업 출처', what: '받아들인 직접 작업의 출처. 권한을 주지 않아요' },
  completion_authority: { label: '완료 승인 기록', what: 'Task 승인·거절 사건과 그 연결 키' },
  goals_awaiting_proof: { label: '증명 기다리는 Goal', what: '검증자가 판정 중인(Verifying) Goal' },
  constitution_amendments: { label: '세계 조항', what: 'System 을 렌더한 뒤 바뀐 조항, 또는 그 턴이 실은 지금 조항 전체' },
  temporal_summary: { label: '시간 요약', what: '공유 맥락의 시간 요약' },
  memory_os_recall: { label: 'Memory 회상', what: 'Memory OS 가 이 턴에 꺼낸 사실' },
  librarian_working_context: { label: '사서 작업 맥락', what: '작은 작업 맥락 자료 색인' },
  recalled_memory: { label: '불러온 기억', what: '회상 판정이 가져온 기억 본문' },
  recalled_memory_status: { label: '회상 판정', what: '판정 결과, 그 턴, 가져온 id' },
  operator_note: { label: '운영자 메모', what: '운영자가 이 Keeper 에게 남긴 메모' },
  skill_compositions: { label: 'Skill 조합', what: '이 턴의 도구에 실린 조합 Skill 이름' },
  arrived_stimuli: { label: '턴 중 도착', what: '턴이 시작된 뒤 큐에 들어온 항목. 도구 결과 뒤 라운드에만 실려요' },
}

const MEMORY_BLOCK_IDS: ReadonlySet<PromptBlockId> = new Set([
  'memory_os_recall',
  'recalled_memory',
  'recalled_memory_status',
  'librarian_working_context',
])

const BLOCK_TONE_COUNT = 5

function blockToneIndex(id: PromptBlockId): number {
  return PROMPT_BLOCK_IDS.indexOf(id) % BLOCK_TONE_COUNT
}

type View = 'blocks' | 'diff' | 'system' | 'assembled' | 'provider'
type BlockFilter = 'all' | 'memory' | 'system' | 'extra' | 'changed'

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
}

interface TimelineTurn {
  readonly turnRef: string
  readonly traceId: string
  readonly absoluteTurn: number
  readonly ts: number
  readonly indexEntry: PromptCaptureIndexEntry | null
  readonly turnRow: TurnRecordRow | null
  readonly prevCapturedRef: string | null
  readonly indexDelta: IndexDiffSummary | null
  readonly turnDiffCounts: TurnDiffCounts | null
}

const LIMIT_STEPS = [60, 180, 500] as const
type TurnLimit = (typeof LIMIT_STEPS)[number]

const indexKey = (keeper: string, limit: number) => `keeper:${keeper}:prompt-captures:${limit}`
const turnRecordsKey = (keeper: string, limit: number) => keeperTurnRecordsCacheKey(keeper, limit)
const captureKey = (keeper: string, turnRef: string) => `keeper:${keeper}:prompt-capture:${turnRef}`
const diffKey = (keeper: string, fromRef: string, toRef: string) => `keeper:${keeper}:prompt-diff:${fromRef}->${toRef}`
const providerKey = (keeper: string, turnRef: string) => `keeper:${keeper}:provider-input:${turnRef}`

function loadIndex(keeper: string, limit: number, reason: 'mount' | 'manual') {
  return resourceCache.fetch<PromptCaptureIndexPage>(
    indexKey(keeper, limit),
    (signal) => fetchKeeperPromptCapturesApi(keeper, limit, signal),
    { ttlMs: 30_000, topics: ['keeper-prompt'], reason },
  )
}

function loadTurnRecords(keeper: string, limit: number, reason: 'mount' | 'manual') {
  return resourceCache.fetch<TurnRecordsResponse>(
    turnRecordsKey(keeper, limit),
    () => fetchKeeperTurnRecordsApi(keeper, limit),
    { ttlMs: 30_000, topics: ['keeper_turn', 'keeper_turns', 'keeper-prompt'], reason },
  )
}

function loadCapture(keeper: string, turnRef: string, reason: 'mount' | 'manual') {
  return resourceCache.fetch<PromptCapture>(
    captureKey(keeper, turnRef),
    (signal) => fetchKeeperPromptCaptureApi(keeper, turnRef, signal),
    { ttlMs: 60_000, topics: ['keeper-prompt'], reason },
  )
}

function loadDiff(keeper: string, fromRef: string, toRef: string, reason: 'mount' | 'manual') {
  return resourceCache.fetch<PromptDiff>(
    diffKey(keeper, fromRef, toRef),
    (signal) => fetchKeeperPromptDiffApi(keeper, fromRef, toRef, signal),
    { ttlMs: 60_000, topics: ['keeper-prompt'], reason },
  )
}

function loadProviderInput(keeper: string, turnRef: string, reason: 'mount' | 'manual') {
  return resourceCache.fetch<ProviderInputSnapshot>(
    providerKey(keeper, turnRef),
    (signal) => fetchKeeperProviderInputApi(keeper, turnRef, signal),
    { ttlMs: 30_000, topics: ['keeper-prompt'], reason },
  )
}

function buildTimeline(
  indexEntries: readonly PromptCaptureIndexEntry[],
  turnRows: readonly TurnRecordRow[],
): readonly TimelineTurn[] {
  const byRef = new Map<string, { indexEntry: PromptCaptureIndexEntry | null; turnRow: TurnRecordRow | null }>()
  for (const entry of indexEntries) {
    byRef.set(entry.turn_ref, { indexEntry: entry, turnRow: null })
  }
  for (const row of turnRows) {
    const existing = byRef.get(row.record.turn_ref)
    if (existing) existing.turnRow = row
    else byRef.set(row.record.turn_ref, { indexEntry: null, turnRow: row })
  }
  const ordered = [...byRef.entries()]
    .map(([turnRef, pair]) => {
      const traceId = pair.indexEntry?.trace_id ?? pair.turnRow!.record.trace_id
      const absoluteTurn = pair.indexEntry?.absolute_turn ?? pair.turnRow!.record.absolute_turn
      const ts = pair.indexEntry?.captured_at ?? pair.turnRow!.record.ts
      return { turnRef, traceId, absoluteTurn, ts, ...pair }
    })
    .sort((a, b) => (b.ts !== a.ts ? b.ts - a.ts : b.absoluteTurn - a.absoluteTurn))

  const capturedEntries = ordered.filter((t): t is typeof t & { indexEntry: PromptCaptureIndexEntry } => t.indexEntry !== null)
  return ordered.map((item) => {
    const capIdx = capturedEntries.findIndex((c) => c.turnRef === item.turnRef)
    let prevCaptured: PromptCaptureIndexEntry | null = null
    if (capIdx >= 0) {
      const sameTraceOlder = capturedEntries.slice(capIdx + 1).find((c) => c.traceId === item.traceId)
      prevCaptured = (sameTraceOlder ?? capturedEntries[capIdx + 1])?.indexEntry ?? null
    }
    const indexDelta =
      item.indexEntry !== null && prevCaptured !== null
        ? compareIndexEntries(prevCaptured, item.indexEntry)
        : null
    const recordDiff = item.turnRow?.diff_vs_prev ?? null
    const turnDiffCounts: TurnDiffCounts | null =
      indexDelta !== null
        ? { added: indexDelta.added, removed: indexDelta.removed, changed: indexDelta.changed }
        : recordDiff !== null
          ? {
              added: recordDiff.added.length,
              removed: recordDiff.removed.length,
              changed: recordDiff.changed.length,
            }
          : null
    return {
      ...item,
      prevCapturedRef: prevCaptured?.turn_ref ?? null,
      indexDelta,
      turnDiffCounts,
    }
  })
}

function formatShortTime(tsSec: number): string {
  if (!Number.isFinite(tsSec) || tsSec <= 0) return '—'
  return new Date(tsSec * 1000).toLocaleTimeString('ko-KR', { hour12: false, hour: '2-digit', minute: '2-digit', second: '2-digit' })
}

function formatBytes(n: number): string {
  return `${n.toLocaleString('en-US')} bytes`
}

function formatSignedBytes(delta: number): string {
  if (delta === 0) return '0 B'
  return `${delta > 0 ? '+' : ''}${delta.toLocaleString('en-US')} B`
}

function partLabel(part: ProviderInputPart): string {
  switch (part.kind) {
    case 'system_prompt':
      return 'System prompt'
    case 'message':
      return `message · ${part.role}`
    case 'tool_schema':
      return `tool · ${part.name}`
  }
}

function providerSummary(obs: Observed<ProviderInputSnapshot>): string {
  switch (obs.kind) {
    case 'value': {
      const count = (kind: ProviderInputPart['kind']) => obs.data.parts.filter((p) => p.kind === kind).length
      return `${obs.data.wire.provider}/${obs.data.wire.model} · system ${count('system_prompt')} · message ${count('message')} · tool ${count('tool_schema')} · ${obs.data.wire.bodyBytes.toLocaleString('en-US')} bytes`
    }
    case 'loading':
      return '불러오는 중…'
    case 'absent':
    case 'unreported':
      return '이 턴의 요청 기록이 없어요'
    case 'failed':
      return '읽지 못했어요'
  }
}

function TurnTimeline({
  turns,
  selectedTurnRef,
  compareBaseRef,
  compareBaseMode,
  capturedTurns,
  nextLimit,
  loadingMore,
  onLoadMore,
  onSelectTurn,
  onChangeCompareBase,
}: {
  readonly turns: readonly TimelineTurn[]
  readonly selectedTurnRef: string | null
  readonly compareBaseRef: string | null
  readonly compareBaseMode: 'auto' | string
  readonly capturedTurns: readonly TimelineTurn[]
  readonly nextLimit: TurnLimit | null
  readonly loadingMore: boolean
  readonly onLoadMore: () => void
  readonly onSelectTurn: (turnRef: string) => void
  readonly onChangeCompareBase: (mode: 'auto' | string) => void
}) {
  const handleKeyDown = (e: KeyboardEvent) => {
    if (turns.length === 0) return
    const idx = Math.max(0, turns.findIndex((t) => t.turnRef === selectedTurnRef))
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
    <div class="kpt-timeline-section">
      <div class="kpt-timeline-bar">
        <span class="kpt-timeline-title">
          턴 타임라인 (${turns.length}턴 · 캡처 ${capturedTurns.length}건)
          <span class="kpt-note-muted">← 최신 · 이전 턴 →</span>
        </span>
        <div class="kpt-compare-controls">
          ${(loadingMore || nextLimit !== null) && html`
            <button
              type="button"
              class="kpt-filter-pill"
              data-testid="keeper-prompt-load-more"
              disabled=${loadingMore}
              onClick=${onLoadMore}
            >
              ${loadingMore ? '이전 턴 불러오는 중…' : `이전 턴 더 보기 (${nextLimit}턴)`}
            </button>
          `}
          ${capturedTurns.length >= 2 && html`
            <label class="kpt-compare-controls">
              <span>비교 기준:</span>
              <select
                class="kpt-compare-select"
                data-testid="keeper-prompt-compare-select"
                aria-label="비교 기준 턴"
                value=${compareBaseMode}
                onChange=${(e: Event) => onChangeCompareBase((e.currentTarget as HTMLSelectElement).value)}
              >
                <option value="auto">자동 (직전 캡처 턴)</option>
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
        class="kpt-timeline"
        role="listbox"
        tabindex="0"
        aria-label="턴 히스토리 타임라인"
        data-testid="keeper-prompt-timeline"
        onKeyDown=${handleKeyDown}
      >
        ${turns.map((t) => {
          const isSelected = t.turnRef === selectedTurnRef
          const isBase = t.turnRef === compareBaseRef && !isSelected
          const fill = t.turnRow ? turnContextWindow(t.turnRow.record).percent : null
          const cacheHit = computeTurnCacheHit(t.turnRow?.record ?? null)
          const latency = t.turnRow?.record.request_latency_ms
          const delta = t.turnDiffCounts
          const hasChanges = delta !== null && (delta.added > 0 || delta.removed > 0 || delta.changed > 0)
          return html`
            <button
              key=${t.turnRef}
              type="button"
              role="option"
              aria-selected=${isSelected ? 'true' : 'false'}
              data-testid="keeper-prompt-turn-chip"
              data-turn-ref=${t.turnRef}
              class=${`kpt-turn-chip ${isSelected ? 'is-selected' : ''} ${isBase ? 'is-base' : ''} ${t.indexEntry === null ? 'is-uncaptured' : ''}`}
              onClick=${() => onSelectTurn(t.turnRef)}
            >
              <div class="kpt-turn-chip-top">
                <span class="kpt-turn-num">#${t.absoluteTurn}</span>
                <span class="kpt-turn-time">${formatShortTime(t.ts)}</span>
              </div>
              <div class="kpt-turn-meta">
                ${fill !== null && html`<span class="kpt-badge" data-tone="info">Ctx ${Math.round(fill)}%</span>`}
                ${cacheHit !== null && html`
                  <span
                    class="kpt-badge"
                    data-testid="keeper-prompt-turn-cache-hit"
                    data-tone=${turnCacheHitPromptBadgeTone(cacheHit.hitPct)}
                    title=${formatTurnCacheHitTooltip(cacheHit)}
                  >
                    ${formatTurnCacheHitChipLabel(cacheHit)}
                  </span>
                `}
                ${latency !== undefined && html`<span>${Math.round(latency)}ms</span>`}
                ${t.indexEntry === null && html`<span class="kpt-badge" data-tone="unchanged">캡처 없음</span>`}
              </div>
              <div class="kpt-turn-meta">
                ${isBase && html`<span class="kpt-badge" data-tone="info">비교 기준</span>`}
                ${delta !== null && (hasChanges
                  ? html`
                      ${delta.added > 0 && html`<span class="kpt-badge" data-tone="added">+${delta.added}</span>`}
                      ${delta.removed > 0 && html`<span class="kpt-badge" data-tone="removed">-${delta.removed}</span>`}
                      ${delta.changed > 0 && html`<span class="kpt-badge" data-tone="changed">~${delta.changed}</span>`}
                    `
                  : html`<span class="kpt-badge" data-tone="unchanged">동일</span>`)}
              </div>
            </button>
          `
        })}
      </div>
    </div>
  `
}

function TurnContextStrip({
  turnRow,
  capture,
}: {
  readonly turnRow: TurnRecordRow | null
  readonly capture: PromptCapture | null
}) {
  const record = turnRow?.record ?? null
  if (record === null && capture === null) return null

  const ctx = record ? turnContextWindow(record) : null
  const cacheSegs = computePromptCacheSegments(record)
  const turnHit = computeTurnCacheHit(record)
  const displayHitPct = cacheSegs.cacheHitPct ?? turnHit?.hitPct ?? null
  const cacheKnown = cacheSegs.total !== null
  const cacheW = cacheKnown && cacheSegs.total > 0 ? cacheSegs.total : 1
  const segReadW = cacheKnown ? (cacheSegs.cacheRead / cacheW) * 100 : 0
  const segCreateW = cacheKnown ? (cacheSegs.cacheCreate / cacheW) * 100 : 0
  const segUncachedW = cacheKnown ? (cacheSegs.uncachedInput / cacheW) * 100 : 0
  const segOutputW = cacheKnown ? (cacheSegs.output / cacheW) * 100 : 0

  const memoryBlocks: readonly { readonly id: PromptBlockId; readonly bytes: number }[] =
    capture !== null
      ? capture.blocks.filter((b) => MEMORY_BLOCK_IDS.has(b.id)).map((b) => ({ id: b.id, bytes: b.bytes }))
      : record !== null
        ? record.blocks.filter((b) => MEMORY_BLOCK_IDS.has(b.block)).map((b) => ({ id: b.block, bytes: b.bytes }))
        : []
  const memoryBytes = memoryBlocks.reduce((sum, b) => sum + b.bytes, 0)
  const fillPct = ctx?.percent ?? null
  const fillLevel = fillPct !== null && fillPct >= 90 ? 'high' : fillPct !== null && fillPct >= 75 ? 'warn' : 'normal'

  return html`
    <div class="kpt-ctx-strip" data-testid="keeper-prompt-context-strip">
      ${record !== null && html`
        <div class="kpt-ctx-box">
          <div class="kpt-ctx-head">
            <span>Context Window</span>
            <span>${fillPct !== null ? `${Math.round(fillPct)}%` : '미상'}</span>
          </div>
          ${fillPct !== null && html`
            <div class="kpt-meter" role="progressbar" aria-label="컨텍스트 윈도우 사용률" aria-valuenow=${Math.round(fillPct)} aria-valuemin="0" aria-valuemax="100">
              <div class="kpt-meter-fill" data-level=${fillLevel} style=${{ width: `${Math.min(100, Math.max(0, fillPct))}%` }} />
            </div>
          `}
          <div class="kpt-ctx-sub">
            <span>입력 ${record.input_tokens?.toLocaleString('en-US') ?? '미상'} / ${ctx?.window?.toLocaleString('en-US') ?? '미상'} tok</span>
            <span>출력 ${record.output_tokens?.toLocaleString('en-US') ?? '미상'} tok</span>
            ${record.request_latency_ms !== undefined && html`<span>지연 ${Math.round(record.request_latency_ms)}ms</span>`}
            ${record.selected_model && html`<span class="mono">${record.selected_model}</span>`}
          </div>
        </div>
        <div class="kpt-ctx-box">
          <div class="kpt-ctx-head">
            <span>Prompt Cache</span>
            <span
              class="kpt-badge"
              data-tone=${displayHitPct !== null ? turnCacheHitPromptBadgeTone(displayHitPct) : 'unchanged'}
              title=${turnHit ? formatTurnCacheHitTooltip(turnHit) : undefined}
            >
              ${displayHitPct !== null
                ? `Hit ${displayHitPct}%${cacheSegs.cacheHitPct === null && turnHit?.scope === 'turn_total' ? ' · 턴' : ''}`
                : 'Hit 미상'}
            </span>
          </div>
          ${cacheKnown
            ? html`
                <svg class="kp-svg-bar" role="img" viewBox="0 0 100 10" preserveAspectRatio="none" aria-label="프롬프트 캐시 4구간 막대">
                  <rect x="0" y="0" width="100" height="10" class="kp-seg-bg" />
                  <rect x="0" y="0" width=${segReadW} height="10" class="kp-seg-cache-read" />
                  <rect x=${segReadW} y="0" width=${segCreateW} height="10" class="kp-seg-cache-create" />
                  <rect x=${segReadW + segCreateW} y="0" width=${segUncachedW} height="10" class="kp-seg-uncached" />
                  <rect x=${segReadW + segCreateW + segUncachedW} y="0" width=${segOutputW} height="10" class="kp-seg-output" />
                </svg>
              `
            : html`<span class="kpt-note-muted">${USAGE_SCOPE_LABELS[record.usage_scope]}</span>`}
          <div class="kpt-ctx-sub">
            <span>Read ${cacheSegs.cacheRead?.toLocaleString('en-US') ?? '미상'}</span>
            <span>Write ${cacheSegs.cacheCreate?.toLocaleString('en-US') ?? '미상'}</span>
            <span>Uncached ${cacheSegs.uncachedInput?.toLocaleString('en-US') ?? '미상'}</span>
          </div>
        </div>
      `}
      ${(capture !== null || record !== null) && html`
        <div class="kpt-ctx-box">
          <div class="kpt-ctx-head">
            <span>회상·기억 블록</span>
            <span class="kpt-badge" data-tone=${memoryBlocks.length > 0 ? 'info' : 'unchanged'}>
              ${memoryBlocks.length}개 · ${memoryBytes.toLocaleString('en-US')} B
            </span>
          </div>
          <div class="kpt-ctx-sub">
            ${memoryBlocks.length === 0
              ? html`<span>이 턴에 실린 기억 회상 블록 없음</span>`
              : memoryBlocks.map((b) => html`
                  <span key=${b.id}>${BLOCK_NAMES[b.id].label} (${b.bytes.toLocaleString('en-US')} B)</span>
                `)}
          </div>
        </div>
      `}
    </div>
  `
}

function Composition({ blocks }: { readonly blocks: readonly { readonly id: PromptBlockId; readonly bytes: number }[] }) {
  const total = blocks.reduce((sum, b) => sum + b.bytes, 0)
  if (total === 0) return null
  return html`
    <div class="kpt-composition" data-testid="keeper-prompt-composition" role="img" aria-label="블록별 바이트 비율">
      ${blocks.map((b, i) => html`
        <span
          key=${`${i}:${b.id}`}
          class="kpt-comp-seg"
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
  const box = (testid: string, title: string, body: string) => html`
    <div class="kp-kv-box kpt-flow-box" data-testid=${testid}>
      <div class="kpt-flow-title">${title}</div>
      <div class="kpt-note">${body}</div>
    </div>
  `
  const arrow = html`<span class="kpt-flow-arrow" aria-hidden="true">→</span>`
  return html`
    <div class="kpt-flow" data-testid="keeper-prompt-flow">
      <div class="kpt-flow-col">
        <div class="kpt-flow-row">
          ${box('keeper-prompt-flow-system-blocks', `블록 ${toSystem.count}개`, formatBytes(toSystem.bytes))}
          ${arrow}
          ${box(
            'keeper-prompt-flow-system',
            'System prompt',
            capture.system_prompt === null ? '없음' : formatBytes(new TextEncoder().encode(capture.system_prompt).length),
          )}
        </div>
        <div class="kpt-flow-row">
          ${box('keeper-prompt-flow-extra-blocks', `블록 ${toExtra.count}개`, formatBytes(toExtra.bytes))}
          ${arrow}
          ${box('keeper-prompt-flow-extra', '추가 맥락', capture.assembled === null ? '없음' : formatBytes(capture.assembled_bytes))}
        </div>
      </div>
      ${arrow}
      ${box('keeper-prompt-flow-provider', '이 턴의 마지막 Provider 요청', providerSummary(providerObs))}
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
  if (capture.blocks.length === 0) return html`<div class="kp-empty">이 턴에 기록된 블록이 없어요.</div>`

  const activeFilter: BlockFilter = filter === 'changed' && indexDelta === null ? 'all' : filter

  const filtered = capture.blocks.filter((b) => {
    const dest = b.destination
    if (activeFilter === 'memory') return MEMORY_BLOCK_IDS.has(b.id)
    if (activeFilter === 'system') return dest === 'system_prompt'
    if (activeFilter === 'extra') return dest === 'extra_context'
    if (activeFilter === 'changed') {
      const badge = indexDelta?.byBlock.get(b.id)?.status
      return badge !== undefined && badge !== 'unchanged'
    }
    return true
  })

  const memCount = capture.blocks.filter((b) => MEMORY_BLOCK_IDS.has(b.id)).length
  const changedCount = indexDelta ? indexDelta.added + indexDelta.changed : 0

  return html`
    <div class="kpt-stack-col">
      <div class="kpt-filter-row" role="group" aria-label="블록 필터">
        <button type="button" class=${`kpt-filter-pill ${activeFilter === 'all' ? 'is-active' : ''}`} onClick=${() => onChangeFilter('all')}>
          전체 (${capture.blocks.length})
        </button>
        <button
          type="button"
          data-testid="keeper-prompt-filter-memory"
          class=${`kpt-filter-pill ${activeFilter === 'memory' ? 'is-active' : ''}`}
          onClick=${() => onChangeFilter('memory')}
        >
          기억·회상 (${memCount})
        </button>
        <button type="button" class=${`kpt-filter-pill ${activeFilter === 'system' ? 'is-active' : ''}`} onClick=${() => onChangeFilter('system')}>
          System prompt
        </button>
        <button type="button" class=${`kpt-filter-pill ${activeFilter === 'extra' ? 'is-active' : ''}`} onClick=${() => onChangeFilter('extra')}>
          추가 맥락
        </button>
        ${indexDelta !== null && html`
          <button
            type="button"
            data-testid="keeper-prompt-filter-changed"
            class=${`kpt-filter-pill ${activeFilter === 'changed' ? 'is-active' : ''}`}
            onClick=${() => onChangeFilter('changed')}
          >
            변경됨만 (${changedCount})
          </button>
        `}
        ${indexDelta !== null && indexDelta.removed > 0 && html`
          <button type="button" class="kpt-filter-pill" onClick=${onOpenDiff}>
            제거된 블록 ${indexDelta.removed}개 보기 →
          </button>
        `}
      </div>
      ${filtered.length === 0
        ? html`<div class="kp-empty">선택한 필터에 해당하는 블록이 없어요.</div>`
        : html`
            <ol class="kpt-block-list">
              ${filtered.map((b) => {
                const idx = capture.blocks.indexOf(b)
                const change = indexDelta?.byBlock.get(b.id)
                return html`
                  <li key=${`${idx}:${b.id}`} data-testid="keeper-prompt-block">
                    <details>
                      <summary class="kpt-block-summary">
                        <span class="kpt-block-dot" data-tone=${blockToneIndex(b.id)} aria-hidden="true" />
                        <strong class="kpt-block-title">${idx + 1}. ${BLOCK_NAMES[b.id].label}</strong>
                        <span class="mono kpt-block-id">${b.id}</span>
                        <span class="kpt-note">
                          ${b.bytes.toLocaleString('en-US')} bytes${total > 0 ? ` · ${Math.round((b.bytes / total) * 100)}%` : ''}
                        </span>
                        <span data-testid="keeper-prompt-block-destination" class="kpt-note-muted">
                          → ${DESTINATION_LABELS[b.destination]}
                        </span>
                        ${change && change.status !== 'unchanged' && html`
                          <span class="kpt-badge" data-tone=${change.status}>
                            ${CHANGE_STATUS_LABELS[change.status]} ${formatSignedBytes(change.deltaBytes)}
                          </span>
                        `}
                        <span class="kpt-note-muted">${BLOCK_NAMES[b.id].what}</span>
                      </summary>
                      ${b.text === ''
                        ? html`<div class="kp-empty">비어 있어요.</div>`
                        : html`<pre class="mono kpt-pre">${b.text}</pre>`}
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
    return html`<div class="kp-empty" data-testid="keeper-prompt-record-blocks">이 턴에 기록된 프롬프트 블록 메타데이터가 없어요.</div>`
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
    <div class="kpt-stack-col" data-testid="keeper-prompt-record-blocks">
      <div class="kpt-filter-row">
        <span class="kpt-note">
          프롬프트 캡처 이전 턴이라 블록 본문은 저장되지 않았고, Turn Record 에 남은 블록 크기·다이제스트 목록을 표시해요.
        </span>
        <button type="button" class="kpt-filter-pill" onClick=${onOpenSystem}>
          System prompt 보기 →
        </button>
        <button type="button" class="kpt-filter-pill" onClick=${onOpenProvider}>
          Provider 요청 보기 →
        </button>
      </div>
      <div class="kpt-filter-row" role="group" aria-label="블록 필터">
        <button type="button" class=${`kpt-filter-pill ${activeFilter === 'all' ? 'is-active' : ''}`} onClick=${() => onChangeFilter('all')}>
          전체 (${blocks.length})
        </button>
        <button
          type="button"
          data-testid="keeper-prompt-filter-memory"
          class=${`kpt-filter-pill ${activeFilter === 'memory' ? 'is-active' : ''}`}
          onClick=${() => onChangeFilter('memory')}
        >
          기억·회상 (${memCount})
        </button>
        ${diffVsPrev !== null && html`
          <button
            type="button"
            data-testid="keeper-prompt-filter-changed"
            class=${`kpt-filter-pill ${activeFilter === 'changed' ? 'is-active' : ''}`}
            onClick=${() => onChangeFilter('changed')}
          >
            변경됨만 (${changedCount})
          </button>
        `}
        ${diffVsPrev !== null && diffVsPrev.removed.length > 0 && html`
          <button type="button" class="kpt-filter-pill" onClick=${onOpenDiff}>
            제거된 블록 ${diffVsPrev.removed.length}개 보기 →
          </button>
        `}
      </div>
      ${filtered.length === 0
        ? html`<div class="kp-empty">선택한 필터에 해당하는 블록이 없어요.</div>`
        : html`
            <ol class="kpt-block-list">
              ${filtered.map((b) => {
                const idx = blocks.indexOf(b)
                const change = diffByBlock.get(b.block)
                return html`
                  <li key=${`${idx}:${b.block}`} data-testid="keeper-prompt-record-block">
                    <div class="kpt-block-summary kpt-block-summary--static">
                      <span class="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                      <strong class="kpt-block-title">${idx + 1}. ${BLOCK_NAMES[b.block].label}</strong>
                      <span class="mono kpt-block-id">${b.block}</span>
                      <span class="kpt-note">
                        ${b.bytes.toLocaleString('en-US')} bytes${total > 0 ? ` · ${Math.round((b.bytes / total) * 100)}%` : ''}
                      </span>
                      <span class="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                      ${change !== undefined && html`
                        <span class="kpt-badge" data-tone=${change.status}>
                          ${change.status === 'added'
                            ? `추가됨 +${change.deltaBytes.toLocaleString('en-US')} B`
                            : `변경됨 ${formatSignedBytes(change.deltaBytes)}`}
                        </span>
                      `}
                      <span class="kpt-note-muted">${BLOCK_NAMES[b.block].what}</span>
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
  if (hunks.length === 0) return html`<div class="kp-empty">본문 줄 차이가 없어요.</div>`
  return html`
    <div class="kpt-diff-hunks mono">
      ${hunks.map((hunk, hIdx) => html`
        <div key=${hIdx}>
          <div class="kpt-hunk-head">
            @@ -${hunk.old_start},${hunk.old_count} +${hunk.new_start},${hunk.new_count} @@
          </div>
          ${hunk.lines.map((line, lIdx) => {
            const oldNum = line.kind === 'added' ? '' : String(line.old_line)
            const newNum = line.kind === 'removed' ? '' : String(line.new_line)
            const mark = line.kind === 'added' ? '+' : line.kind === 'removed' ? '-' : ' '
            return html`
              <div key=${lIdx} class="kpt-diff-line" data-kind=${line.kind}>
                <span class="kpt-diff-ln">${oldNum}</span>
                <span class="kpt-diff-ln">${newNum}</span>
                <span class="kpt-diff-mark">${mark}</span>
                <span>${line.text}</span>
              </div>
            `
          })}
        </div>
      `)}
    </div>
  `
}

function CarrierDiffCard({ title, diff }: { readonly title: string; readonly diff: CarrierDiff }) {
  if (diff.status === 'both_absent' || diff.status === 'same') return null
  const label =
    diff.status === 'added'
      ? `추가됨 +${diff.to_bytes.toLocaleString('en-US')} B (+${diff.added_lines}줄)`
      : diff.status === 'removed'
        ? `제거됨 -${diff.from_bytes.toLocaleString('en-US')} B (-${diff.removed_lines}줄)`
        : `변경됨 ${formatSignedBytes(diff.delta_bytes)} (+${diff.added_lines}/-${diff.removed_lines}줄)`
  return html`
    <details class="kpt-diff-card">
      <summary class="kpt-diff-card-head">
        <strong>${title}</strong>
        <span class="kpt-badge" data-tone=${diff.status}>${label}</span>
      </summary>
      <${HunksView} hunks=${diff.hunks} />
    </details>
  `
}

function BlockDiffCard({ item, defaultOpen }: { readonly item: BlockDiff; readonly defaultOpen: boolean }) {
  const meta = BLOCK_NAMES[item.id]
  if (item.status === 'unchanged') {
    return html`
      <div class="kpt-diff-card" data-testid="keeper-prompt-diff-block" data-status="unchanged">
        <div class="kpt-diff-card-head">
          <span class="kpt-block-dot" data-tone=${blockToneIndex(item.id)} aria-hidden="true" />
          <strong>${meta.label}</strong>
          <span class="mono kpt-block-id">${item.id}</span>
          <span class="kpt-badge" data-tone="unchanged">동일 · ${item.bytes.toLocaleString('en-US')} B</span>
          <span class="kpt-note-muted">→ ${DESTINATION_LABELS[item.destination]}</span>
        </div>
      </div>
    `
  }

  const badgeText =
    item.status === 'added'
      ? `추가됨 +${item.to_bytes.toLocaleString('en-US')} B (+${item.added_lines}줄)`
      : item.status === 'removed'
        ? `제거됨 -${item.from_bytes.toLocaleString('en-US')} B (-${item.removed_lines}줄)`
        : `변경됨 ${formatSignedBytes(item.delta_bytes)} (+${item.added_lines}/-${item.removed_lines}줄)`

  const destNote =
    item.status === 'changed' && item.from_destination !== item.to_destination
      ? `캐리어 이동: ${DESTINATION_LABELS[item.from_destination]} → ${DESTINATION_LABELS[item.to_destination]}`
      : item.status === 'added'
        ? `→ ${DESTINATION_LABELS[item.to_destination]}`
        : item.status === 'removed'
          ? `이전: ${DESTINATION_LABELS[item.from_destination]}`
          : `→ ${DESTINATION_LABELS[item.to_destination]}`

  return html`
    <details class="kpt-diff-card" open=${defaultOpen} data-testid="keeper-prompt-diff-block" data-status=${item.status}>
      <summary class="kpt-diff-card-head">
        <span class="kpt-block-dot" data-tone=${blockToneIndex(item.id)} aria-hidden="true" />
        <strong>${meta.label}</strong>
        <span class="mono kpt-block-id">${item.id}</span>
        <span class="kpt-badge" data-tone=${item.status}>${badgeText}</span>
        <span class="kpt-note-muted">${destNote}</span>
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
      <div class="kpt-diff-wrap" data-testid="keeper-prompt-diff-fallback">
        <p class="kpt-note">이 턴에는 프롬프트 본문 캡처가 없어 Turn Record 다이제스트 변화만 표시해요.</p>
        ${fallback === null
          ? html`<div class="kp-empty">비교할 직전 Turn Record 차이가 없어요.</div>`
          : html`
              <div class="kpt-diff-summary">
                <div class="kpt-diff-stats">
                  <span class="kpt-badge" data-tone="added">추가됨 ${fallback.added.length}</span>
                  <span class="kpt-badge" data-tone="removed">제거됨 ${fallback.removed.length}</span>
                  <span class="kpt-badge" data-tone="changed">변경됨 ${fallback.changed.length}</span>
                </div>
              </div>
              ${isEmptyFallback
                ? html`<div class="kp-empty">직전 턴과 모든 프롬프트 블록 다이제스트가 동일해요.</div>`
                : html`
                    ${fallback.added.map((b, idx) => html`
                      <div key=${`added:${idx}:${b.block}`} class="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="added">
                        <div class="kpt-diff-card-head">
                          <span class="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[b.block].label}</strong>
                          <span class="mono kpt-block-id">${b.block}</span>
                          <span class="kpt-badge" data-tone="added">
                            추가됨 +${b.bytes.toLocaleString('en-US')} B
                          </span>
                          <span class="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                        </div>
                      </div>
                    `)}
                    ${fallback.removed.map((b, idx) => html`
                      <div key=${`removed:${idx}:${b.block}`} class="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="removed">
                        <div class="kpt-diff-card-head">
                          <span class="kpt-block-dot" data-tone=${blockToneIndex(b.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[b.block].label}</strong>
                          <span class="mono kpt-block-id">${b.block}</span>
                          <span class="kpt-badge" data-tone="removed">
                            제거됨 -${b.bytes.toLocaleString('en-US')} B
                          </span>
                          <span class="mono kpt-note-muted" title=${b.digest}>${b.digest.slice(0, 12)}</span>
                        </div>
                      </div>
                    `)}
                    ${fallback.changed.map((c, idx) => html`
                      <div key=${`changed:${idx}:${c.next.block}`} class="kpt-diff-card" data-testid="keeper-prompt-diff-fallback-block" data-status="changed">
                        <div class="kpt-diff-card-head">
                          <span class="kpt-block-dot" data-tone=${blockToneIndex(c.next.block)} aria-hidden="true" />
                          <strong>${BLOCK_NAMES[c.next.block].label}</strong>
                          <span class="mono kpt-block-id">${c.next.block}</span>
                          <span class="kpt-badge" data-tone="changed">
                            변경됨 ${c.prev.bytes.toLocaleString('en-US')} B → ${c.next.bytes.toLocaleString('en-US')} B (${formatSignedBytes(c.next.bytes - c.prev.bytes)})
                          </span>
                          <span class="mono kpt-note-muted" title=${`${c.prev.digest} → ${c.next.digest}`}>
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
    return html`<div class="kp-empty">비교할 이전 캡처 턴이 없어요.</div>`
  }
  if (diffObs.kind === 'loading') return html`<div class="kp-empty">턴 비교 Diff 계산 중…</div>`
  if (diffObs.kind === 'absent' || diffObs.kind === 'unreported') {
    return html`<div class="kp-empty">선택한 두 턴의 비교 데이터를 찾지 못했어요.</div>`
  }
  if (diffObs.kind === 'failed') {
    return html`<div class="ap-error" role="alert">턴 비교 Diff 를 읽지 못했어요: ${diffObs.error.message}</div>`
  }

  const diff = diffObs.data
  const visibleBlocks = showUnchanged
    ? diff.blocks
    : diff.blocks.filter((b) => b.status !== 'unchanged')

  return html`
    <div class="kpt-diff-wrap" data-testid="keeper-prompt-diff-view">
      <div class="kpt-diff-summary">
        <div class="kpt-diff-stats">
          <span class="mono">${diff.from_turn_ref} → ${diff.to_turn_ref}</span>
          <span class="kpt-badge" data-tone=${diff.summary.delta_bytes > 0 ? 'added' : diff.summary.delta_bytes < 0 ? 'removed' : 'unchanged'}>
            ${formatSignedBytes(diff.summary.delta_bytes)}
          </span>
          <span class="kpt-badge" data-tone="added">추가됨 ${diff.summary.blocks_added}</span>
          <span class="kpt-badge" data-tone="removed">제거됨 ${diff.summary.blocks_removed}</span>
          <span class="kpt-badge" data-tone="changed">변경됨 ${diff.summary.blocks_changed}</span>
          <span class="kpt-badge" data-tone="unchanged">동일 ${diff.summary.blocks_unchanged}</span>
        </div>
        ${diff.summary.blocks_unchanged > 0 && html`
          <button
            type="button"
            class="kpt-filter-pill"
            onClick=${() => setShowUnchanged((v) => !v)}
          >
            ${showUnchanged ? '동일 블록 숨기기' : `동일 블록 ${diff.summary.blocks_unchanged}개 표시`}
          </button>
        `}
      </div>
      <${CarrierDiffCard} title="System prompt 전체 변화" diff=${diff.system_prompt} />
      <${CarrierDiffCard} title="추가 맥락 (assembled) 전체 변화" diff=${diff.assembled} />
      ${visibleBlocks.length === 0
        ? html`<div class="kp-empty">두 턴의 모든 프롬프트 블록이 완전히 동일해요.</div>`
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

function ProviderParts({ keeper, turnRef, provider }: { readonly keeper: string; readonly turnRef: string; readonly provider: ProviderInputSnapshot }) {
  const held = useRef(new Map<number, PartText>())
  const [texts, setTexts] = useState<ReadonlyMap<number, PartText>>(held.current)
  const put = (index: number, value: PartText) => {
    held.current = new Map(held.current).set(index, value)
    setTexts(held.current)
  }
  const open = async (part: ProviderInputPart) => {
    const current = held.current.get(part.index)
    if (current !== undefined && current.kind !== 'failed') return
    put(part.index, { kind: 'loading' })
    const res = await fetchKeeperProviderInputPartApi(keeper, turnRef, part)
    put(part.index, res.ok ? { kind: 'text', text: res.value } : { kind: 'failed', why: res.error.message })
  }
  return html`
    <div class="kpt-stack-col">
      <div class="kpt-note">${provider.wire.provider}/${provider.wire.model} · ${provider.wire.httpCodec} · ${provider.runtimeProfile}</div>
      <div class="kpt-note">이 턴의 마지막 요청이에요. 도구를 쓴 턴이면 도구 결과 뒤 라운드라서 블록을 다 싣지 않았을 수 있어요.</div>
      ${provider.parts.map((part) => {
        const state = texts.get(part.index)
        return html`
          <details
            key=${part.index}
            data-testid="keeper-prompt-part"
            onToggle=${(e: Event) => {
              if ((e.currentTarget as HTMLDetailsElement).open) void open(part)
            }}
          >
            <summary class="kpt-block-summary">
              <span class="mono kpt-block-title">#${part.index} ${partLabel(part)}</span>
              <span class="kpt-note">${part.bytes.toLocaleString('en-US')} bytes</span>
            </summary>
            ${state?.kind === 'loading' && html`<div class="kp-empty">불러오는 중…</div>`}
            ${state?.kind === 'failed' && html`<div class="ap-error" role="alert">읽지 못했어요: ${state.why}</div>`}
            ${state?.kind === 'text' && html`<pre class="mono kpt-pre">${state.text}</pre>`}
          </details>
        `
      })}
    </div>
  `
}

function ProviderView({ keeper, turnRef, obs }: { readonly keeper: string; readonly turnRef: string; readonly obs: Observed<ProviderInputSnapshot> }) {
  switch (obs.kind) {
    case 'value':
      return html`<${ProviderParts} key=${turnRef} keeper=${keeper} turnRef=${turnRef} provider=${obs.data} />`
    case 'loading':
      return html`<div class="kp-empty">불러오는 중…</div>`
    case 'absent':
    case 'unreported':
      return html`<div class="kp-empty" data-testid="keeper-prompt-provider-absent">이 턴의 Provider 요청 기록이 없어요${obs.reason === undefined ? '.' : `: ${obs.reason}`}</div>`
    case 'failed':
      return html`<div class="ap-error" role="alert">이 턴의 Provider 요청을 읽지 못했어요: ${obs.error.message}</div>`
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
      return html`<div class="kp-empty">Provider 요청에서 System prompt 를 불러오는 중…</div>`
    case 'absent':
    case 'unreported':
      return html`
        <div class="kp-empty" data-testid="keeper-prompt-system-fallback-absent">
          이 턴의 프롬프트 캡처와 Provider 요청 기록이 모두 없어 System prompt 를 표시할 수 없어요${providerObs.reason === undefined ? '.' : `: ${providerObs.reason}`}
        </div>
      `
    case 'failed':
      return html`<div class="ap-error" role="alert">이 턴의 Provider 요청을 읽지 못했어요: ${providerObs.error.message}</div>`
    case 'value': {
      if (sysPart === null || cacheKey === null) {
        return html`<div class="kp-empty" data-testid="keeper-prompt-system-fallback-absent">이 턴의 Provider 요청에 system_prompt 파트가 없어요.</div>`
      }
      const state = entries.get(cacheKey)
      if (state === undefined || state.kind === 'loading') {
        return html`<div class="kp-empty">Provider 요청에서 System prompt (#${sysPart.index}) 를 불러오는 중…</div>`
      }
      if (state.kind === 'failed') {
        return html`
          <div class="kpt-stack-col">
            <div class="ap-error" role="alert">Provider 요청에서 System prompt 를 읽지 못했어요: ${state.why}</div>
            <div>
              <button
                type="button"
                class="kpt-filter-pill"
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
        <div class="kpt-stack-col">
          <div class="kpt-note">
            프롬프트 캡처 이전 턴이라 이 턴의 마지막 Provider 요청(#${sysPart.index} System prompt · ${sysPart.bytes.toLocaleString('en-US')} bytes)에서 복원해 표시해요.
          </div>
          ${state.text === ''
            ? html`<div class="kp-empty">이 턴의 system prompt 가 비어 있어요.</div>`
            : html`<pre class="mono kpt-pre" data-testid="keeper-prompt-system-fallback">${state.text}</pre>`}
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

  const [trackedKeeper, setTrackedKeeper] = useState(keeperName)
  const [limit, setLimit] = useState<TurnLimit>(LIMIT_STEPS[0])
  const [prevLimit, setPrevLimit] = useState<TurnLimit | null>(null)
  const [selectedTurnRef, setSelectedTurnRef] = useState<string | null>(null)
  const [compareBaseMode, setCompareBaseMode] = useState<'auto' | string>('auto')
  const [view, setView] = useState<View>('blocks')
  const [blockFilter, setBlockFilter] = useState<BlockFilter>('all')

  const keeperMismatch = trackedKeeper !== keeperName
  const activeLimit: TurnLimit = keeperMismatch ? LIMIT_STEPS[0] : limit
  const activePrevLimit: TurnLimit | null = keeperMismatch ? null : prevLimit

  useEffect(() => {
    if (trackedKeeper === keeperName) return
    setTrackedKeeper(keeperName)
    setLimit(LIMIT_STEPS[0])
    setPrevLimit(null)
    setSelectedTurnRef(null)
    setCompareBaseMode('auto')
    setView('blocks')
    setBlockFilter('all')
  }, [keeperName, trackedKeeper])

  const rawIndexObs = resourceCache.observe<PromptCaptureIndexPage>(indexKey(keeperName, activeLimit)).value
  const rawTurnsObs = resourceCache.observe<TurnRecordsResponse>(turnRecordsKey(keeperName, activeLimit)).value
  const prevIndexObs =
    activePrevLimit !== null
      ? resourceCache.observe<PromptCaptureIndexPage>(indexKey(keeperName, activePrevLimit)).value
      : null
  const prevTurnsObs =
    activePrevLimit !== null
      ? resourceCache.observe<TurnRecordsResponse>(turnRecordsKey(keeperName, activePrevLimit)).value
      : null

  const indexExpandFailed =
    activePrevLimit !== null && rawIndexObs.kind === 'failed' && prevIndexObs?.kind === 'value'
  const turnsExpandFailed =
    allowTokenRead && activePrevLimit !== null && rawTurnsObs.kind === 'failed' && prevTurnsObs?.kind === 'value'
  const expandFailed = indexExpandFailed || turnsExpandFailed

  const effectiveIndexObs =
    activePrevLimit !== null
    && prevIndexObs !== null
    && (rawIndexObs.kind === 'loading' || (rawIndexObs.kind === 'failed' && prevIndexObs.kind === 'value'))
      ? prevIndexObs
      : rawIndexObs
  const effectiveTurnsObs =
    activePrevLimit !== null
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
    if (prevLimit !== null && !keeperMismatch && indexSettled && turnsSettled) {
      setPrevLimit(null)
    }
  }, [prevLimit, keeperMismatch, indexSettled, turnsSettled])

  useEffect(() => {
    if (keeperMismatch) return
    void loadIndex(keeperName, limit, 'mount')
    if (allowTokenRead) void loadTurnRecords(keeperName, limit, 'mount')
  }, [keeperName, epoch, allowTokenRead, limit, keeperMismatch])

  const indexEntries = effectiveIndexObs.kind === 'value' ? effectiveIndexObs.data.entries : []
  const turnRows = allowTokenRead && effectiveTurnsObs.kind === 'value' ? effectiveTurnsObs.data.entries : []

  const timeline = useMemo(() => buildTimeline(indexEntries, turnRows), [indexEntries, turnRows])
  const capturedTurns = useMemo(() => timeline.filter((t) => t.indexEntry !== null), [timeline])

  const limitIdx = LIMIT_STEPS.indexOf(activeLimit)
  const candidateNextLimit: TurnLimit | null =
    limitIdx >= 0 && limitIdx + 1 < LIMIT_STEPS.length ? LIMIT_STEPS[limitIdx + 1]! : null
  const isLoadingMore =
    activePrevLimit !== null && (rawIndexObs.kind === 'loading' || (allowTokenRead && rawTurnsObs.kind === 'loading'))
  const nextLimit: TurnLimit | null = expandFailed
    ? activeLimit
    : candidateNextLimit !== null && (indexEntries.length >= activeLimit || turnRows.length >= activeLimit)
      ? candidateNextLimit
      : null

  const handleLoadMore = () => {
    if (isLoadingMore || keeperMismatch) return
    if (expandFailed) {
      if (rawIndexObs.kind === 'failed') void loadIndex(keeperName, activeLimit, 'manual')
      if (allowTokenRead && rawTurnsObs.kind === 'failed') void loadTurnRecords(keeperName, activeLimit, 'manual')
      return
    }
    if (nextLimit === null) return
    setPrevLimit(activeLimit)
    setLimit(nextLimit)
  }

  const activeTurn = useMemo(() => {
    if (timeline.length === 0) return null
    if (!keeperMismatch && selectedTurnRef !== null) {
      const found = timeline.find((t) => t.turnRef === selectedTurnRef)
      if (found) return found
    }
    return capturedTurns[0] ?? timeline[0] ?? null
  }, [timeline, capturedTurns, selectedTurnRef, keeperMismatch])

  const activeTurnRef = activeTurn?.turnRef ?? null

  const compareBaseRef = useMemo(() => {
    if (activeTurn === null || activeTurn.indexEntry === null) return null
    if (!keeperMismatch && compareBaseMode !== 'auto') {
      const explicit = capturedTurns.find((t) => t.turnRef === compareBaseMode && t.turnRef !== activeTurn.turnRef)
      if (explicit) return explicit.turnRef
    }
    return activeTurn.prevCapturedRef
  }, [activeTurn, compareBaseMode, capturedTurns, keeperMismatch])

  const activeIndexDelta = useMemo(() => {
    if (!activeTurn?.indexEntry || !compareBaseRef) return null
    const baseEntry = capturedTurns.find((t) => t.turnRef === compareBaseRef)?.indexEntry ?? null
    return baseEntry ? compareIndexEntries(baseEntry, activeTurn.indexEntry) : null
  }, [activeTurn, compareBaseRef, capturedTurns])

  const captureObs = resourceCache.observe<PromptCapture>(captureKey(keeperName, activeTurnRef ?? '')).value
  const providerObs = resourceCache.observe<ProviderInputSnapshot>(providerKey(keeperName, activeTurnRef ?? '')).value
  const diffObs = resourceCache.observe<PromptDiff>(diffKey(keeperName, compareBaseRef ?? '', activeTurnRef ?? '')).value

  useEffect(() => {
    if (!keeperMismatch && activeTurn !== null && activeTurn.indexEntry !== null) {
      void loadCapture(keeperName, activeTurn.turnRef, 'mount')
    }
  }, [keeperName, activeTurn?.turnRef, activeTurn?.indexEntry !== null, epoch, keeperMismatch])

  useEffect(() => {
    if (!keeperMismatch && activeTurnRef !== null) {
      void loadProviderInput(keeperName, activeTurnRef, 'mount')
    }
  }, [keeperName, activeTurnRef, epoch, keeperMismatch])

  useEffect(() => {
    if (!keeperMismatch && view === 'diff' && activeTurn?.indexEntry !== null && compareBaseRef !== null && activeTurnRef !== null) {
      void loadDiff(keeperName, compareBaseRef, activeTurnRef, 'mount')
    }
  }, [keeperName, view, compareBaseRef, activeTurnRef, activeTurn?.indexEntry !== null, epoch, keeperMismatch])

  const capture = activeTurn?.indexEntry !== null && captureObs.kind === 'value' ? captureObs.data : null

  const handleRefresh = async () => {
    if (keeperMismatch) return
    const [idx, turns] = await Promise.all([
      loadIndex(keeperName, activeLimit, 'manual'),
      allowTokenRead ? loadTurnRecords(keeperName, activeLimit, 'manual') : Promise.resolve(null),
    ])
    const idxEntries = idx.kind === 'value' ? idx.data.entries : []
    const turnEntries = allowTokenRead && turns !== null && turns.kind === 'value' ? turns.data.entries : []
    const targetRef =
      activeTurnRef
      ?? idxEntries[0]?.turn_ref
      ?? turnEntries[0]?.record.turn_ref
      ?? null
    if (targetRef !== null) {
      const hasCapture = idxEntries.some((e) => e.turn_ref === targetRef)
      const tasks: Promise<unknown>[] = [loadProviderInput(keeperName, targetRef, 'manual')]
      if (hasCapture) {
        tasks.push(loadCapture(keeperName, targetRef, 'manual'))
        if (view === 'diff' && compareBaseRef !== null && compareBaseRef !== targetRef) {
          const baseHasCapture = idxEntries.some((e) => e.turn_ref === compareBaseRef)
          if (baseHasCapture) {
            tasks.push(loadDiff(keeperName, compareBaseRef, targetRef, 'manual'))
          }
        }
      }
      await Promise.all(tasks)
    }
  }

  const isInitialLoading =
    timeline.length === 0
    && (effectiveIndexObs.kind === 'loading' || (allowTokenRead && effectiveTurnsObs.kind === 'loading'))

  const showTurnsError =
    allowTokenRead && rawTurnsObs.kind === 'failed' && prevTurnsObs?.kind !== 'value'

  const showNotCaptured =
    timeline.length === 0
    && !(allowTokenRead && (rawTurnsObs.kind === 'loading' || rawTurnsObs.kind === 'failed'))
    && (effectiveIndexObs.kind === 'absent'
      || (effectiveIndexObs.kind === 'value' && effectiveIndexObs.data.entries.length === 0))

  const notCapturedMessage =
    effectiveIndexObs.kind === 'absent' && effectiveIndexObs.reason?.trim().toLowerCase() === 'not found'
      ? '아직 조립한 턴이 없거나 실행 중인 서버 빌드가 /prompt-captures 경로를 지원하지 않아요.'
      : `아직 조립한 턴이 없어요${effectiveIndexObs.kind === 'absent' && effectiveIndexObs.reason ? `: ${effectiveIndexObs.reason}` : '.'}`

  const showUnreported =
    timeline.length === 0
    && !(allowTokenRead && (rawTurnsObs.kind === 'loading' || rawTurnsObs.kind === 'failed'))
    && effectiveIndexObs.kind === 'unreported'

  const expandErrorMessages: string[] = []
  if (indexExpandFailed && rawIndexObs.kind === 'failed') {
    expandErrorMessages.push(`프롬프트 히스토리(${rawIndexObs.error.message})`)
  }
  if (turnsExpandFailed && rawTurnsObs.kind === 'failed') {
    expandErrorMessages.push(`턴 기록(${rawTurnsObs.error.message})`)
  }

  return html`
    <section class="kp-scroll-pane" data-keeper-tab="prompt" aria-label="Keeper 프롬프트">
      <div class="kp-card kpt-card">
        <div class="kp-card-head">
          <h3>프롬프트 & 컨텍스트 타임머신 · ${keeperName}</h3>
          <${RefreshButton} onRefresh=${handleRefresh} />
        </div>

        ${isInitialLoading && html`<div class="kp-empty">턴 프롬프트 히스토리를 불러오는 중…</div>`}
        ${effectiveIndexObs.kind === 'failed' && html`<div class="ap-error" role="alert">프롬프트 히스토리를 읽지 못했어요: ${effectiveIndexObs.error.message}</div>`}
        ${expandFailed && html`
          <div class="ap-error" role="alert" data-testid="keeper-prompt-expand-error">
            이전 턴(${activeLimit}턴)을 더 불러오지 못했어요: ${expandErrorMessages.join(' · ')}. 기존 ${activePrevLimit}턴 목록을 유지해요.
          </div>
        `}
        ${showTurnsError && html`
          <div class="ap-error" role="alert" data-testid="keeper-prompt-turns-error">
            턴 기록(/turn-records)을 읽지 못했어요: ${rawTurnsObs.error.message}
          </div>
        `}
        ${showNotCaptured && html`
          <div class="kp-empty" data-testid="keeper-prompt-not-captured">
            ${notCapturedMessage}
          </div>
        `}
        ${showUnreported && html`
          <div class="kp-empty">서버가 이 Keeper 의 프롬프트를 알려 주지 않았어요${effectiveIndexObs.reason ? `: ${effectiveIndexObs.reason}` : '.'}</div>
        `}

        ${timeline.length > 0 && activeTurn !== null && html`
          <${TurnTimeline}
            turns=${timeline}
            selectedTurnRef=${activeTurn.turnRef}
            compareBaseRef=${compareBaseRef}
            compareBaseMode=${compareBaseMode}
            capturedTurns=${capturedTurns}
            nextLimit=${nextLimit}
            loadingMore=${isLoadingMore}
            onLoadMore=${handleLoadMore}
            onSelectTurn=${(ref: string) => setSelectedTurnRef(ref)}
            onChangeCompareBase=${(mode: 'auto' | string) => setCompareBaseMode(mode)}
          />

          <div class="kpt-head-meta">
            <strong>Turn #${activeTurn.absoluteTurn}</strong>
            <span>· ${new Date(activeTurn.ts * 1000).toLocaleString('ko-KR')}</span>
            <span class="mono">· ${activeTurn.turnRef}</span>
            ${compareBaseRef !== null && html`
              <span class="kpt-badge" data-tone="info">비교 기준: ${compareBaseRef}</span>
            `}
            ${effectiveIndexObs.kind === 'value' && effectiveIndexObs.data.skipped_rows > 0 && html`
              <span class="kpt-badge" data-tone="changed">손상 행 ${effectiveIndexObs.data.skipped_rows}건 건너뜀</span>
            `}
          </div>

          <${TurnContextStrip} turnRow=${activeTurn.turnRow} capture=${capture} />

          ${activeTurn.indexEntry !== null && captureObs.kind === 'loading' && html`<div class="kp-empty">선택한 턴(#${activeTurn.absoluteTurn}) 프롬프트를 불러오는 중…</div>`}
          ${activeTurn.indexEntry !== null && captureObs.kind === 'failed' && html`
            <div class="ap-error" role="alert">프롬프트를 읽지 못했어요: ${captureObs.error.message}</div>
          `}
          ${activeTurn.indexEntry === null && html`
            <div class="kp-empty" data-testid="keeper-prompt-turn-uncaptured">
              Turn #${activeTurn.absoluteTurn} 은 프롬프트 캡처가 저장되기 전 턴이에요. 컨텍스트 수치, Turn Record 블록 요약·다이제스트 차이, Provider 요청을 확인할 수 있어요.
            </div>
          `}

          ${capture !== null && html`
            <${Flow} capture=${capture} providerObs=${providerObs} />
            <${Composition} blocks=${capture.blocks} />
          `}
          ${activeTurn.indexEntry === null && activeTurn.turnRow !== null && activeTurn.turnRow.record.blocks.length > 0 && html`
            <${Composition}
              blocks=${activeTurn.turnRow.record.blocks.map((b) => ({ id: b.block, bytes: b.bytes }))}
            />
          `}

          <div class="kpt-controls-row">
            <div class="ap-viewseg kpt-viewseg" role="group" aria-label="프롬프트 보기 선택">
              ${VIEWS.map(([id, label]) => html`
                <button
                  key=${id}
                  type="button"
                  data-view=${id}
                  aria-pressed=${view === id}
                  class=${`ap-viewbtn ${view === id ? 'on' : ''}`}
                  onClick=${() => setView(id)}
                >
                  ${label}
                </button>
              `)}
            </div>
          </div>

          ${view === 'blocks' && capture !== null && html`
            <${Blocks}
              capture=${capture}
              indexDelta=${activeIndexDelta}
              filter=${blockFilter}
              onChangeFilter=${setBlockFilter}
              onOpenDiff=${() => setView('diff')}
            />
          `}
          ${view === 'blocks' && activeTurn.indexEntry === null && html`
            <${TurnRecordBlocks}
              turnRow=${activeTurn.turnRow}
              filter=${blockFilter}
              onChangeFilter=${setBlockFilter}
              onOpenDiff=${() => setView('diff')}
              onOpenSystem=${() => setView('system')}
              onOpenProvider=${() => setView('provider')}
            />
          `}
          ${view === 'diff' && html`
            <${PromptDiffView}
              diffObs=${compareBaseRef !== null ? diffObs : null}
              selectedTurn=${activeTurn}
              compareBaseRef=${compareBaseRef}
            />
          `}
          ${view === 'assembled' && capture !== null && (capture.assembled === null
            ? html`<div class="kp-empty">이 턴은 추가 맥락을 남기지 않았어요.</div>`
            : html`<pre class="mono kpt-pre" data-testid="keeper-prompt-assembled">${capture.assembled}</pre>`)}
          ${view === 'assembled' && activeTurn.indexEntry === null && html`
            <div class="kp-empty" data-testid="keeper-prompt-assembled-uncaptured">
              <p>프롬프트 캡처 이전 턴이라 별도 추가 맥락(assembled) 본문은 저장되지 않았어요.</p>
              ${providerObs.kind === 'value' && html`
                <button
                  type="button"
                  class="kpt-filter-pill"
                  data-testid="keeper-prompt-open-provider"
                  onClick=${() => setView('provider')}
                >
                  Provider 요청 메시지 보기 →
                </button>
              `}
            </div>
          `}
          ${view === 'system' && capture !== null && (capture.system_prompt === null
            ? html`<div class="kp-empty">이 턴은 system prompt 를 남기지 않았어요.</div>`
            : html`<pre class="mono kpt-pre" data-testid="keeper-prompt-system">${capture.system_prompt}</pre>`)}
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
      <section class="kp-scroll-pane" data-keeper-tab="prompt" aria-label="Keeper 프롬프트">
        <div class="kp-card" data-testid="keeper-prompt-session-probing" role="status">
          <h3>Prompt · ${keeperName}</h3>
          <p>세션 권한을 확인하는 중입니다…</p>
        </div>
      </section>
    `
  }
  if (!canAccessKeeperPrivateContent(ownership, session)) {
    if (isPersonKeeper(ownership)) {
      return html`
        <section class="kp-scroll-pane" data-keeper-tab="prompt" aria-label="Keeper 프롬프트">
          <div class="kp-card" data-testid="keeper-prompt-owner-only" role="status">
            <h3>Prompt · ${keeperName}</h3>
            <p>개인 Keeper 가 받은 프롬프트와 Provider 요청은 소유자 전용입니다.</p>
          </div>
        </section>
      `
    }
    if (!isOperatorKeeper(ownership)) {
      return html`
        <section class="kp-scroll-pane" data-keeper-tab="prompt" aria-label="Keeper 프롬프트">
          <div class="kp-card" data-testid="keeper-prompt-ownership-unknown" role="status">
            <h3>Prompt · ${keeperName}</h3>
            <p>Keeper 소유권을 확인할 수 없어 프롬프트와 Provider 요청 조회가 차단되었습니다.</p>
          </div>
        </section>
      `
    }
    return html`
      <section class="kp-scroll-pane" data-keeper-tab="prompt" aria-label="Keeper 프롬프트">
        <div class="kp-card" data-testid="keeper-prompt-admin-locked" role="status">
          <h3>Prompt · ${keeperName}</h3>
          <p>Keeper 가 받은 프롬프트와 Provider 요청은 관리자 세션에서 볼 수 있어요.</p>
        </div>
      </section>
    `
  }
  return html`<${KeeperPromptView} key=${`${sessionEpoch.value}:${keeperName}`} keeperName=${keeperName} ownership=${ownership} />`
}
