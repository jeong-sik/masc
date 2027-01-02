/**
 * Lazy-loaded Persistent Causal Waterfall view for the Keepers Debug Companion.
 *
 * Imports `keeper-causal-waterfall.css` exclusively here so it stays out of
 * boot and keepers shell bundles.
 */

import './keeper-causal-waterfall.css'
import { useCallback, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { html } from '../../lib/html'
import {
  CAUSAL_WATERFALL_TRUNCATED_NOTICE,
  EDGE_KIND_LABELS,
  GAP_REASON_LABELS,
  NODE_KIND_META,
  formatCausalLatency,
  formatCausalRecordedAt,
  layoutCausalWaterfall,
  presentCausalTurnListError,
  presentCausalWaterfallError,
  resolveCausalJumpAction,
  type CausalWaterfallErrorPresentation,
} from './keeper-causal-waterfall-model'
import {
  DEFAULT_CAUSAL_SCOPE_NOTICE,
  fetchCausalWaterfallRelay,
  type CausalWaterfallData,
} from './keeper-causal-waterfall-relay'

export interface CausalSelectableTurn {
  readonly turnRef: string
  readonly absoluteTurn: number
}

export interface KeeperCausalWaterfallProps {
  readonly keeperName: string
  readonly turnRef: string | null
  readonly selectableTurns?: readonly CausalSelectableTurn[]
  readonly visibleKeepers?: ReadonlySet<string>
  readonly canRead: boolean
  readonly turnListLoading?: boolean
  readonly turnListError?: ApiError | null
  readonly onRetryTurnList?: () => void
  readonly onSelectTurn?: (turnRef: string) => void
  readonly onOpenKeeperTurn?: (keeper: string, turnRef: string) => void
}

const MAX_VISUAL_INDENT = 8

function sessionIdentityKey(session: AuthSession, epoch: number): string {
  if (session.kind === 'signed_in') {
    return `${epoch}:signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}`
  }
  return `${epoch}:${session.kind}`
}

interface WaterfallSnapshotState {
  readonly targetKey: string
  readonly data: CausalWaterfallData
}

interface WaterfallErrorState {
  readonly targetKey: string
  readonly error: CausalWaterfallErrorPresentation
}

export function KeeperCausalWaterfall(props: KeeperCausalWaterfallProps) {
  const {
    keeperName,
    turnRef,
    selectableTurns = [],
    visibleKeepers,
    canRead,
    turnListLoading = false,
    turnListError = null,
    onRetryTurnList,
    onSelectTurn,
    onOpenKeeperTurn,
  } = props

  const session = authSession.value
  const epoch = sessionEpoch.value
  const sessionKey = sessionIdentityKey(session, epoch)
  const trimmedTurnRef = turnRef !== null && turnRef.trim().length > 0 ? turnRef.trim() : null
  const targetKey = `${sessionKey}\0${keeperName}\0${trimmedTurnRef ?? ''}`

  const [snapshot, setSnapshot] = useState<WaterfallSnapshotState | null>(null)
  const [error, setError] = useState<WaterfallErrorState | null>(null)
  const [loading, setLoading] = useState<boolean>(() => Boolean(canRead && trimmedTurnRef !== null))

  const reqSeqRef = useRef(0)
  const abortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const rootRef = useRef<HTMLElement | null>(null)
  const turnPickerRef = useRef<HTMLSelectElement | null>(null)
  const activeTargetKeyRef = useRef(targetKey)
  activeTargetKeyRef.current = targetKey

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      reqSeqRef.current += 1
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [])

  const load = useCallback(async () => {
    abortRef.current?.abort()
    abortRef.current = null

    if (!canRead || trimmedTurnRef === null) {
      reqSeqRef.current += 1
      setSnapshot(null)
      setError(null)
      setLoading(false)
      return
    }

    const seq = ++reqSeqRef.current
    const startEpoch = currentSessionEpoch()
    const requestTargetKey = targetKey
    const controller = new AbortController()
    abortRef.current = controller

    setError(null)
    setLoading(true)

    const res = await fetchCausalWaterfallRelay(
      { keeper: keeperName, turnRef: trimmedTurnRef },
      controller.signal,
    )

    if (
      !mountedRef.current
      || controller.signal.aborted
      || seq !== reqSeqRef.current
      || !isEpochCurrent(startEpoch)
      || activeTargetKeyRef.current !== requestTargetKey
    ) {
      return
    }

    if (abortRef.current === controller) {
      abortRef.current = null
    }
    setLoading(false)

    if (!res.ok) {
      setSnapshot(null)
      setError({ targetKey: requestTargetKey, error: presentCausalWaterfallError(res.error) })
      return
    }

    setError(null)
    setSnapshot({ targetKey: requestTargetKey, data: res.value })
  }, [canRead, keeperName, trimmedTurnRef, targetKey])

  useEffect(() => {
    // Discard any prior keeper/turn/session state immediately on target switch.
    setSnapshot(null)
    setError(null)
    void load()
    return () => {
      reqSeqRef.current += 1
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [load])

  const activeSnapshot = snapshot !== null && snapshot.targetKey === targetKey ? snapshot.data : null
  const activeError = error !== null && error.targetKey === targetKey ? error.error : null
  const turnListErrorView = turnListError !== null ? presentCausalTurnListError(turnListError) : null
  const isWaterfallPending = trimmedTurnRef !== null && (loading || (activeSnapshot === null && activeError === null))
  const refreshDisabled = trimmedTurnRef !== null
    ? isWaterfallPending
    : (turnListLoading || !onRetryTurnList)
  const layout = useMemo(
    () => (activeSnapshot ? layoutCausalWaterfall(activeSnapshot) : null),
    [activeSnapshot],
  )

  const showPlaceholderOption =
    trimmedTurnRef !== null && !selectableTurns.some((item) => item.turnRef === trimmedTurnRef)

  if (!canRead) {
    return html`
      <div className="kcw-root" data-testid="causal-waterfall-root">
        <div className="kcw-state" data-testid="causal-waterfall-locked" role="status">
          인과 흐름 조회는 작업 공간 구성원 로그인 세션 전용입니다.
        </div>
      </div>
    `
  }

  const scopeNotice = activeSnapshot?.scopeNotice ?? DEFAULT_CAUSAL_SCOPE_NOTICE

  return html`
    <section ref=${rootRef} tabIndex=${-1} className="kcw-root" aria-label="인과 흐름" data-testid="causal-waterfall-root">
      <div className="kcw-scope-banner" role="note" data-testid="causal-waterfall-scope-notice">
        ${scopeNotice}
      </div>

      <div className="kcw-toolbar">
        ${(showPlaceholderOption || selectableTurns.length > 0) && onSelectTurn && html`
          <select
            ref=${turnPickerRef}
            className="kp-input kcw-turn-picker"
            data-testid="causal-waterfall-turn-select"
            aria-label="인과 흐름 기준 턴 선택"
            value=${trimmedTurnRef ?? ''}
            onChange=${(event: SyntheticEvent) => {
              const next = (event.currentTarget as HTMLSelectElement).value.trim()
              if (next) onSelectTurn(next)
            }}
          >
            ${showPlaceholderOption && html`<option value=${trimmedTurnRef}>${trimmedTurnRef}</option>`}
            ${selectableTurns.map((item) => html`
              <option key=${item.turnRef} value=${item.turnRef}>
                Turn #${item.absoluteTurn} (${item.turnRef})
              </option>
            `)}
          </select>
        `}
        <button
          type="button"
          className="btn-ghost btn-compact"
          data-testid="causal-waterfall-refresh"
          disabled=${refreshDisabled}
          onClick=${() => {
            if (trimmedTurnRef !== null) {
              void load()
              onRetryTurnList?.()
            } else {
              onRetryTurnList?.()
            }
          }}
        >
          새로고침
        </button>
      </div>

      ${trimmedTurnRef !== null && turnListErrorView !== null && html`
        <div
          className="ap-error"
          role="alert"
          data-testid="causal-waterfall-turn-list-error"
          data-error-kind=${turnListErrorView.kind}
        >
          ${turnListErrorView.message}
        </div>
      `}

      ${trimmedTurnRef === null
        ? turnListLoading
          ? html`
              <div className="kcw-state" data-testid="causal-waterfall-loading" role="status">
                <${InlineSpinner} />
                <span>인과 흐름을 불러오는 중…</span>
              </div>
            `
          : turnListErrorView !== null
            ? html`
                <div
                  className="ap-error"
                  role="alert"
                  data-testid="causal-waterfall-error"
                  data-error-kind=${turnListErrorView.kind}
                >
                  ${turnListErrorView.message}
                </div>
              `
            : html`
                <div className="kcw-state" data-testid="causal-waterfall-no-turn" role="status">
                  인과 흐름을 보려면 턴을 선택하세요.
                </div>
              `
        : activeSnapshot === null && activeError !== null
          ? html`
              <div
                className="ap-error"
                role="alert"
                data-testid="causal-waterfall-error"
                data-error-kind=${activeError.kind}
              >
                ${activeError.message}
              </div>
            `
          : activeSnapshot === null
            ? html`
                <div className="kcw-state" data-testid="causal-waterfall-loading" role="status">
                  <${InlineSpinner} />
                  <span>인과 흐름을 불러오는 중…</span>
                </div>
              `
            : layout && html`
                ${activeSnapshot.truncated && html`
                  <div className="kcw-truncated-banner" role="status" data-testid="causal-waterfall-truncated">
                    ${CAUSAL_WATERFALL_TRUNCATED_NOTICE}
                  </div>
                `}

                ${layout.rows.length === 0
                  ? html`
                      <div className="kcw-state" data-testid="causal-waterfall-empty" role="status">
                        표시할 인과 이벤트가 없습니다.
                      </div>
                    `
                  : html`
                      <ol className="kcw-tree" data-testid="causal-waterfall-list">
                        ${layout.rows.map((row) => {
                          const { node } = row
                          const badge = NODE_KIND_META[node.kind]
                          const recorded = formatCausalRecordedAt(node.recordedAt)
                          const latency = formatCausalLatency(node.requestLatencyMs)
                          const jump = resolveCausalJumpAction(
                            node,
                            keeperName,
                            trimmedTurnRef,
                            visibleKeepers,
                          )
                          const visualIndent = Math.min(row.indent, MAX_VISUAL_INDENT)

                          return html`
                            <li
                              key=${node.id}
                              className="kcw-row"
                              data-testid="causal-waterfall-node"
                              data-node-id=${node.id}
                              data-kind=${node.kind}
                              data-gap=${node.gap ?? undefined}
                              data-root=${row.isRoot ? 'true' : undefined}
                              data-indent=${row.indent}
                              data-depth=${node.depth}
                              data-unattached=${row.unattached ? 'true' : undefined}
                              style=${{ '--kcw-indent': String(visualIndent) } as Record<string, string>}
                            >
                              <div className="kcw-row-head">
                                <div className="kcw-row-badges">
                                  ${row.incomingEdge !== null && html`
                                    <span className="kcw-edge-label" data-testid="causal-waterfall-edge-kind">
                                      ${EDGE_KIND_LABELS[row.incomingEdge]}
                                    </span>
                                  `}
                                  <span
                                    className="kp-pill"
                                    data-tone=${badge.tone === 'default' ? undefined : badge.tone}
                                    data-testid="causal-waterfall-node-kind"
                                  >
                                    ${badge.label}
                                  </span>
                                  ${row.isRoot && html`
                                    <span className="kp-pill" data-tone="info" data-testid="causal-waterfall-root-badge">
                                      기준 턴
                                    </span>
                                  `}
                                  <span className="kcw-keeper-name" data-testid="causal-waterfall-node-keeper">
                                    ${node.keeper}
                                  </span>
                                </div>
                                ${recorded && html`
                                  <span className="kcw-meta-line" title=${recorded.title} data-testid="causal-waterfall-recorded-at">
                                    ${recorded.short}
                                  </span>
                                `}
                              </div>

                              <div className="kcw-meta-line">
                                ${node.turnRef && html`
                                  <span className="kcw-meta-chip" data-testid="causal-waterfall-turn-ref">
                                    turn: ${node.turnRef}
                                  </span>
                                `}
                                ${latency && html`
                                  <span className="kcw-meta-chip" data-testid="causal-waterfall-latency">
                                    ${latency}
                                  </span>
                                `}
                                ${node.patchId && html`
                                  <span className="kcw-meta-chip" data-testid="causal-waterfall-patch-id">
                                    patch: ${node.patchId}
                                  </span>
                                `}
                                ${node.cableId && html`
                                  <span className="kcw-meta-chip" data-testid="causal-waterfall-cable-id">
                                    cable: ${node.cableId}
                                  </span>
                                `}
                                ${node.verificationId && html`
                                  <span className="kcw-meta-chip" data-testid="causal-waterfall-verification-id">
                                    verification: ${node.verificationId}
                                  </span>
                                `}
                              </div>

                              ${node.kind === 'GAP' && html`
                                <p className="kcw-gap-detail" data-testid="causal-waterfall-gap-detail">
                                  ${GAP_REASON_LABELS[node.gap ?? 'UNKNOWN']}
                                </p>
                              `}

                              ${row.extraRefs.length > 0 && html`
                                <div className="kcw-extra-refs" data-testid="causal-waterfall-extra-refs">
                                  ${row.extraRefs.map((ref, idx) => html`
                                    <span
                                      key=${`${ref.targetId}:${ref.kind}:${idx}`}
                                      className="kcw-extra-ref"
                                      data-cycle=${ref.isCycle ? 'true' : undefined}
                                    >
                                      ${ref.isCycle ? '순환 참조' : '추가 연결'} · ${EDGE_KIND_LABELS[ref.kind]} → ${ref.targetLabel}
                                    </span>
                                  `)}
                                </div>
                              `}

                              ${jump.kind === 'same_keeper' && onSelectTurn && html`
                                <div className="kcw-row-actions">
                                  <button
                                    type="button"
                                    className="btn-ghost kcw-jump-btn"
                                    data-testid="causal-waterfall-jump-turn"
                                    onClick=${() => {
                                      // Preserve keyboard focus inside the panel before the row unmounts during reload.
                                      (turnPickerRef.current ?? rootRef.current)?.focus({ preventScroll: true })
                                      onSelectTurn(jump.turnRef)
                                    }}
                                  >
                                    이 턴 기준으로 보기
                                  </button>
                                </div>
                              `}

                              ${jump.kind === 'other_keeper' && onOpenKeeperTurn && html`
                                <div className="kcw-row-actions">
                                  <button
                                    type="button"
                                    className="btn-ghost kcw-jump-btn"
                                    data-testid="causal-waterfall-jump-keeper"
                                    onClick=${() => onOpenKeeperTurn(jump.keeper, jump.turnRef)}
                                  >
                                    ${jump.keeper} 턴 열기
                                  </button>
                                </div>
                              `}
                            </li>
                          `
                        })}
                      </ol>
                    `}
              `}
    </section>
  `
}
