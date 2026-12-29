import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { USAGE_SCOPE_LABELS } from '../../components/common/turn-usage-scope'
import { formatSharePercent } from '../../lib/format-metrics'
import { html } from '../../lib/html'
import type { PromptCapture } from './prompt-capture-wire'
import {
  cacheReadPercent,
  computeTurnCacheHit,
  formatTurnCacheHitTooltip,
  measuredCacheCounts,
  turnCacheHitPromptBadgeTone,
  type TurnCacheHitMetric,
} from './turn-cache-hit'

function tokens(value: number | null | undefined): string {
  return value?.toLocaleString('en-US') ?? '미상'
}

function scope(record: TurnRecordEntry): string {
  if (record.usage_scope !== 'per_request') return USAGE_SCOPE_LABELS[record.usage_scope]
  switch (record.input_provenance) {
    case 'measured_request': return '마지막 보고 요청'
    case 'agent_held_context': return '세션 보유량'
    case 'context_estimate': return '컨텍스트 추정치'
    case undefined: return '입력 출처 미상'
  }
}

/** Draw in input tokens, so the read segment and the percentage always
 * have the same denominator. With no write count the rest stays unclassified. */
function CacheInputBar({ hit }: { readonly hit: TurnCacheHitMetric }) {
  return html`
    <svg
      className="kpt-cache-bar" role="meter" aria-label="입력 토큰 중 캐시 읽기"
      aria-valuemin="0" aria-valuenow=${hit.cacheRead} aria-valuemax=${hit.inputTokens}
      aria-valuetext=${formatTurnCacheHitTooltip(hit)}
      viewBox=${`0 0 ${hit.inputTokens} 1`} preserveAspectRatio="none"
    >
      <rect width=${hit.cacheRead} height="1" className="kpt-cache-read" />
      ${hit.cacheCreate !== null && hit.uncachedInput !== null && html`
        <rect x=${hit.cacheRead} width=${hit.cacheCreate} height="1" className="kpt-cache-create" />
        <rect x=${hit.cacheRead + hit.cacheCreate} width=${hit.uncachedInput} height="1" className="kpt-cache-uncached" />
      `}
    </svg>
  `
}

const unresolvedReasons = {
  baseline_missing: '세션의 직전 누적값이 없어 증가분을 계산할 수 없습니다.',
  counter_regressed: '세션 누적값이 줄어 증가분을 계산할 수 없습니다.',
  invalid_observation: '클라이언트가 보고한 사용량을 검증하지 못했습니다.',
  scope_unavailable: '클라이언트 사용량의 집계 범위를 알 수 없습니다.',
}

function ClientReading({ record, reading }: {
  readonly record: TurnRecordEntry
  readonly reading: PromptCapture['client_cache']
}) {
  if (reading?.state === 'unresolved') {
    return html`<span role="note" className="kpt-note-muted kpt-client-reading">${unresolvedReasons[reading.reason]}</span>`
  }
  if (reading?.state !== 'measured') {
    return reading?.state === 'unreadable'
      ? html`<span className="kpt-note-muted">클라이언트 사용량을 확인할 수 없습니다.</span>`
      : null
  }
  if (reading.runtime_id !== record.runtime_profile) return html`<span className="kpt-note-muted">클라이언트와 턴 기록의 런타임이 다릅니다.</span>`
  if (reading.scope === 'client_turn' && record.usage_scope === 'turn_total') return null
  const pct = cacheReadPercent(reading.cache_read_input_tokens, reading.input_tokens)
  const label = reading.scope === 'conversation_delta' ? '세션 증가분' : '클라이언트 턴 합계'
  return html`
    <div className="kpt-ctx-sub kpt-client-reading">
      <span>${label} · ${pct === null ? '미상' : html`<data value=${pct}>${formatSharePercent(pct)}</data>`}</span>
      <span>읽기 ${tokens(reading.cache_read_input_tokens)} / 입력 ${tokens(reading.input_tokens)} tok</span>
    </div>
  `
}

export function TurnCachePanel({ record, clientCache }: {
  readonly record: TurnRecordEntry
  readonly clientCache?: PromptCapture['client_cache']
}) {
  const hit = computeTurnCacheHit(record)
  const measured = hit ?? measuredCacheCounts(record)
  return html`
    <div className="kpt-ctx-box" data-testid="keeper-cache-panel" data-turn-ref=${record.turn_ref}>
      <div className="kpt-ctx-head">
        <span>Prompt Cache</span>
        <span
          className="kpt-badge"
          data-tone=${hit ? turnCacheHitPromptBadgeTone(hit.hitPct) : 'unchanged'}
          title=${hit ? formatTurnCacheHitTooltip(hit) : undefined}
        >
          ${hit ? `Hit ${formatSharePercent(hit.hitPct)}` : 'Hit 미상'}
        </span>
      </div>
      <div className="kpt-ctx-sub">
        <span>${scope(record)}</span>
        <span>읽기 ${tokens(record.cache_read_input_tokens)} / 입력 ${tokens(record.input_tokens)} tok</span>
      </div>
      ${hit && html`<${CacheInputBar} hit=${hit} />`}
      <div className="kpt-ctx-sub">
        <span>쓰기 ${tokens(record.cache_creation_input_tokens)}</span>
        <span>미캐시 입력 ${tokens(measured?.uncachedInput)}</span>
      </div>
      <${ClientReading} record=${record} reading=${clientCache} />
    </div>
  `
}
