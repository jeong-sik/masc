import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { formatSharePercent } from '../../lib/format-metrics'
import { html } from '../../lib/html'
import { BLOCK_NAMES } from './keeper-prompt-blocks'
import type { AcpDelivery, ClaudeDelivery, CodexResume, CodexStart, PromptCacheReading } from './prompt-capture-wire'
import { blockActionLabel, type CachePoint, describeCachePoint, promptCacheReading } from './prompt-cache-reading'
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
    case undefined:
      switch (record.usage_scope) {
        case 'turn_total': return record.input_tokens === 0
          ? '턴 전체 입력이 0토큰입니다.' : '같은 턴의 입력 합계와 캐시 읽기 합계가 필요합니다.'
        case 'per_request': return '요청별 입력 사용량이 보고되지 않았습니다.'
        case 'conversation_cumulative': return '대화 누계에서 이 턴의 캐시 비율을 구할 수 없습니다.'
        case 'unavailable': return '사용량의 집계 범위를 확인할 수 없습니다.'
      }
  }
}

const startExplanation: Record<CodexStart, string> = {
  ephemeral_thread: '세션을 저장하지 않는 실행 방식입니다.',
  no_saved_thread: '이 Keeper와 런타임에 저장된 세션이 없었습니다.',
  no_settled_thread: '저장된 기록에 이어서 실행할 수 있는 세션이 없었습니다.',
  recovery_restart: '이전 세션에 복구가 필요해 새로 시작했습니다.',
  binding_changed: '도구 정의, 실행 권한, 계정 환경 또는 맥락 형식이 바뀌었습니다.',
}

const refreshLabel: Record<CodexResume['system_refresh'], string> = {
  none: '추가 갱신 없음',
  observations: '현재 관측만 갱신',
  full: '기본 지침까지 갱신',
}
const claudeLabel: Record<ClaudeDelivery['mode'], string> = {
  start: 'Claude Code 새 대화',
  start_unsaved: 'Claude Code 임시 대화',
  resume: 'Claude Code 재개 시 맥락 전달',
}

function ClientDelivery({ delivery }: { readonly delivery: CodexResume | ClaudeDelivery | AcpDelivery }) {
  const refresh = 'system_refresh' in delivery ? delivery.system_refresh : undefined
  const claude = 'compacted' in delivery ? delivery : undefined
  const acp = 'mode' in delivery && !('compacted' in delivery) ? delivery : undefined
  const title = acp ? (acp.mode === 'start' ? 'ACP 새 대화' : 'ACP 재개 시 맥락 전달')
    : claude ? claudeLabel[claude.mode] : 'Codex 재개 시 맥락 전달'
  const blocks = 'blocks' in delivery ? delivery.blocks : undefined
  return html`
    <details className="kpt-resume" data-codex-resume=${refresh} data-claude-mode=${claude?.mode} data-acp-mode=${acp?.mode}>
      <summary>${title}</summary>
      ${blocks && html`
        <dl>
          ${refresh && html`<div><dt>System</dt><dd>${refreshLabel[refresh]}</dd></div>`}
          ${blocks.map(({ id, action }) => html`
            <div key=${id} data-block=${id} data-action=${action}>
              <dt>${BLOCK_NAMES[id].label}</dt><dd>${blockActionLabel[action]}</dd>
            </div>
          `)}
        </dl>
        ${blocks.length === 0 && html`<p>블록별 전달 기록이 없습니다.</p>`}
        ${refresh && html`<p>System은 별도 Developer 입력으로 보낸 갱신 내역입니다.</p>`}
        <p>블록별 기록은 호스트가 User 입력을 만들 때 내린 결정입니다. 블록별 캐시 적중 여부는 알 수 없습니다.</p>
      `}
      ${!blocks && html`<p>첫 입력에는 재개할 때의 블록별 전달 기록이 없습니다.</p>`}
      ${claude?.compacted && html`
        <p data-claude-compaction="observed">이번 턴에 클라이언트가 대화를 압축했습니다.
          ${claude.mode !== 'start_unsaved' && '이전 전달 기록은 다음 재개에 사용하지 않습니다.'}
        </p>
      `}
    </details>
  `
}

type TurnCacheSource =
  | { readonly record: TurnRecordEntry; readonly reading?: PromptCacheReading }
  | { readonly turnRef: string; readonly cache: ReturnType<typeof promptCacheReading> }

export function TurnCachePanel(source: TurnCacheSource) {
  const { record, main, range, first, last, note, start, delivery } = 'cache' in source
    ? source.cache : promptCacheReading(source.record, source.reading)
  if (!record && !main && !note) return null
  const turnRef = 'turnRef' in source ? source.turnRef : source.record.turn_ref
  return html`
    <div className="kpt-ctx-box" data-testid="keeper-cache-panel" data-turn-ref=${turnRef} data-cache-range=${range}>
      <div className="kpt-ctx-head">
        <span>${range === 'session' ? '세션 캐시 · 턴 범위 미확인' : 'Prompt Cache'}</span>
        <span className="kpt-badge" data-tone=${main ? turnCacheHitPromptBadgeTone(main.hitPct) : 'unchanged'}
          title=${main ? describeCachePoint(main) : undefined}>
          ${main === null ? '읽기 미상' : range !== 'record'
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
      ` : record && !note && html`<span className="kpt-note-muted">${unknownReason(record)}</span>`}
      ${start && html`
        <div className="kpt-ctx-sub" data-codex-start=${start}>
          <strong>Codex 새 세션 사유</strong>
          <span>${startExplanation[start]}</span>
        </div>
      `}
      ${delivery && html`<${ClientDelivery} key=${turnRef} delivery=${delivery} />`}
      ${note && html`<span role="note" className="kpt-note-muted">${note}</span>`}
    </div>
  `
}
