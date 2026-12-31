/**
 * Multi-Keeper Pin-to-Split Live Wall (2-Pane / 2×2).
 *
 * Each tile subscribes independently to its own Keeper's entry in `fleetTurnPreviews`
 * via `useComputed(() => turnPreviews.value.get(name))`, so streaming preview frames
 * for Keeper A never re-render tiles B–D.
 *
 * Quick-steer and queue dispatch reuse `enqueueKeeperChat` without touching the
 * Layer-3 single-Keeper `view-stream-slot`. Inline approvals reuse `KeeperChatApprovals`
 * over the shared Shell HITL signals (zero extra polling).
 */

import {
  Columns2,
  ExternalLink,
  LayoutGrid,
  PanelLeftOpen,
  PinOff,
  Square,
} from 'lucide-react'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { useComputed, type ReadonlySignal } from '@preact/signals-react'
import { isKeeperPathResting, KEEPER_RETRYING_LABEL } from '../../api/keeper-diagnostics'
import { KeeperBadge } from '../../components/keeper-badge'
import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { COMMON_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing } from '../../lib/keyboard'
import { isUuid, randomUuid } from '../../lib/uuid'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import { callWords } from '../runtime/call-words'
import { callNames } from '../runtime/model-names'
import { failureOutcome } from '../runtime/write-outcome'
import { TURN_LANE_LABELS } from './chat-blocks'
import { enqueueKeeperChat, type ChatSubmitMode } from './chat-submit'
import { ContextGauge } from './context-gauge'
import { withObservedTurn, type FleetTurnPreviews } from './fleet-turn-previews'
import {
  canAccessKeeperChat,
  canAdminOperatorKeeper,
  isPersonKeeper,
} from './keeper-access'
import { KEEPER_ACTION } from './keeper-action-words'
import {
  KeeperChatApprovals,
  parseApprovalCommand,
  type KeeperChatApprovalsHandle,
} from './keeper-chat-approvals'
import { OpenWorkRows } from './keeper-chat-live-turn'
import { keeperHealthLabel, keeperHealthTone, NOT_STARTED_LABEL } from './keeper-health'
import { interruptKeeperTurnAction } from './keeper-lifecycle-api'
import { actionNotice, failedAction } from './keeper-lifecycle-feedback'
import { assignedWords } from './keeper-model-words'
import { fetchKeeperChatControl } from './keeper-roster-read'
import {
  contextPillTone,
  formatContextDetail,
  needsRosterAttention,
  observeRosterContextPct,
} from './keeper-roster-view'
import {
  SPLIT_WALL_MAX_PINS,
  type SplitWallLayout,
} from './keeper-split-wall-state'
import { keeperStatusSentence } from './keeper-status-sentence'
import { isWaitingUnavailable, waitingCounts } from './turn-context'
import { TURN_RUNNING_PHRASE, turnDoing } from './turn-doing'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from './turn-elapsed'
import type { KeeperActiveTurn, KeeperRosterItem } from './types'
import './keeper-split-wall.css'

export type SplitWallSubmitResolution =
  | { readonly kind: 'send'; readonly mode: ChatSubmitMode }
  | { readonly kind: 'refuse'; readonly message: string }

/**
 * Determines how a Split Wall quick-composer submission is sent:
 * - `Enter` (`queue`) always queues via `enqueueKeeperChat` without touching `view-stream-slot`.
 * - `⌘↵` (`steer`) sends `mode: 'steer'` ONLY when the running turn is not `maintenance`
 *   and carries a confirmed UUID `interrupt_token` alongside a `controlToken`.
 * - Pressing `⌘↵` when idle safely queues; pressing `⌘↵` against a maintenance or
 *   unconfirmed running turn refuses honestly and preserves the draft.
 */
export function resolveSplitWallSubmitMode(params: {
  readonly intent: 'queue' | 'steer'
  readonly activeTurn: KeeperActiveTurn | null
  readonly controlToken: string | null
}): SplitWallSubmitResolution {
  if (params.intent === 'queue') {
    return { kind: 'send', mode: { kind: 'queue' } }
  }
  const { activeTurn, controlToken } = params
  if (activeTurn?.lane === 'maintenance') {
    return {
      kind: 'refuse',
      message: '유지보수 턴에는 끼어들 수 없습니다. Enter로 대기열에 넣으세요.',
    }
  }
  if (activeTurn !== null) {
    if (!isUuid(activeTurn.interrupt_token)) {
      return {
        kind: 'refuse',
        message: '실행 중인 턴의 식별자를 확인할 수 없어 끼어들 수 없습니다. Enter로 대기열에 넣으세요.',
      }
    }
    if (controlToken === null) {
      return {
        kind: 'refuse',
        message: '실행 중인 턴에 끼어들려면 control token이 필요합니다. 잠시 뒤 다시 시도하거나 Enter로 보내세요.',
      }
    }
    return {
      kind: 'send',
      mode: {
        kind: 'steer',
        controlToken,
        target: { kind: 'autonomous_turn', interruptToken: activeTurn.interrupt_token },
      },
    }
  }
  return { kind: 'send', mode: { kind: 'queue' } }
}

interface TileFeedback {
  readonly tone: 'ok' | 'warn' | 'bad'
  readonly text: string
}

export interface SplitWallTileProps {
  readonly keeper: KeeperRosterItem
  readonly turnPreviews: ReadonlySignal<FleetTurnPreviews>
  readonly turnsObservation: KeeperTurnsObservation | null
  readonly onUnpin: (name: string) => void
  readonly onOpenFullChat: (name: string) => void
  readonly onMutated: () => void
}

function tileWaitingLabel(keeper: KeeperRosterItem): string | null {
  if (isWaitingUnavailable(keeper.waiting_summary)) return '대기 ?'
  if (!keeper.waiting_summary) return null
  return waitingCounts(keeper.waiting_summary)
}

export function SplitWallTile(props: SplitWallTileProps) {
  const { keeper, turnPreviews, turnsObservation, onUnpin, onOpenFullChat, onMutated } = props
  const name = keeper.name

  // Per-tile signal isolation: recomputes only when this Keeper's own preview list changes.
  const received = useComputed(() => turnPreviews.value.get(name))
  const liveKeeper = withObservedTurn(keeper, received.value)

  const session = authSession.value
  const epoch = sessionEpoch.value
  const names = callNames.value

  const canChat = canAccessKeeperChat(liveKeeper.ownership, session)
  const isDeclaration = Boolean(liveKeeper.declaration)
  const canOperateChat = canChat && !isDeclaration
  const readOnly = isSharedWorkspaceReadOnly(session)

  const [draft, setDraft] = useState('')
  const [sending, setSending] = useState(false)
  const [interrupting, setInterrupting] = useState(false)
  const [feedback, setFeedback] = useState<TileFeedback | null>(null)
  const [localControlToken, setLocalControlToken] = useState<string | null>(null)

  const sendingRef = useRef(false)
  const interruptingRef = useRef(false)
  const mountedRef = useRef(true)
  const submitAbortRef = useRef<AbortController | null>(null)
  const inputRef = useRef<HTMLTextAreaElement>(null)
  const approvalsRef = useRef<KeeperChatApprovalsHandle | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      submitAbortRef.current?.abort('tile_unmounted')
      submitAbortRef.current = null
    }
  }, [])

  useEffect(() => {
    setLocalControlToken(null)
    setFeedback(null)
    return () => {
      submitAbortRef.current?.abort('session_epoch_changed')
      submitAbortRef.current = null
    }
  }, [epoch, name])

  const observedTurn = liveKeeper.active_turn
  const turnPreview = observedTurn?.preview ?? null
  const interruptToken =
    canOperateChat
    && observedTurn !== null
    && observedTurn.lane !== 'maintenance'
    && isUuid(observedTurn.interrupt_token)
      ? observedTurn.interrupt_token
      : null

  const failing = needsRosterAttention(liveKeeper)
  const resting = isKeeperPathResting(liveKeeper)
  const retrying = liveKeeper.attention.state === 'retrying'
  const healthTone = failing
    ? 'bad'
    : resting || liveKeeper.paused
      ? 'warn'
      : retrying
        ? 'info'
        : liveKeeper.declaration?.requirements.includes('declaration_invalid')
          ? 'bad'
          : keeperHealthTone(liveKeeper.health)
  const healthLabel = failing
    ? '막힘'
    : resting
      ? '휴식 중'
      : liveKeeper.paused
        ? COMMON_COPY.paused.ko
        : retrying
          ? KEEPER_RETRYING_LABEL
          : isDeclaration
            ? NOT_STARTED_LABEL
            : keeperHealthLabel(liveKeeper.health)

  const ctxObs = observeRosterContextPct(liveKeeper)
  const ctxDetail = formatContextDetail(liveKeeper)
  const ctxTone = contextPillTone(ctxObs)
  const waitingLabel = tileWaitingLabel(liveKeeper)

  const handleInterrupt = async () => {
    if (!canOperateChat || readOnly || interruptToken === null || interruptingRef.current) return
    const curSession = authSession.peek()
    if (!canAccessKeeperChat(liveKeeper.ownership, curSession) || isSharedWorkspaceReadOnly(curSession)) return
    const startEpoch = currentSessionEpoch()
    const label = resolveCopy(KEEPER_ACTION.interrupt)
    interruptingRef.current = true
    setInterrupting(true)
    setFeedback(null)
    try {
      const res = await interruptKeeperTurnAction(name, interruptToken)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        const notice = actionNotice(label, res.value)
        pushShellToast(notice.text, notice.tone === 'bad' ? 'error' : notice.tone === 'warn' ? 'warning' : notice.tone)
        if (notice.tone === 'warn' || notice.tone === 'bad') {
          setFeedback({ tone: notice.tone, text: notice.text })
        }
        onMutated()
      } else {
        const notice = failedAction(label, res.error)
        setFeedback({ tone: notice.tone === 'bad' ? 'bad' : 'warn', text: notice.text })
        if (failureOutcome(res.error.kind) === 'unknown') onMutated()
      }
    } catch {
      if (mountedRef.current && isEpochCurrent(startEpoch)) {
        const notice = failedAction(label)
        setFeedback({ tone: 'warn', text: notice.text })
      }
    } finally {
      interruptingRef.current = false
      if (mountedRef.current && isEpochCurrent(startEpoch)) setInterrupting(false)
    }
  }

  const handleSubmit = async (intent: 'queue' | 'steer') => {
    if (!canOperateChat || readOnly || sendingRef.current) return
    const curSession = authSession.peek()
    if (!canAccessKeeperChat(liveKeeper.ownership, curSession) || isSharedWorkspaceReadOnly(curSession)) return
    const trimmed = draft.trim()
    if (trimmed === '') return

    const approvalCmd = parseApprovalCommand(trimmed)
    if (approvalCmd !== null) {
      const handled = await approvalsRef.current?.run(approvalCmd)
      if (handled && mountedRef.current) setDraft('')
      return
    }

    const startEpoch = currentSessionEpoch()
    sendingRef.current = true
    setSending(true)
    setFeedback(null)

    const controller = new AbortController()
    submitAbortRef.current = controller

    try {
      let resolvedControlToken = localControlToken ?? liveKeeper.chat_control_token
      let resolvedTurn = observedTurn

      if (intent === 'steer' && resolvedTurn !== null && resolvedTurn.lane !== 'maintenance') {
        if (resolvedControlToken === null || !isUuid(resolvedTurn.interrupt_token)) {
          const fetched = await fetchKeeperChatControl(name)
          if (!mountedRef.current || !isEpochCurrent(startEpoch) || controller.signal.aborted) return
          if (!fetched.ok) {
            if (fetched.error === 'workspace_unconfirmed' || resolvedControlToken === null) {
              setFeedback({
                tone: 'bad',
                text: 'Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.',
              })
              return
            }
          } else {
            if (fetched.value.controlToken !== null) {
              resolvedControlToken = fetched.value.controlToken
              setLocalControlToken(fetched.value.controlToken)
            }
            if (
              !isUuid(resolvedTurn.interrupt_token)
              && fetched.value.autonomousTurnToken !== null
              && isUuid(fetched.value.autonomousTurnToken)
            ) {
              resolvedTurn = { ...resolvedTurn, interrupt_token: fetched.value.autonomousTurnToken }
            }
          }
        }
      }

      const resolution = resolveSplitWallSubmitMode({
        intent,
        activeTurn: resolvedTurn,
        controlToken: resolvedControlToken,
      })

      if (resolution.kind === 'refuse') {
        setFeedback({ tone: 'warn', text: resolution.message })
        return
      }

      const res = await enqueueKeeperChat({
        keeper: name,
        message: trimmed,
        operationId: `op-${randomUuid()}`,
        mode: resolution.mode,
        signal: controller.signal,
      })

      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return

      if (res.controlToken !== null) setLocalControlToken(res.controlToken)

      if (res.accepted) {
        setDraft('')
        setFeedback({
          tone: 'ok',
          text: resolution.mode.kind === 'steer' ? '끼어들기 요청을 보냈습니다.' : '대기열에 보냈습니다.',
        })
        onMutated()
        return
      }

      if (res.error === 'session_epoch_changed' || res.error === 'aborted') return

      if (res.rejected) {
        setFeedback({ tone: 'bad', text: `전송 거절: ${res.error}` })
      } else {
        setFeedback({
          tone: 'warn',
          text: '전송 접수 여부를 확인할 수 없습니다. 전체 채팅에서 상태를 확인하세요.',
        })
        onMutated()
      }
    } finally {
      if (submitAbortRef.current === controller) submitAbortRef.current = null
      sendingRef.current = false
      if (mountedRef.current && isEpochCurrent(startEpoch)) setSending(false)
    }
  }

  const handleInputKeyDown = (e: ReactKeyboardEvent<HTMLTextAreaElement>) => {
    if (isImeComposing(e)) return
    if (isDismissEscape(e)) {
      inputRef.current?.blur()
      return
    }
    if (e.key !== 'Enter' || e.shiftKey) return
    e.preventDefault()
    void handleSubmit(e.metaKey || e.ctrlKey ? 'steer' : 'queue')
  }

  const personOwned = isPersonKeeper(liveKeeper.ownership)
  const unknownOwnership = !liveKeeper.ownership || liveKeeper.ownership.kind === 'unknown'
  const canSteerNow =
    canOperateChat
    && !readOnly
    && observedTurn !== null
    && observedTurn.lane !== 'maintenance'
    && isUuid(observedTurn.interrupt_token)

  const doing = turnPreview ? turnDoing(turnPreview) : null
  const openActivities = turnPreview?.open_activities ?? null
  const runtimeLabel = turnPreview?.runtime_id != null
    ? callWords(names, turnPreview.runtime_id)
    : assignedWords(names, liveKeeper)
  const idleStatus = !observedTurn && canOperateChat
    ? keeperStatusSentence({ keeper: liveKeeper, turnStatus: undefined, restartButton: 'none' })
    : null
  const declarationStatus = canChat && isDeclaration
    ? keeperStatusSentence({
        keeper: liveKeeper,
        turnStatus: undefined,
        restartButton: canAdminOperatorKeeper(liveKeeper.ownership, session) ? 'boot' : 'none',
      })
    : null

  const interruptTitle = observedTurn?.lane === 'maintenance'
    ? '유지보수 턴은 중단할 수 없습니다.'
    : interruptToken === null
      ? '대상 턴을 확인한 뒤 중단할 수 있습니다.'
      : '실행 중인 턴 중단'

  return html`
    <article
      className="kp-wall-tile"
      data-testid=${`split-wall-tile-${name}`}
      data-keeper=${name}
      data-in-turn=${canOperateChat && observedTurn !== null ? 'true' : 'false'}
      data-attention=${failing ? 'true' : 'false'}
      aria-label=${`${name} 라이브 타일`}
    >
      <header className="kp-wall-tile-head">
        <div className="kp-wall-tile-id">
          <${KeeperBadge}
            id=${name}
            size="sm"
            variant="sigil"
            portrait=${canOperateChat}
            beat=${canOperateChat && observedTurn !== null}
          />
          <div className="kp-wall-tile-meta">
            <div className="kp-wall-tile-name-row">
              <h3 className="kp-wall-tile-name" title=${name}>${name}</h3>
            </div>
            <div className="kp-wall-tile-pills">
              <span className="kp-pill" data-tone=${healthTone}>${healthLabel}</span>
              ${!isDeclaration && ctxObs.kind === 'value' && html`
                <span
                  className="kp-wall-tile-ctx"
                  data-ctx="true"
                  data-tone=${ctxTone}
                  title=${`컨텍스트 ${ctxDetail.label} · ${ctxDetail.tooltip}`}
                >
                  <${ContextGauge} pct=${ctxObs.data} />
                  <span>${ctxDetail.label}</span>
                </span>
              `}
              ${canOperateChat && waitingLabel !== null && html`
                <span className="kp-pill" data-tone=${isWaitingUnavailable(liveKeeper.waiting_summary) ? 'warn' : undefined}>
                  ${waitingLabel}
                </span>
              `}
            </div>
          </div>
        </div>

        <div className="kp-wall-tile-actions">
          ${canOperateChat && observedTurn !== null && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="split-tile-interrupt"
              aria-label=${`${name} 턴 중단`}
              title=${interruptTitle}
              disabled=${readOnly || interrupting || interruptToken === null}
              onClick=${() => void handleInterrupt()}
            >
              <${Square} size=${12} aria-hidden="true" />
              <span>중단</span>
            </button>
          `}
          <button
            type="button"
            className="btn-ghost"
            data-testid="split-tile-open-chat"
            aria-label=${`${name} 전체 채팅 열기`}
            title="고정 상태를 유지한 채 전체 채팅으로 이동"
            onClick=${() => onOpenFullChat(name)}
          >
            <${ExternalLink} size=${12} aria-hidden="true" />
            <span>전체 채팅 열기</span>
          </button>
          <button
            type="button"
            className="btn-ghost btn-icon"
            data-testid="split-tile-unpin"
            aria-label=${`${name} 분할 고정 해제`}
            title="분할 월에서 제거"
            onClick=${() => onUnpin(name)}
          >
            <${PinOff} size=${13} aria-hidden="true" />
          </button>
        </div>
      </header>

      <div className="kp-wall-tile-body">
        ${!canChat
          ? html`
              <div
                className="kp-wall-tile-locked"
                role="status"
                data-testid=${personOwned ? 'split-tile-owner-only' : 'split-tile-access-denied'}
              >
                ${personOwned
                  ? '개인 Keeper의 대화·실행·승인은 소유자 전용입니다.'
                  : unknownOwnership
                    ? 'Keeper 소유권을 확인할 수 없어 실시간 내용과 조작이 차단되었습니다.'
                    : '작업 공간 구성원(Admin/Worker)만 Keeper 실시간 대화와 조작에 접근할 수 있습니다.'}
              </div>
            `
          : isDeclaration && declarationStatus
            ? html`
                <div className="kp-wall-tile-locked" role="status" data-testid="split-tile-declaration">
                  ${declarationStatus.says}${declarationStatus.next !== null && ` ${declarationStatus.next}`}
                </div>
              `
            : html`
                <div className="kp-wall-tile-approvals">
                  <${KeeperChatApprovals}
                    key=${`wall-approvals:${epoch}:${name}`}
                    keeperName=${name}
                    draft=${draft}
                    handleRef=${approvalsRef}
                  />
                </div>

                ${observedTurn !== null
                  ? html`
                      <div className="kp-wall-tile-turn" data-testid="split-tile-live-turn">
                        <div className="kp-wall-tile-turn-head">
                          <span className="kp-pill" data-tone="brass">${TURN_LANE_LABELS[observedTurn.lane]}</span>
                          ${turnsObservation && observedTurn.started_at_unix > 0 && html`
                            <${KeeperTurnElapsed}
                              startedAt=${observedTurn.started_at_unix * 1000}
                              observedAt=${turnsObservation.observedAt}
                              live=${!turnsObservation.stale}
                            />
                          `}
                          ${runtimeLabel !== null && html`<span className="kp-pill">${runtimeLabel}</span>`}
                          ${turnPreview?.last_tool && html`
                            <span className="kp-pill" data-tone="info" data-testid="split-tile-last-tool">
                              ${turnPreview.last_tool}
                            </span>
                          `}
                        </div>

                        <div
                          className="kp-wall-tile-doing"
                          data-testid="split-tile-doing"
                          data-tone=${doing?.tone}
                        >
                          ${doing ? doing.phrase : TURN_RUNNING_PHRASE}
                        </div>

                        ${openActivities !== null && openActivities.length > 0 && html`
                          <${OpenWorkRows}
                            activities=${openActivities}
                            live=${turnPreview?.activity !== 'failed'}
                          />
                        `}

                        ${turnPreview?.last_failure && html`
                          <div className="kp-wall-tile-feedback" data-tone="bad" role="status" data-testid="split-tile-failure">
                            ${turnPreview.last_failure}
                          </div>
                        `}

                        ${turnPreview?.text_tail && html`
                          <pre className="kp-wall-tile-tail" data-testid="split-tile-tail">${turnPreview.text_tail}</pre>
                        `}
                      </div>
                    `
                  : html`
                      <div className="kp-wall-tile-idle" data-testid="split-tile-idle">
                        ${idleStatus && html`
                          <p className="kp-wall-tile-idle-lead" data-tone=${idleStatus.tone}>${idleStatus.says}</p>
                        `}
                        ${runtimeLabel !== null && html`
                          <p className="kp-wall-tile-idle-sub">모델: ${runtimeLabel}</p>
                        `}
                        ${liveKeeper.last_failure && html`
                          <p className="kp-wall-tile-idle-sub">최근 실패: ${liveKeeper.last_failure.cause}</p>
                        `}
                      </div>
                    `}
              `}
      </div>

      ${canOperateChat && html`
        <div className="kp-wall-tile-composer" data-testid="split-tile-composer">
          ${feedback && html`
            <p
              className="kp-wall-tile-feedback"
              data-tone=${feedback.tone}
              role=${feedback.tone === 'bad' ? 'alert' : 'status'}
              data-testid="split-tile-feedback"
            >
              ${feedback.text}
            </p>
          `}
          <textarea
            ref=${inputRef}
            className="kp-wall-tile-input"
            rows=${2}
            enterKeyHint="send"
            disabled=${readOnly}
            aria-label=${`${name} 빠른 메시지 입력`}
            placeholder=${readOnly
              ? '읽기 전용 작업 공간에서는 메시지를 보낼 수 없습니다'
              : `${name}에게 Enter 대기열 · ⌘↵ 끼어들기…`}
            value=${draft}
            onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
              setDraft(e.currentTarget.value)
              if (feedback !== null) setFeedback(null)
            }}
            onKeyDown=${handleInputKeyDown}
          />
          <div className="kp-wall-tile-composer-foot">
            <span className="kp-wall-tile-hint">
              ${observedTurn?.lane === 'maintenance'
                ? '유지보수 턴 · Enter 대기열'
                : canSteerNow
                  ? 'Enter 대기열 · ⌘↵ 끼어들기'
                  : 'Enter 보내기'}
            </span>
            <div className="kp-wall-tile-send-actions">
              <button
                type="button"
                className="btn-ghost"
                data-testid="split-tile-send-queue"
                disabled=${readOnly || sending || draft.trim() === ''}
                aria-busy=${sending}
                onClick=${() => void handleSubmit('queue')}
              >
                보내기 ↵
              </button>
              ${observedTurn !== null && html`
                <button
                  type="button"
                  className="btn-primary"
                  data-testid="split-tile-send-steer"
                  disabled=${readOnly || sending || draft.trim() === '' || !canSteerNow}
                  aria-busy=${sending}
                  title=${observedTurn.lane === 'maintenance'
                    ? '유지보수 턴에는 끼어들 수 없습니다'
                    : !isUuid(observedTurn.interrupt_token)
                      ? '대상 턴을 확인한 뒤 끼어들 수 있습니다'
                      : '실행 중인 턴을 중단하고 바로 전달 (⌘↵)'}
                  onClick=${() => void handleSubmit('steer')}
                >
                  끼어들기 ⌘↵
                </button>
              `}
            </div>
          </div>
        </div>
      `}
    </article>
  `
}

export interface KeeperSplitWallProps {
  readonly pinnedNames: readonly string[]
  readonly rosterItems: readonly KeeperRosterItem[]
  readonly turnPreviews: ReadonlySignal<FleetTurnPreviews>
  readonly turnsObservation: KeeperTurnsObservation | null
  readonly layout: SplitWallLayout
  readonly rosterCollapsed?: boolean
  readonly onToggleRoster?: () => void
  readonly onLayoutChange: (layout: SplitWallLayout) => void
  readonly onUnpinKeeper: (name: string) => void
  readonly onOpenFullChat: (name: string) => void
  readonly onExitSplitWall: () => void
  readonly onMutated: () => void
}

export function KeeperSplitWall(props: KeeperSplitWallProps) {
  const {
    pinnedNames,
    rosterItems,
    turnPreviews,
    turnsObservation,
    layout,
    rosterCollapsed,
    onToggleRoster,
    onLayoutChange,
    onUnpinKeeper,
    onOpenFullChat,
    onExitSplitWall,
    onMutated,
  } = props

  const mobile = isMobileViewport.value
  const epoch = sessionEpoch.value
  const layoutBar = useToggleToolbar(layout)

  const rosterByName = useMemo(
    () => new Map(rosterItems.map((item) => [item.name, item])),
    [rosterItems],
  )

  return html`
    <section
      className="kp-wall"
      data-testid="keeper-split-wall"
      data-layout=${layout}
      aria-label="Keeper 분할 라이브 월"
    >
      <header className="kp-wall-toolbar">
        <div className="kp-wall-toolbar-left">
          ${!mobile && rosterCollapsed && onToggleRoster && html`
            <button
              type="button"
              className="btn-ghost btn-sm kp-roster-expand-btn"
              data-testid="keeper-roster-expand-btn"
              aria-expanded=${false}
              aria-label="목록 펼치기 · Keeper 전환 (Alt+B)"
              title="목록 펼치기 (Alt+B)"
              onClick=${onToggleRoster}
            >
              <${PanelLeftOpen} size=${15} aria-hidden="true" />
              <span>목록 펼치기</span>
            </button>
          `}
          <h2 className="kp-wall-title">분할 라이브 월</h2>
          <span className="kp-pill" data-testid="split-wall-pin-count">
            ${pinnedNames.length} / ${SPLIT_WALL_MAX_PINS}
          </span>
        </div>

        <div className="kp-wall-toolbar-right">
          ${!mobile && html`
            <div
              className="kp-wall-layout-modes"
              ...${layoutBar.list}
              aria-label="분할 월 레이아웃"
            >
              <button
                type="button"
                className="kp-wall-layout-btn"
                data-testid="split-wall-layout-2-pane"
                ...${layoutBar.toggle('2-pane')}
                onClick=${() => onLayoutChange('2-pane')}
              >
                <${Columns2} size=${13} aria-hidden="true" />
                <span>2분할</span>
              </button>
              <button
                type="button"
                className="kp-wall-layout-btn"
                data-testid="split-wall-layout-2x2"
                ...${layoutBar.toggle('2x2')}
                onClick=${() => onLayoutChange('2x2')}
              >
                <${LayoutGrid} size=${13} aria-hidden="true" />
                <span>2×2</span>
              </button>
            </div>
          `}
          <button
            type="button"
            className="btn-ghost btn-sm"
            data-testid="split-wall-exit-btn"
            onClick=${onExitSplitWall}
          >
            분할 월 종료
          </button>
        </div>
      </header>

      <div
        className="kp-wall-grid"
        data-testid="split-wall-grid"
        data-layout=${layout}
        data-count=${pinnedNames.length}
      >
        ${pinnedNames.map((name) => {
          const keeper = rosterByName.get(name)
          if (!keeper) {
            return html`
              <article
                key=${`loading:${epoch}:${name}`}
                className="kp-wall-tile"
                data-testid=${`split-wall-tile-loading-${name}`}
                aria-label=${`${name} 불러오는 중`}
              >
                <header className="kp-wall-tile-head">
                  <div className="kp-wall-tile-id">
                    <h3 className="kp-wall-tile-name">${name}</h3>
                  </div>
                  <div className="kp-wall-tile-actions">
                    <button
                      type="button"
                      className="btn-ghost btn-icon"
                      data-testid="split-tile-unpin"
                      aria-label=${`${name} 분할 고정 해제`}
                      onClick=${() => onUnpinKeeper(name)}
                    >
                      <${PinOff} size=${13} aria-hidden="true" />
                    </button>
                  </div>
                </header>
                <div className="kp-wall-tile-body">
                  <div className="kp-wall-tile-locked" role="status">
                    Keeper 상태를 불러오는 중입니다…
                  </div>
                </div>
              </article>
            `
          }
          return html`
            <${SplitWallTile}
              key=${`tile:${epoch}:${name}`}
              keeper=${keeper}
              turnPreviews=${turnPreviews}
              turnsObservation=${turnsObservation}
              onUnpin=${onUnpinKeeper}
              onOpenFullChat=${onOpenFullChat}
              onMutated=${onMutated}
            />
          `
        })}
      </div>
    </section>
  `
}
