/**
 * Collapsible, high-density Keeper chat queue strip (`Option A` + Pattern Atlas).
 *
 * Patterns applied (`ui-pattern-atlas.pages.dev` & `design-system/SPEC.md §5.8`):
 * - Disclosure summary strip: expanded for 1..3 items, auto-collapsed to a 1-line
 *   next-up summary bar for 4+ items so long queues never swallow the transcript.
 * - Scroll shadows (`.ap-scroll-shadow`) on the expanded list viewport.
 * - Non-crushing single-line rows: message takes `flex: 1 1 0; min-width: 0`,
 *   right-side wait age + nowrap action cluster take `flex-shrink: 0`.
 * - Inline row detail disclosure (`⋯` / click message) exposing the full prompt,
 *   registration time, sequence, operation ID, and copy actions without modal churn.
 */

import { html } from '../../lib/html'
import { useEffect, useId, useMemo, useRef, useState } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { formatElapsedCompact } from './chat-blocks'
import { useNowMs } from './turn-elapsed'
import type { QueuedChatOperation } from './types'
import type { ChatMark } from './use-chat-landmark'

/** Queues with this many or more entries start collapsed to a 1-line summary bar. */
export const QUEUE_AUTO_COLLAPSE_COUNT = 1

export interface KeeperChatQueueStripProps {
  readonly mark?: ChatMark
  readonly keeperName: string
  readonly queuedOps: readonly QueuedChatOperation[]
  readonly queueState: 'loading' | 'ready' | 'error'
  readonly refreshing: boolean
  readonly mutating?: boolean
  readonly errorMessage?: string
  readonly mutationError?: string | null
  readonly canAdminLocalChat: boolean
  /** Optional fixed Unix timestamp (seconds) for deterministic tests; defaults to live 1s clock while non-empty. */
  readonly nowUnix?: number
  readonly onRefresh: () => void
  readonly onRunNext: (operationId: string) => void
  readonly onMoveToEnd: (operationId: string) => void
  readonly onCancel: (operation: QueuedChatOperation) => void
}

export function compactSingleLineMessage(raw: string): string {
  return raw.replace(/\s+/g, ' ').trim()
}

export function formatQueueAge(createdAt: number, nowUnix: number): string | null {
  if (!Number.isFinite(createdAt) || createdAt <= 0) return null
  const createdSec = createdAt > 1e12 ? createdAt / 1000 : createdAt
  const elapsed = Math.max(0, Math.floor(nowUnix - createdSec))
  return elapsed < 5 ? '방금' : formatElapsedCompact(elapsed)
}

function formatQueueClock(createdAt: number): string | null {
  if (!Number.isFinite(createdAt) || createdAt <= 0) return null
  const ms = createdAt > 1e12 ? createdAt : createdAt * 1000
  try {
    return new Date(ms).toLocaleTimeString('ko-KR', {
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      hour12: false,
    })
  } catch {
    return null
  }
}

export function KeeperChatQueueStrip(props: KeeperChatQueueStripProps) {
  const {
    keeperName,
    queuedOps,
    queueState,
    refreshing,
    mutating = false,
    errorMessage,
    mutationError = null,
    canAdminLocalChat,
    nowUnix: explicitNowUnix,
    onRefresh,
    onRunNext,
    onMoveToEnd,
    onCancel,
  } = props

  const stripId = useId()
  const rowsListId = `${stripId}-rows`
  const liveNowMs = useNowMs(explicitNowUnix === undefined && queuedOps.length > 0)
  const nowUnix = explicitNowUnix ?? (liveNowMs / 1000)

  // Latch initial auto-collapse decision on 0 -> N queue arrival so live 3 -> 4
  // arrivals never yank an open list/detail drawer out from under the operator.
  const [expandedState, setExpandedState] = useState<boolean | null>(() =>
    queuedOps.length > 0 ? queuedOps.length < QUEUE_AUTO_COLLAPSE_COUNT : null,
  )
  const [expandedOpId, setExpandedOpId] = useState<string | null>(null)
  const [copyFeedback, setCopyFeedback] = useState<{ readonly key: string; readonly ok: boolean } | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)
  const detailIdSeqRef = useRef(0)
  const detailIdsByOpRef = useRef<Map<string, number>>(new Map())

  const getStableDetailId = (operationId: string): string => {
    let seq = detailIdsByOpRef.current.get(operationId)
    if (seq === undefined) {
      seq = ++detailIdSeqRef.current
      detailIdsByOpRef.current.set(operationId, seq)
    }
    return `${stripId}-detail-${seq}`
  }

  const prevKeeperRef = useRef(keeperName)
  useEffect(() => {
    if (prevKeeperRef.current === keeperName) return
    prevKeeperRef.current = keeperName
    setExpandedState(null)
    setExpandedOpId(null)
    detailIdsByOpRef.current.clear()
  }, [keeperName])

  useEffect(() => {
    if (queuedOps.length === 0) {
      setExpandedState(null)
      setExpandedOpId(null)
      return
    }
    const defaultExpanded = queuedOps.length < QUEUE_AUTO_COLLAPSE_COUNT
    setExpandedState((cur) => (cur === null ? defaultExpanded : cur))
    if (expandedOpId !== null && !queuedOps.some((op) => op.operationId === expandedOpId)) {
      setExpandedOpId(null)
    }
  }, [queuedOps, expandedOpId])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    }
  }, [])

  const isExpanded = queuedOps.length > 0 && (
    expandedOpId !== null
    || (expandedState ?? queuedOps.length < QUEUE_AUTO_COLLAPSE_COUNT)
  )

  const oldestCreatedAt = useMemo(() => {
    let oldest = Infinity
    for (const op of queuedOps) {
      if (Number.isFinite(op.createdAt) && op.createdAt > 0) {
        const sec = op.createdAt > 1e12 ? op.createdAt / 1000 : op.createdAt
        if (sec < oldest) oldest = sec
      }
    }
    return Number.isFinite(oldest) ? oldest : null
  }, [queuedOps])

  const oldestAge = oldestCreatedAt !== null ? formatQueueAge(oldestCreatedAt, nowUnix) : null
  const firstOp = queuedOps[0] ?? null
  const firstPreview = firstOp ? (compactSingleLineMessage(firstOp.message) || firstOp.operationId) : null
  const queueBusy = queueState !== 'ready' || refreshing || mutating

  const toggleDetail = (operationId: string) => {
    setExpandedOpId((cur) => {
      const next = cur === operationId ? null : operationId
      if (next !== null) setExpandedState(true)
      return next
    })
  }

  const handleCopy = async (key: string, text: string) => {
    const ok = await copyToClipboard(text)
    if (!mountedRef.current) return
    setCopyFeedback({ key, ok })
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      if (mountedRef.current) setCopyFeedback(null)
    }, 1600)
  }

  return html`
    <section
      ...${props.mark}
      className="kp-queue-strip"
      data-testid="chat-queue-strip"
      data-expanded=${isExpanded ? 'true' : 'false'}
      aria-label="대기 중인 작업"
    >
      <div className="kp-queue-header">
        ${queuedOps.length > 0
          ? html`
              <button
                type="button"
                className="kp-queue-toggle"
                data-testid="chat-queue-toggle"
                aria-expanded=${isExpanded ? 'true' : 'false'}
                aria-controls=${isExpanded ? rowsListId : undefined}
                onClick=${() => {
                  const next = !isExpanded
                  setExpandedState(next)
                  if (!next) setExpandedOpId(null)
                }}
              >
                <span className="kp-queue-chevron" aria-hidden="true">${isExpanded ? '▾' : '▸'}</span>
                <span className="kp-pill" data-tone="info">
                  대화 대기열 ${queuedOps.length}건
                </span>
                ${!isExpanded && firstPreview && html`
                  <span className="kp-queue-summary-preview" title=${firstPreview}>
                    <span className="kp-pill kp-queue-next" data-tone="brass">#1</span>
                    ${firstPreview}
                  </span>
                `}
                ${!isExpanded && queuedOps.length > 1 && html`
                  <span className="kp-pill">+${queuedOps.length - 1}</span>
                `}
              </button>
            `
          : html`
              <div className="kp-queue-heading-static">
                <span className="kp-pill" data-tone="info">대화 대기열</span>
              </div>
            `}

        <div className="kp-queue-header-right">
          ${oldestAge && html`
            <span
              className="kp-pill"
              title="대화 대기열에서 가장 오래 기다린 항목의 경과 시간"
            >
              최장 ${oldestAge}
            </span>
          `}
          ${queueState === 'ready' && refreshing && html`
            <span className="kp-queue-refreshing">갱신 중…</span>
          `}
          <button
            type="button"
            className="btn-ghost kp-queue-btn"
            aria-label="대기열 새로고침"
            onClick=${onRefresh}
          >
            새로고침
          </button>
        </div>
      </div>

      ${queueState === 'loading' && html`
        <div className="kp-queue-status" role="status">대기열 조회 중…</div>
      `}
      ${queueState === 'error' && html`
        <div className="kp-queue-status kp-queue-status--err" role="status" title=${errorMessage}>
          ${queuedOps.length > 0 ? '이전에 조회한 대기열입니다.' : '대기열을 불러오지 못했습니다.'}
        </div>
      `}
      ${mutationError && html`
        <div className="kp-queue-status kp-queue-status--err" role="alert" data-testid="chat-queue-mutation-error">
          ${mutationError}
        </div>
      `}

      ${isExpanded && queuedOps.length > 0 && html`
        <div
          id=${rowsListId}
          className="kp-queue-rows ap-scroll-shadow"
          data-testid="chat-queue-rows"
          role="list"
          aria-label="대화 대기열 목록"
        >
          ${queuedOps.map((op, idx) => {
            const singleLine = compactSingleLineMessage(op.message) || op.operationId
            const fullBody = op.message.trim() ? op.message : op.operationId
            const age = formatQueueAge(op.createdAt, nowUnix)
            const clock = formatQueueClock(op.createdAt)
            const detailOpen = expandedOpId === op.operationId
            const detailId = getStableDetailId(op.operationId)
            const canMoveBack = queuedOps.length > 1 && idx < queuedOps.length - 1
            const msgCopyKey = `msg:${op.operationId}`
            const idCopyKey = `id:${op.operationId}`
            const msgCopyLabel = copyFeedback?.key === msgCopyKey
              ? (copyFeedback.ok ? '복사됨' : '복사 실패')
              : '메시지 복사'
            const idCopyLabel = copyFeedback?.key === idCopyKey
              ? (copyFeedback.ok ? '복사됨' : '복사 실패')
              : 'ID 복사'
            return html`
              <div
                key=${op.operationId}
                role="listitem"
                className=${`kp-queue-item ${detailOpen ? 'is-detail-open' : ''}`}
                data-testid="chat-queue-item"
              >
                <div className="kp-queue-row">
                  <span
                    className="kp-queue-rank mono"
                    data-next=${idx === 0 ? 'true' : 'false'}
                    title=${idx === 0 ? '다음 실행 예정 (#1)' : `대기 순번 #${idx + 1}`}
                  >
                    #${idx + 1}
                  </span>

                  <button
                    type="button"
                    className="kp-queue-msg-btn"
                    aria-expanded=${detailOpen ? 'true' : 'false'}
                    aria-controls=${detailOpen ? detailId : undefined}
                    title=${singleLine}
                    onClick=${() => toggleDetail(op.operationId)}
                  >
                    <span className="kp-queue-msg-text">${singleLine}</span>
                  </button>

                  <div className="kp-queue-actions">
                    ${age && html`
                      <span className="kp-queue-age mono" title=${clock ? `등록 ${clock}` : undefined}>${age}</span>
                    `}
                    ${canAdminLocalChat && html`
                      <button
                        type="button"
                        className="btn-ghost kp-queue-btn"
                        disabled=${queueBusy}
                        onClick=${() => onRunNext(op.operationId)}
                      >
                        지금 실행
                      </button>
                    `}
                    ${canMoveBack && html`
                      <button
                        type="button"
                        className="btn-ghost kp-queue-btn"
                        disabled=${queueBusy}
                        onClick=${() => onMoveToEnd(op.operationId)}
                      >
                        뒤로
                      </button>
                    `}
                    <button
                      type="button"
                      className="kp-btn-danger kp-queue-btn"
                      disabled=${queueBusy}
                      onClick=${() => onCancel(op)}
                    >
                      취소
                    </button>
                    <button
                      type="button"
                      className=${`btn-ghost kp-queue-btn kp-queue-more-btn ${detailOpen ? 'is-active' : ''}`}
                      aria-label="대기 항목 상세"
                      aria-expanded=${detailOpen ? 'true' : 'false'}
                      aria-controls=${detailOpen ? detailId : undefined}
                      title="전문 · 등록 시각 · 작업 ID 보기"
                      onClick=${() => toggleDetail(op.operationId)}
                    >
                      ⋯
                    </button>
                  </div>
                </div>

                ${detailOpen && html`
                  <div id=${detailId} className="kp-queue-detail" data-testid="chat-queue-detail">
                    <p className="kp-queue-detail-body" tabIndex=${0}>${fullBody}</p>
                    <div className="kp-queue-detail-foot">
                      <div className="kp-queue-detail-meta mono">
                        <span>순번 #${idx + 1}/${queuedOps.length}</span>
                        ${clock && html`<span>등록 ${clock}</span>`}
                        ${age && html`<span>대기 ${age}</span>`}
                        <span>seq:${op.sequence}</span>
                        <code className="kp-queue-detail-id" data-testid="chat-queue-detail-id">${op.operationId}</code>
                      </div>
                      <div className="kp-queue-detail-actions">
                        <button
                          type="button"
                          className="btn-ghost kp-queue-btn"
                          onClick=${() => void handleCopy(msgCopyKey, fullBody)}
                        >
                          ${msgCopyLabel}
                        </button>
                        <button
                          type="button"
                          className="btn-ghost kp-queue-btn"
                          onClick=${() => void handleCopy(idCopyKey, op.operationId)}
                        >
                          ${idCopyLabel}
                        </button>
                      </div>
                    </div>
                  </div>
                `}
              </div>
            `
          })}
        </div>
      `}
    </section>
  `
}
