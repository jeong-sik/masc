/**
 * Right Keeper Header Hero (48px portrait.png + Candle Brass 14% halo + lifecycle controls + 5 entity tabs).
 */

import { PanelLeftOpen } from 'lucide-react'
import { KeeperDetailTabs } from './keeper-detail-tabs'
import { html } from '../../lib/html'
import {
  Fragment,
  useEffect,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { createPortal } from 'react-dom'
import { useFocusScope } from '../../../design-system/headless-react/use-focus-scope'
import {
  activeWorkspaceId,
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { formatObserved, resourceCache, type Observed } from '../../core/resource-cache'
import { useAuthenticatedPortrait } from '../../lib/portrait-cache'
import { keeperPortraitUrl, kSigil } from '../../components/keeper-badge'
import {
  KEEPER_ACTIVATION_MODES,
  type KeeperActivationMode,
} from '../../lib/keeper-activation-mode'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import {
  canAccessKeeperChat,
  canAdminOperatorKeeper,
  canShutdownKeeper,
  isOperatorKeeper,
  isPersonKeeper,
} from './keeper-access'
import {
  bootKeeperAction,
  contextPillTone,
  deleteKeeperAction,
  followKeeperToolApprovalModes,
  formatContextDetail,
  interruptKeeperTurnAction,
  isKeeperPathResting,
  loadKeeperToolApprovalModes,
  needsRosterAttention,
  observeRosterContextPct,
  pauseKeeperAction,
  resumeKeeperAction,
  shutdownKeeperAction,
  TOOL_APPROVAL_MODES_KEY,
  updateKeeperActivationModeAction,
} from './keepers-api'
import { KEEPER_RETRYING_LABEL } from '../../api/keeper-diagnostics'
import { keeperToolsPath } from '../../routes/paths'
import type { KeeperEntityTab, ResolvedRoute } from '../../routes/router'
import { isMobileViewport, isPhoneOnItsSide, keeperBarSlot, pushShellToast } from '../../shell/shell-state'
import { formatTurnLaneLabel } from './chat-blocks'
import { turnDoing } from './turn-doing'
import type { KeeperLaneFailure, KeeperRosterItem, KeeperToolApprovalModesData } from './types'
import { KeeperReason } from '../models/keeper-reason'
import { say } from '../models/words'
import { callWords } from '../runtime/call-words'
import { callNames } from '../runtime/model-names'
import { KeeperAddonChips } from './keeper-addon-chips'
import { addonMarksOf, readKeeperAddonSubscriptions, readLaneAddonDeclarations } from './keeper-addon-subscriptions'
import { channelsOf, readKeeperChannelBindings } from './keeper-channel-bindings'
import { KeeperChannelChips } from './keeper-channel-chips'
import { KeeperIdentityChips } from './keeper-identity-chips'
import { identityConnectionsOf, readKeeperIdentityConnections } from './keeper-identity-connections'
import { assignedWords } from './keeper-model-words'
import { ModelParts } from './model-parts'
import { isWaitingUnavailable, waitingCountParts } from './turn-context'
import { isImeComposing } from '../../lib/keyboard'
import {
  DEBUG_FOLD_LABEL,
  formatDueAt,
  keeperStatusSentence,
  type KeeperRestartButton,
} from './keeper-status-sentence'
import { keeperHealthLabel } from './keeper-health'
import { COMMON_COPY } from '../../lib/copy'

export interface KeeperHeaderProps {
  readonly keeper: KeeperRosterItem
  readonly turnStatus?: Observed<unknown>['kind']
  readonly panelId?: string
  readonly activeTab: KeeperEntityTab
  readonly query?: ResolvedRoute['query']
  readonly onSelectTab: (tab: KeeperEntityTab) => void
  readonly onLifecycleMutated: () => void
  readonly onDeleted: () => void
  /** One status row above a phone conversation: health, the running turn and
   *  the status menu. The name is in the bar above it; identity, links and
   *  lifecycle controls are on the Keeper's other screens. */
  readonly compact?: boolean
  readonly rosterCollapsed?: boolean
  readonly onToggleRoster?: () => void
}

// A previous provider request and the current Keeper verdict are separate.
// Include the time and the model of that request, even after the Keeper went to another order.
function LastProviderRequest({ keeper }: { readonly keeper: KeeperRosterItem }) {
  const last = keeper.last_terminal_failure
  const recorded = keeper.receipt_disposition
  const kind = recorded === undefined ? keeper.operator_disposition : recorded?.kind
  if (!last || (kind !== 'retry_later' && kind !== 'fail_open_next_runtime')) return null
  const reason = providerFailureLabel(last.kind)
  if (reason === null) return null
  return html`
    <div className="kp-meta-row" data-testid="keeper-last-provider-request">
      <span className="kp-meta-key">직전 턴</span>
      <span className="kp-meta-val">
        ${reason} · ${callWords(callNames.value, last.runtime)}
        <br />
        <time dateTime=${last.endedAt}>${formatDueAt(last.endedAt)}</time>
      </span>
    </div>
  `
}

function providerFailureLabel(kind: string): string | null {
  switch (kind) {
    case 'provider_quota_exhausted': return '제공자 사용 한도 초과'
    case 'provider_rate_limited': return '제공자 요청 빈도 제한'
    case 'provider_timeout': return '제공자 응답 시간 초과'
    case 'provider_connect_failed': return '제공자 연결 실패'
    case 'provider_network': return '제공자 네트워크 오류'
    default: return null
  }
}

function AttemptDiagnostic({ failure }: { readonly failure: KeeperLaneFailure }) {
  const title = [
    failure.runtime_id === null ? say('순서', 'Order') : callWords(callNames.value, failure.runtime_id),
    failure.dispatch,
    failure.attempt != null && failure.attempt >= 0 ? say(`${failure.attempt + 1}번째`, `call ${failure.attempt + 1}`) : null,
    failure.fault_kind,
  ].filter(Boolean).join(' · ')
  const details = [
    failure.failure_kind && failure.failure_kind !== failure.fault_kind ? failure.failure_kind : null,
    failure.provider,
    failure.network_kind,
    failure.failure_detail !== failure.summary ? failure.failure_detail : null,
  ].filter(Boolean)
  return html`
    <div className="kp-diag-lane" data-candidate-index=${failure.attempt ?? undefined}>
      <span>${title}</span>
      <div>${failure.summary}</div>
      ${details.length > 0 && html`<div className="kp-diag-lane-meta">${details.join(' · ')}</div>`}
    </div>
  `
}

const PURGE_ARTIFACTS: readonly string[] = [
  '메트릭·결정·상태 전이 로그',
  'Memory OS 스냅샷과 저널',
  'TOML 설정 및 대화 기록',
  '격리 작업 디렉터리 및 토큰',
]

const APPROVAL_RESTORE_WARNING = '승인 모드 복구 오류'

/** How many slots the header gives the marks of the Keeper's attached services. */
const HEADER_IDENTITY_SLOTS = 8

/** How many of the Add-ons the Keeper subscribes to the header draws before it counts the rest. */
const HEADER_ADDON_SLOTS = 8

const ACTIVATION_MODE_LABELS: Readonly<Record<KeeperActivationMode, string>> = {
  manual: '수동',
  on_demand: '호출 시',
  autonomous: '자율',
}

function isKeeperActivationMode(value: string): value is KeeperActivationMode {
  return (KEEPER_ACTIVATION_MODES as readonly string[]).includes(value)
}

const UNBOOTED_PHASES = new Set(['offline', 'stopped', 'crashed'])
const UNBOOTED_STATUSES = new Set(['unbooted', 'offline', 'stopped', 'crashed', 'dead'])
const LIVE_PHASES = new Set(['running', 'draining', 'restarting', 'paused'])

export function isKeeperBooted(keeper: KeeperRosterItem): boolean {
  if (keeper.keepalive_running) return true
  if (keeper.paused) return true
  const phase = keeper.phase.trim().toLowerCase()
  const status = keeper.status.trim().toLowerCase()
  if (UNBOOTED_PHASES.has(phase) || UNBOOTED_STATUSES.has(status)) return false
  return LIVE_PHASES.has(phase) || status === 'running' || status === 'active'
}

export function KeeperHeader(props: KeeperHeaderProps) {
  const { keeper } = props
  const rawPortraitUrl = keeperPortraitUrl(keeper.name, 96)
  const authenticatedPortraitSrc = useAuthenticatedPortrait(rawPortraitUrl)
  const [failedSrc, setFailedSrc] = useState<string | null>(null)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [statusMessage, setStatusMessage] = useState<{ readonly tone: 'bad'; readonly text: string } | null>(null)
  const [deleteOpen, setDeleteOpen] = useState(false)
  const [capturedDeletePhase, setCapturedDeletePhase] = useState<string | null>(null)
  const [deleteConfirmName, setDeleteConfirmName] = useState('')
  const [deleteError, setDeleteError] = useState<string | null>(null)
  const deleteModalRef = useRef<HTMLDivElement>(null)
  const deleteInputRef = useRef<HTMLInputElement>(null)
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeper.name)
  activeKeeperRef.current = keeper.name

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useFocusScope({
    containerRef: deleteModalRef,
    active: deleteOpen,
    initialFocus: () => deleteInputRef.current,
  })

  const closeDeleteModal = () => {
    setDeleteOpen(false)
    setCapturedDeletePhase(null)
    setDeleteConfirmName('')
    setDeleteError(null)
  }

  useEffect(() => {
    setStatusMessage(null)
    closeDeleteModal()
  }, [keeper.name])

  useEffect(() => {
    if (!deleteOpen) return
    queueMicrotask(() => deleteInputRef.current?.focus())
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined') {
          const otherModalOpen = Array.from(
            document.querySelectorAll('[role="dialog"][aria-modal="true"]'),
          ).some((el) => el !== deleteModalRef.current)
          if (otherModalOpen) return
        }
        event.preventDefault()
        event.stopPropagation()
        closeDeleteModal()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [deleteOpen])

  const session = authSession.value
  const isMember = canAccessMemberWorkspace(session)
  const personOwned = isPersonKeeper(keeper.ownership)
  const operatorOwned = isOperatorKeeper(keeper.ownership)
  // Turn interrupt requires Owner for Person Keeper, or member for Operator Keeper (D4).
  const canInterruptTurn = canAccessKeeperChat(keeper.ownership, session)
  const canAdminLifecycle = canAdminOperatorKeeper(keeper.ownership, session)
  const canEmergencyShutdown = canShutdownKeeper(keeper.ownership, session)
  const epoch = sessionEpoch.value
  const approvalModesObs = resourceCache.observe<KeeperToolApprovalModesData>(TOOL_APPROVAL_MODES_KEY).value
  const names = callNames.value
  const identityConnections = readKeeperIdentityConnections()
  const channelBindings = readKeeperChannelBindings()
  const addonSubscriptions = readKeeperAddonSubscriptions()
  const addonDeclarations = readLaneAddonDeclarations()

  useEffect(() => {
    if (!isMember) return
    void loadKeeperToolApprovalModes('mount')
    return followKeeperToolApprovalModes()
  }, [isMember, epoch])

  const approvalMode = isMember && operatorOwned && approvalModesObs.kind === 'value'
    ? (approvalModesObs.data.overrides[keeper.name] ?? approvalModesObs.data.defaultMode)
    : null
  const approvalModeRestoreError = isMember && operatorOwned && approvalModesObs.kind === 'value'
    ? approvalModesObs.data.restoreError
    : null

  const ctxObs = observeRosterContextPct(keeper)
  const ctxDetail = formatContextDetail(keeper)
  const ctxText = ctxObs.kind === 'value' ? ctxDetail.label : formatObserved(ctxObs, (v) => `${v}%`)
  const failing = needsRosterAttention(keeper)
  const booted = isKeeperBooted(keeper)
  const isPaused = keeper.paused || keeper.phase.trim().toLowerCase() === 'paused'
  const resting = isKeeperPathResting(keeper)
  const idleHealth = keeper.health === 'idle'
  // A fault the next attempt clears says one word; its cause is the
  // provider's, shown with the provider. Only a fault that waits on a person
  // is red here.
  const retrying = keeper.attention.state === 'retrying'
  const showHealth = !idleHealth || keeper.active_turn === null || failing || retrying || resting || keeper.paused
  const healthLabel = failing ? '막힘' : retrying ? KEEPER_RETRYING_LABEL : keeperHealthLabel(keeper.health)
  // The turn in the Chat progress line's words. The server's own sentence stays behind the pill.
  const turnPreview = keeper.active_turn?.preview ?? null
  const callingNow = turnPreview?.runtime_id ?? null
  const goesBy = assignedWords(names, keeper)
  const turnIsDoing = turnPreview ? turnDoing(turnPreview) : null
  const waitingUnavailable = isWaitingUnavailable(keeper.waiting_summary) ? keeper.waiting_summary : null
  const waitingSummary = keeper.waiting_summary && !isWaitingUnavailable(keeper.waiting_summary)
    ? keeper.waiting_summary : null
  const laneFailures = keeper.runtime_lane_failures ?? []
  const turnBreakdown = keeper.turns_24h_breakdown
  // The lifecycle button this viewer sees below, so the next step can name it.
  let restartButton: KeeperRestartButton = 'none'
  if (canAdminLifecycle && !booted) restartButton = 'boot'
  else if (canAdminLifecycle && isPaused) restartButton = 'resume'
  const status = keeperStatusSentence({ keeper, turnStatus: props.turnStatus, restartButton })
  const statusWarning = approvalModeRestoreError !== null || status.tone === 'bad' || status.tone === 'unknown'
  const waitingParts = waitingUnavailable
    ? ['대기 목록 읽기 실패']
    : waitingSummary && waitingSummary.count > 0
      ? waitingCountParts(waitingSummary)
      : []
  const waitingLabel = waitingParts.join(' · ') || null
  const metaTriggerClass = approvalMode === 'yolo' || waitingUnavailable
    ? 'kp-meta-trigger kp-meta-trigger--bad'
    : statusWarning || (waitingSummary?.state_holding_count ?? waitingSummary?.count ?? 0) > 0
      ? 'kp-meta-trigger kp-meta-trigger--warn'
      : 'kp-meta-trigger'
  const statusLabel = approvalMode === 'yolo' ? '상태 · ⚠ YOLO' : statusWarning ? '상태 · ⚠' : '상태'
  const metaTriggerLabel = html`
    <span className="kp-status-label">${statusLabel}${waitingParts.map(part => html`<span key=${part}>· ${part}</span>`)} ▾</span>
  `
  const metaName = waitingLabel ? `Keeper 런타임 상태 세부정보 · ${waitingLabel}` : 'Keeper 런타임 상태 세부정보'
  const overflowActionItems: PopoverMenuItem[] = [
    ...(canInterruptTurn && booted && keeper.active_turn === null
      ? [{
          id: 'interrupt',
          label: 'Interrupt Turn',
          description: '유휴 상태에서도 턴 중단 신호 전송',
          disabled: busyAction !== null,
          onSelect: () => void runLifecycle('Interrupt Turn', () => interruptKeeperTurnAction(keeper.name), 'chat'),
        }]
      : []),
    ...(canEmergencyShutdown && operatorOwned
      ? [{
          id: 'shutdown',
          label: 'Emergency Shutdown',
          description: 'Keeper 런타임 즉시 종료 (POST /shutdown)',
          danger: true,
          separatorBefore: canInterruptTurn && booted && keeper.active_turn === null,
          disabled: busyAction !== null,
          onSelect: () => void runLifecycle('Emergency Shutdown', () => shutdownKeeperAction(keeper.name), 'shutdown'),
        }]
      : []),
    ...(canAdminLifecycle
      ? [{
          id: 'delete',
          label: 'Delete',
          description: 'Keeper 및 모든 아티팩트 영구 삭제',
          danger: true,
          separatorBefore: !canEmergencyShutdown && canInterruptTurn && booted && keeper.active_turn === null,
          disabled: busyAction !== null,
          onSelect: () => {
            setCapturedDeletePhase(keeper.phase)
            setDeleteOpen(true)
          },
        }]
      : []),
  ]

  const runLifecycle = async (
    label: string,
    fn: () => Promise<{ ok: boolean; error?: { message: string } }>,
    tier: 'chat' | 'shutdown' | 'admin' = 'admin',
  ) => {
    const cur = authSession.peek()
    if (tier === 'chat') {
      if (!canAccessKeeperChat(keeper.ownership, cur)) return
    } else if (tier === 'shutdown') {
      if (!canShutdownKeeper(keeper.ownership, cur)) return
    } else if (!canAdminOperatorKeeper(keeper.ownership, cur)) {
      return
    }
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    setBusyAction(label)
    setStatusMessage(null)
    const res = await fn()
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    setBusyAction(null)
    if (!res.ok) {
      setStatusMessage({ tone: 'bad', text: `${label} 실패: ${res.error?.message ?? '오류'}` })
      return
    }
    setStatusMessage(null)
    pushShellToast(`${label} 요청이 처리되었습니다.`, 'success')
    props.onLifecycleMutated()
  }

  const handleConfirmDelete = async () => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(keeper.ownership, cur)) return
    const targetKeeper = keeper.name
    if (deleteConfirmName.trim() !== targetKeeper) return
    const startEpoch = currentSessionEpoch()
    setBusyAction('delete')
    setDeleteError(null)
    const res = await deleteKeeperAction(targetKeeper)
    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
    setBusyAction(null)
    if (!res.ok) {
      const msg = `삭제 실패: ${res.error.message}`
      setDeleteError(msg)
      setStatusMessage({ tone: 'bad', text: msg })
      return
    }
    setDeleteOpen(false)
    setDeleteConfirmName('')
    setDeleteError(null)
    props.onDeleted()
  }

  // A phone on its side has height for one bar above the conversation: the
  // one-row header joins the Keeper's name there, and the bar names the tabs.
  const barSlot = props.compact && isPhoneOnItsSide.value ? keeperBarSlot.value : null
  // A failed request says so in a row of its own, which the one-row bar has no room for:
  // there it stays in place, above the conversation.
  const statusRow = statusMessage && html`
    <div
      className="ap-error"
      data-tone=${statusMessage.tone}
      role="alert"
    >
      ${statusMessage.text}
    </div>
  `
  // The delete dialog is drawn outside the bar as well, above every layer of the page.
  const deleteDialog = deleteOpen && html`
    <div
      ref=${deleteModalRef}
      className="kp-modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Keeper 영구 삭제 확인"
      onClick=${(e: ReactMouseEvent) => {
        if (e.target === e.currentTarget) closeDeleteModal()
      }}
    >
      <div className="kp-modal">
        <div className="kp-card-head">
          <h3>Keeper 영구 삭제: ${keeper.name}</h3>
          <button type="button" className="btn-ghost" onClick=${closeDeleteModal}>취소</button>
        </div>
        ${deleteError && html`<div className="ap-error" role="alert">${deleteError}</div>`}
        <p className="ov-sub">다음 아티팩트가 영구 제거됩니다:</p>
        <ul>
          ${PURGE_ARTIFACTS.map((item) => html`<li key=${item}>${item}</li>`)}
        </ul>
        <${TargetLockedAction}
          target=${{
            workspaceId: activeWorkspaceId.value,
            keeper: keeper.name,
            requestId: `purge:${keeper.name}`,
            revision: capturedDeletePhase ?? keeper.phase,
          }}
          currentRevision=${keeper.phase}
          onRefresh=${() => setCapturedDeletePhase(keeper.phase)}
        >
          <input
            ref=${deleteInputRef}
            type="text"
            className="kp-input"
            placeholder=${`확인하려면 "${keeper.name}" 입력`}
            aria-label="삭제 확인 Keeper 이름"
            value=${deleteConfirmName}
            onInput=${(e: SyntheticEvent) => setDeleteConfirmName((e.currentTarget as HTMLInputElement).value)}
            onKeyDown=${(e: ReactKeyboardEvent) => {
              if (isImeComposing(e)) return
              if (e.key === 'Enter' && deleteConfirmName.trim() === keeper.name && busyAction === null) {
                e.preventDefault()
                void handleConfirmDelete()
              }
            }}
          />
          <button
            type="button"
            className="kp-btn-danger"
            disabled=${deleteConfirmName.trim() !== keeper.name || busyAction !== null}
            onClick=${() => void handleConfirmDelete()}
          >
            영구 삭제 실행
          </button>
        <//>
      </div>
    </div>
  `
  const header = html`
    <header className="kp-hero" data-compact=${props.compact ? 'true' : undefined}>
      <div className="kp-hero-top kp-hero-columns">
        <div className="kp-hero-id">
          ${props.rosterCollapsed && props.onToggleRoster && !props.compact && !isMobileViewport.value && html`
            <button
              type="button"
              className="btn-ghost btn-sm kp-roster-expand-btn"
              data-testid="keeper-roster-expand-btn"
              aria-label="목록 펼치기 · Keeper 전환 (Alt+B)"
              title="목록 펼치기 (Alt+B)"
              onClick=${props.onToggleRoster}
            >
              <${PanelLeftOpen} size=${15} aria-hidden="true" />
              <span>목록 펼치기 · Keeper 전환</span>
            </button>
          `}
          <div className="kp-hero-portrait-ring">
            ${authenticatedPortraitSrc !== null && failedSrc !== authenticatedPortraitSrc
              ? html`
                  <img
                    className="kp-hero-portrait-img"
                    src=${authenticatedPortraitSrc}
                    data-portrait-url=${rawPortraitUrl}
                    alt=${`${keeper.name} portrait`}
                    onError=${() => setFailedSrc(authenticatedPortraitSrc)}
                  />
                `
              : html`
                  <span className="kp-hero-portrait-sigil" aria-label=${keeper.name}>
                    ${kSigil(keeper.name)}
                  </span>
                `}
          </div>

          <div className="kp-hero-text">
            <h1 className=${props.compact ? 'kp-hero-name sr-only' : 'kp-hero-name'}>${keeper.name}</h1>
            <div className="kp-pill-row">
              ${personOwned && html`
                <span className="kp-pill" data-tone="info" data-testid="keeper-ownership-badge">
                  Person Keeper
                </span>
              `}
              ${showHealth && html`
                <span className="kp-pill" data-tone=${failing ? 'bad' : resting || keeper.paused ? 'warn' : retrying ? 'info' : 'ok'}>
                  ${failing ? `⚠ ${healthLabel}` : resting ? '⏸ 휴식 중' : keeper.paused ? COMMON_COPY.paused.ko : healthLabel}
                </span>
              `}
              <span
                className="kp-pill"
                data-ctx="true"
                data-tone=${contextPillTone(ctxObs)}
                title=${ctxDetail.tooltip}
              >
                Ctx ${ctxText}
              </span>
              ${keeper.active_turn && html`
                <span className="kp-pill" data-turn-pill data-tone="brass" title=${turnPreview?.status_text || undefined}>
                  ● ${formatTurnLaneLabel(keeper.active_turn.lane)}${turnIsDoing ? ` · ${turnIsDoing.phrase}` : ''}
                </span>
              `}
              <!-- A shortcut to the Fork tab: a phone reaches it from the tab picker. -->
              ${canAdminLifecycle && props.activeTab !== 'work-sandbox' && !props.compact && !isMobileViewport.value && html`
                <button type="button" className="kp-pill" data-tone="info"
                  title="분기 대기열과 부모 턴 입력 보기" onClick=${() => props.onSelectTab('work-sandbox')}>
                  Fork 흐름 ↗
                </button>
              `}
              <${PopoverMenu}
                key=${keeper.name}
                triggerLabel=${metaTriggerLabel}
                triggerClassName=${metaTriggerClass}
                triggerTestId="keeper-meta-menu"
                popoverTestId="keeper-meta-popover"
                popoverClassName="kp-meta-popover"
                fitViewport=${barSlot !== null}
                role="dialog"
                ariaLabel=${metaName}
                triggerTitle=${[
                  status.says,
                  waitingSummary?.primary_reason ?? waitingUnavailable?.reason,
                  approvalMode === 'yolo' ? '도구 승인: YOLO (자동 통과)' : null,
                  approvalModeRestoreError ? APPROVAL_RESTORE_WARNING : null,
                ].filter(Boolean).join(' · ')}
              >
                <p className="kp-status-says" data-tone=${status.tone} data-testid="keeper-status-says">${status.says}</p>
                ${status.next !== null && html`
                  <p className="kp-status-next" data-testid="keeper-status-next">${status.next}</p>
                `}
                ${callingNow !== null && html`
                  <div className="kp-meta-row" data-testid="keeper-model-now">
                    <span className="kp-meta-key">${say('지금 부르는 모델', 'Calling now')}</span>
                    <span className="kp-meta-val">${callWords(names, callingNow)}</span>
                  </div>
                `}
                ${goesBy !== null && html`
                  <div className="kp-meta-row" data-testid="keeper-goes-by">
                    <span className="kp-meta-key">${personOwned ? say('모델', 'Model') : say('모델 순서', 'Model order')}</span>
                    <span className="kp-meta-val">${goesBy}</span>
                  </div>
                `}
                ${canAdminLifecycle && html`
                  <div className="kp-models"><${ModelParts}><${KeeperReason} name=${keeper.name} /><//></div>
                `}
                <${LastProviderRequest} keeper=${keeper} />
                ${approvalMode !== null && html`
                  <div className="kp-meta-row">
                    <span className="kp-meta-key">도구 승인</span>
                    <span className="kp-meta-val">
                      ${approvalMode === 'yolo' ? '⚠ YOLO (자동 통과)' : approvalMode}
                    </span>
                  </div>
                `}
                ${approvalModeRestoreError && html`
                  <p className="kp-status-next">도구 승인 설정을 다시 읽지 못했습니다.</p>
                `}
                ${waitingSummary && waitingLabel && html`
                  <section className="kp-status-waiting" aria-label=${waitingLabel}>
                    <strong>${waitingLabel}</strong>
                    ${waitingSummary.due_at && !waitingSummary.heads.some(head => head.due_at === waitingSummary.due_at) && html`
                      <span> · 가장 이른 예정 ${formatDueAt(waitingSummary.due_at)}</span>
                    `}
                    ${waitingSummary.heads.map((head, place) => html`
                      <div
                        className="kp-diag-lane-meta"
                        key=${place}
                        title=${head.next_action ? `서버 다음 단계: ${head.next_action}` : undefined}
                      >
                        <span>${head.what}</span>
                        ${head.source === 'runtime_quota_spent'
                          ? html`
                              <span>${head.due_at ? `가장 빠른 한도 초기화 예정 ${formatDueAt(head.due_at)}` : '초기화 시각 미확인'}</span>
                              ${canAdminLifecycle && head.next_action === 'assign_a_route_with_open_quota' && html`
                                <span>${say('한도가 남은 다른 순서가 있으면 「설정」의 「모델 순서」에서 바꾸세요.', 'If another order has quota left, change to it under “Model order” in “Settings”.')}</span>
                              `}
                            `
                          : head.due_at && html`<span>예정 ${formatDueAt(head.due_at)}</span>`}
                      </div>
                    `)}
                    ${waitingSummary.heads.length === 0 && waitingSummary.primary_reason && html`
                      <div>${waitingSummary.primary_reason}</div>
                    `}
                  </section>
                `}
                ${waitingUnavailable && html`
                  <div className="kp-status-waiting">
                    대기 목록을 읽지 못했습니다.${waitingUnavailable.reason && ` · ${waitingUnavailable.reason}`}
                  </div>
                `}
                <details className="ap-disclosure kp-diag-fold">
                  <summary className="ap-disclosure-trigger">${DEBUG_FOLD_LABEL}</summary>
                  <section className="kp-diag-body" aria-label="Keeper 런타임 진단" tabIndex="0">
                    <div className="kp-diag-row kp-diag-readings">
                      phase=${keeper.phase} · health=${keeper.health}
                      ${keeper.next_action ? ` · next_action=${keeper.next_action}` : ''}
                      ${keeper.operator_disposition ? ` · disposition=${keeper.operator_disposition}` : ''}
                      ${keeper.operator_disposition_reason ? ` (${keeper.operator_disposition_reason})` : ''}
                    </div>
                    ${keeper.receipt_disposition &&
                      (keeper.receipt_disposition.kind !== keeper.operator_disposition ||
                        keeper.receipt_disposition.reason !== keeper.operator_disposition_reason) && html`
                      <div className="kp-diag-row">
                        <strong>직전 영수증</strong> · ${keeper.receipt_disposition.kind} (${keeper.receipt_disposition.reason})
                      </div>
                    `}
                    ${keeper.directory_issue && html`
                      <div className="kp-diag-row"><strong>설정 오류</strong>: ${keeper.directory_issue}</div>
                    `}
                    ${keeper.runtime_blocker_summary && html`
                      <div className="kp-diag-row">
                        <strong>차단 사유</strong>: ${keeper.runtime_blocker_summary}
                        ${keeper.runtime_blocker_signature && html` <span className="kp-roster-sub">(${keeper.runtime_blocker_signature})</span>`}
                        ${keeper.runtime_blocker_class && html` <span className="kp-roster-sub">[${keeper.runtime_blocker_class}]</span>`}
                      </div>
                    `}
                    ${resting && keeper.runtime_path_rest && html`
                      <div className="kp-diag-row">
                        <strong>${say('쉬는 모델', 'Resting model')}</strong>: ${keeper.runtime_path_rest.runtime_id != null ? callWords(names, keeper.runtime_path_rest.runtime_id) : goesBy}
                        ${keeper.runtime_path_rest.release_at ? ` · 해제 ${keeper.runtime_path_rest.release_at}` : ''}
                        ${keeper.runtime_path_rest.release_basis ? ` (${keeper.runtime_path_rest.release_basis})` : ''}
                      </div>
                    `}
                    ${keeper.last_failure && html`
                      <div className="kp-diag-row"><strong>최근 실패</strong>: ${keeper.last_failure.cause}</div>
                    `}
                    ${laneFailures.length > 0 && html`
                      <div className="kp-diag-row">
                        <strong>${say('부른 모델별 오류', 'Errors by model called')}</strong>
                        <div className="kp-diag-lane-detail">
                          ${laneFailures.map((failure, idx) => html`
                            <${AttemptDiagnostic} key=${idx} failure=${failure} />
                          `)}
                        </div>
                      </div>
                    `}
                    ${approvalModeRestoreError && html`
                      <div className="kp-diag-row"><strong>${APPROVAL_RESTORE_WARNING}</strong>: ${approvalModeRestoreError}</div>
                    `}
                    ${turnBreakdown && (turnBreakdown.failed > 0 || turnBreakdown.rested > 0) && html`
                      <div className="kp-diag-row">
                        <strong>24h 턴 내역</strong>: 성공 ${turnBreakdown.ok} · 휴식 ${turnBreakdown.rested} · 실패 ${turnBreakdown.failed}
                        <div className="kp-diag-lane-meta">시작 계기: 예약 ${turnBreakdown.causes.scheduled} · 반응 ${turnBreakdown.causes.reacted} · 채팅 ${turnBreakdown.causes.chat} · 스스로 ${turnBreakdown.causes.own} · 모름 ${turnBreakdown.causes.unknown}</div>
                      </div>
                    `}
                  </section>
                </details>
              <//>
              <span className="kp-hero-links">
                <${KeeperChannelChips} channels=${channelsOf(channelBindings, keeper.name)} size="md" />
                <${KeeperIdentityChips}
                  connections=${identityConnectionsOf(identityConnections, keeper.name)}
                  slots=${HEADER_IDENTITY_SLOTS}
                  size="md"
                  href=${isMobileViewport.value ? undefined : `#${keeperToolsPath(keeper.name)}`}
                />
                <${KeeperAddonChips}
                  addons=${addonMarksOf(addonSubscriptions, keeper.name, addonDeclarations)}
                  slots=${HEADER_ADDON_SLOTS}
                  size="md"
                />
              </span>
            </div>
          </div>
        </div>

        ${canAdminLifecycle
          ? html`
              <div className="kp-lifecycle-bar" role="group" aria-label="Keeper 수명주기 제어">
                <label className="kp-activation-mode">
                  <span>활성화</span>
                  <select
                    data-testid="keeper-activation-mode-select"
                    aria-label="Keeper 활성화 모드"
                    value=${keeper.activation_mode}
                    disabled=${busyAction !== null}
                    onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
                      const next = event.currentTarget.value
                      if (next === keeper.activation_mode || !isKeeperActivationMode(next)) return
                      void runLifecycle('활성화 모드', () =>
                        updateKeeperActivationModeAction(keeper.name, next),
                      )
                    }}
                  >
                    ${[
                      ...KEEPER_ACTIVATION_MODES,
                      ...(isKeeperActivationMode(keeper.activation_mode)
                        ? []
                        : [keeper.activation_mode]),
                    ].map((mode) => html`
                      <option key=${mode} value=${mode}>
                        ${isKeeperActivationMode(mode) ? ACTIVATION_MODE_LABELS[mode] : mode}
                      </option>
                    `)}
                  </select>
                </label>
                ${!booted && html`
                  <button
                    type="button"
                    className="btn-primary"
                    disabled=${busyAction !== null}
                    onClick=${() => void runLifecycle('Boot', () => bootKeeperAction(keeper.name))}
                  >
                    Boot
                  </button>
                `}
                ${booted && (isPaused
                  ? html`
                      <button
                        type="button"
                        className="btn-primary"
                        disabled=${busyAction !== null}
                        onClick=${() => void runLifecycle('Resume', () => resumeKeeperAction(keeper.name))}
                      >
                        Resume
                      </button>
                    `
                  : html`
                      <button
                        type="button"
                        className="btn-ghost"
                        disabled=${busyAction !== null}
                        onClick=${() => void runLifecycle('Pause', () => pauseKeeperAction(keeper.name))}
                      >
                        Pause
                      </button>
                    `)}
                ${keeper.active_turn !== null && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${busyAction !== null}
                    data-interrupt="true"
                    onClick=${() => void runLifecycle('Interrupt Turn', () => interruptKeeperTurnAction(keeper.name), 'chat')}
                  >
                    Interrupt Turn
                  </button>
                `}
                <${PopoverMenu}
                  align="right"
                  triggerLabel="⋯"
                  triggerClassName="btn-ghost"
                  triggerTestId="keeper-actions-menu"
                  popoverTestId="keeper-actions-popover"
                  ariaLabel="Keeper 추가 작업"
                  items=${overflowActionItems}
                />
              </div>
            `
          : personOwned
            ? html`
                <div className="kp-lifecycle-bar" role="group" aria-label="개인 Keeper 긴급 제어">
                  ${canInterruptTurn && keeper.active_turn !== null && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busyAction !== null}
                      data-interrupt="true"
                      onClick=${() => void runLifecycle('Interrupt Turn', () => interruptKeeperTurnAction(keeper.name), 'chat')}
                    >
                      Interrupt Turn
                    </button>
                  `}
                  ${canEmergencyShutdown && html`
                    <button
                      type="button"
                      className="kp-btn-danger"
                      data-testid="keeper-emergency-shutdown-btn"
                      disabled=${busyAction !== null}
                      onClick=${() => void runLifecycle('Emergency Shutdown', () => shutdownKeeperAction(keeper.name), 'shutdown')}
                    >
                      Emergency Shutdown
                    </button>
                  `}
                  <span className="kp-pill" data-testid="keeper-person-privacy-pill">개인 소유 Keeper</span>
                </div>
              `
            : html`
                <div className="kp-lifecycle-bar" role="group" aria-label="Keeper 수명주기 제어">
                  ${canInterruptTurn && keeper.active_turn !== null && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busyAction !== null}
                      data-interrupt="true"
                      onClick=${() => void runLifecycle('Interrupt Turn', () => interruptKeeperTurnAction(keeper.name), 'chat')}
                    >
                      Interrupt Turn
                    </button>
                  `}
                  ${canInterruptTurn && overflowActionItems.length > 0 && html`
                    <${PopoverMenu}
                      align="right"
                      triggerLabel="⋯"
                      triggerClassName="btn-ghost"
                      triggerTestId="keeper-actions-menu"
                      popoverTestId="keeper-actions-popover"
                      ariaLabel="Keeper 추가 작업"
                      items=${overflowActionItems}
                    />
                  `}
                  <span className="kp-pill" data-testid="keeper-lifecycle-admin-locked">수명주기 제어: 관리자 전용</span>
                </div>
              `}
      </div>

      ${!barSlot && statusRow}

      ${!barSlot && html`<${KeeperDetailTabs} activeTab=${props.activeTab} query=${props.query ?? {}} panelId=${props.panelId} onSelectTab=${props.onSelectTab} />`}

      ${!barSlot && deleteDialog}
    </header>
  `
  return barSlot ? html`<${Fragment}>${createPortal(header, barSlot)}${statusRow}${deleteDialog}<//>` : header
}
