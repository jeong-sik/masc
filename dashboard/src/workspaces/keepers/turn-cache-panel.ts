import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { formatSharePercent } from '../../lib/format-metrics'
import { html } from '../../lib/html'
import type { PromptCapture } from './prompt-capture-wire'
import { type CachePoint, describeCachePoint, promptCacheReading } from './prompt-cache-reading'
import { turnCacheHitPromptBadgeTone } from './turn-cache-hit'

function tokens(value: number): string {
  return value.toLocaleString('ko-KR')
}

/** The percentage and bar have the same scope and denominator. With no
 * write count the rest of the input stays unclassified. */
function CacheInputBar({ hit }: { readonly hit: CachePoint }) {
  return html`
    <svg
      className="kpt-cache-bar" role="meter" aria-label="입력 토큰 중 캐시 읽기"
      aria-valuemin="0" aria-valuenow=${hit.cacheRead} aria-valuemax=${hit.inputTokens}
      aria-valuetext=${describeCachePoint(hit)}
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

function RequestReading({ point, edge }: { readonly point: CachePoint; readonly edge: 'first' | 'last' }) {
  return html`
    <div className="kpt-request-reading" data-request=${edge} title=${describeCachePoint(point)}>
      <span>${point.label}</span>
      <data value=${point.hitPct}>${formatSharePercent(point.hitPct)}</data>
      <span>${tokens(point.cacheRead)} / ${tokens(point.inputTokens)} tok</span>
    </div>
  `
}

function unknownReason(record: TurnRecordEntry): string {
  switch (record.input_provenance) {
    case 'context_estimate': return '압축 후 추정치는 캐시 비율 계산에서 제외합니다.'
    case 'agent_held_context': return '세션 보유량만으로 캐시 비율을 계산할 수 없습니다.'
    case 'measured_request':
      if (record.input_tokens === 0) return '측정된 입력이 0토큰입니다.'
      return '같은 범위의 입력과 캐시 읽기 수치가 필요합니다.'
    case undefined: return '요청별 입력 사용량이 보고되지 않았습니다.'
  }
}

export function TurnCachePanel({ record, clientCache }: {
  readonly record: TurnRecordEntry
  readonly clientCache?: PromptCapture['client_cache']
}) {
  const { main, aggregate, first, last, note } = promptCacheReading(record, clientCache)
  return html`
    <div className="kpt-ctx-box" data-testid="keeper-cache-panel" data-turn-ref=${record.turn_ref}>
      <div className="kpt-ctx-head">
        <span>Prompt Cache</span>
        <span className="kpt-badge" data-tone=${main ? turnCacheHitPromptBadgeTone(main.hitPct) : 'unchanged'}
          title=${main ? describeCachePoint(main) : undefined}>
          ${main === null ? '읽기 미상' : aggregate
            ? html`읽기 <data value=${main.hitPct}>${formatSharePercent(main.hitPct)}</data>`
            : `읽기 ${formatSharePercent(main.hitPct)}`}
        </span>
      </div>
      ${main ? html`
        <div className="kpt-ctx-sub">
          <strong>${main.label}</strong>
          <span>읽기 ${tokens(main.cacheRead)} / 입력 ${tokens(main.inputTokens)} tok</span>
        </div>
        <${CacheInputBar} hit=${main} />
        <div className="kpt-ctx-sub">
          ${main.cacheCreate !== null && main.uncachedInput !== null
            ? html`<span>쓰기 ${tokens(main.cacheCreate)}</span><span>미캐시 입력 ${tokens(main.uncachedInput)}</span>`
            : html`<span>읽기 외 ${tokens(main.inputTokens - main.cacheRead)} tok</span><span>쓰기 미보고</span>`}
        </div>
        ${(first || last) && html`
          <div className="kpt-client-reading">
            ${first && html`<${RequestReading} point=${first} edge="first" />`}
            ${last && html`<${RequestReading} point=${last} edge="last" />`}
          </div>
        `}
      ` : html`<span className="kpt-note-muted">${unknownReason(record)}</span>`}
      ${note && html`<span role="note" className="kpt-note-muted">${note}</span>`}
    </div>
  `
}
