/**
 * Read-only Keeper Board-Attention card (`keeper-board-attention-card.ts`).
 *
 * Mirrors TUI `lib/masc_tui/screens_ops/keeper_work_sandbox_view.ml:192-265`:
 * - Displays waiting count, failed count, held reasons (all 7 variants), and
 *   candidate/partition ledger read diagnostics.
 * - Strictly read-only per `docs/constitution.xml` `<keeper_attention>`:
 *   ZERO retry, re-enqueue, or mutation controls.
 * - Fail-closed RBAC via `canAccessKeeperChat(ownership, session)`:
 *   ZERO speculative fetches when unauthorized, signed-out, probing, or when
 *   ownership is unknown/omitted.
 */

import './keeper-board-attention-card.css'
import {
  BOARD_ATTENTION_HELD_REASON_LABELS, BOARD_ATTENTION_LEDGER_LABELS, useBoardAttention,
} from './board-attention-view'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { authSession, sessionEpoch } from '../../core/auth'
import {
  formatDateTimeKo,
  formatRelativeTime,
  normalizeTimestampMs,
} from '../../lib/format-time'
import { html } from '../../lib/html'
import { canAccessKeeperChat } from './keeper-access'
import type { KeeperOwnership } from './types'

export { BOARD_ATTENTION_HELD_REASON_LABELS, BOARD_ATTENTION_LEDGER_LABELS }

function formatAbsoluteTimeTooltip(ts: number): string {
  if (!Number.isFinite(ts)) return ''
  return formatDateTimeKo(normalizeTimestampMs(ts) / 1000, true)
}

export interface KeeperBoardAttentionCardProps {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}

export function KeeperBoardAttentionCard(props: KeeperBoardAttentionCardProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  if (!canAccessKeeperChat(props.ownership, session)) return null
  return html`
    <${KeeperBoardAttentionCardView}
      key=${JSON.stringify([epoch, props.keeperName])}
      keeperName=${props.keeperName}
      epoch=${epoch}
    />
  `
}

function KeeperBoardAttentionCardView({
  keeperName,
  epoch,
}: {
  readonly keeperName: string
  readonly epoch: number
}) {
  const { observed, status, waiting, failed, held, ledgerErrors, prior, streamLost } = useBoardAttention(keeperName, epoch)

  return html`
    <section
      className="kp-card kba-card"
      aria-label="Board 판단 상태"
      data-testid="keeper-board-attention-card"
    >
      <div className="kp-card-head">
        <h3>Board 판단</h3>
        <div className="kba-head-meta">
          ${prior && html`
            <span
              className="kp-pill"
              data-tone=${streamLost ? 'warn' : 'info'}
              role="status"
              data-testid="board-attention-stale"
            >
              ${streamLost ? '연결 끊김 · 마지막 확인' : '이전 조회 결과'}
            </span>
          `}
          <span className="kba-readonly-badge" data-testid="board-attention-readonly">읽기 전용</span>
        </div>
      </div>

      ${observed.kind === 'loading'
        ? html`
            <div className="kba-status-line" role="status" data-testid="board-attention-loading">
              <${InlineSpinner} size="xs" />
              <span>Board 판단 상태를 읽는 중…</span>
            </div>
          `
        : observed.kind === 'failed'
          ? html`
              <div className="kba-status-line kba-status-line--error" role="status" data-testid="board-attention-error">
                Board 판단 조회 실패 · ${observed.error.message}
              </div>
            `
          : status === 'clear'
            ? html`
                <div className="kba-status-line kba-status-line--clear" role="status" data-testid="board-attention-empty">
                  기다림·판단 실패·기록 고장 없음
                </div>
              `
            : status !== 'issues'
              ? html`
                  <div className="kba-status-line" role="status" data-testid="board-attention-unreported">
                    ${status === 'prior' ? '현재 Board 판단 상태는 미확인입니다.' : '이 Keeper의 Board 판단 상태가 응답에 포함되지 않았습니다.'}
                  </div>
                `
              : html`
                ${(waiting !== null || failed !== null) && html`
                  <div className="kba-metrics">
                    ${waiting !== null && html`
                      <div className="kba-metric" data-tone="info" data-testid="board-attention-waiting">
                        <span className="kba-metric-label">lane 기다림</span>
                        <span className="kba-metric-count">${waiting.count}건</span>
                        <span
                          className="kba-metric-time"
                          title=${formatAbsoluteTimeTooltip(waiting.oldestCreatedAt) || undefined}
                        >
                          가장 오래된 것 ${formatRelativeTime(waiting.oldestCreatedAt)}
                        </span>
                      </div>
                    `}
                    ${failed !== null && html`
                      <div className="kba-metric" data-tone="warn" data-testid="board-attention-failed">
                        <span className="kba-metric-label">판단 실패</span>
                        <span className="kba-metric-count">${failed.count}건</span>
                        <span
                          className="kba-metric-time"
                          title=${formatAbsoluteTimeTooltip(failed.latestFailedAt) || undefined}
                        >
                          최근 ${formatRelativeTime(failed.latestFailedAt)}
                        </span>
                      </div>
                    `}
                  </div>
                `}

                ${held.length > 0 && html`
                  <div className="kba-section" data-testid="board-attention-held-section">
                    <h4 className="kba-section-title">기록 고장 · 보류 사유</h4>
                    <ul className="kba-list">
                      ${held.map((item) => html`
                        <li
                          key=${item.reason}
                          className="kba-row kba-row--held"
                          data-testid="board-attention-held-row"
                          data-reason=${item.reason}
                        >
                          <div className="kba-row-main">
                            <span className="kba-row-label">${BOARD_ATTENTION_HELD_REASON_LABELS[item.reason]}</span>
                            <span className="kba-row-count">${item.count}건</span>
                          </div>
                          <span
                            className="kba-row-detail"
                            title=${formatAbsoluteTimeTooltip(item.latestBlockedAt) || undefined}
                          >
                            최근 ${formatRelativeTime(item.latestBlockedAt)}
                          </span>
                        </li>
                      `)}
                    </ul>
                  </div>
                `}

                ${ledgerErrors.length > 0 && html`
                  <div className="kba-section" data-testid="board-attention-ledger-errors">
                    <h4 className="kba-section-title">원장 읽기 진단</h4>
                    <ul className="kba-list" role="status">
                      ${ledgerErrors.map((errItem, idx) => html`
                        <li
                          key=${`${errItem.ledger}:${errItem.kind}:${idx}`}
                          className="kba-row kba-row--error"
                          data-testid="board-attention-ledger-error"
                          data-ledger=${errItem.ledger}
                          data-error-kind=${errItem.kind}
                        >
                          <span className="kba-row-label">${BOARD_ATTENTION_LEDGER_LABELS[errItem.ledger]}</span>
                          <span className="kba-row-detail">
                            ${errItem.kind === 'ledger_unavailable'
                              ? '읽지 못함'
                              : `풀지 못한 줄 ${errItem.rows}건`}
                          </span>
                        </li>
                      `)}
                    </ul>
                  </div>
                `}
              `}
    </section>
  `
}
