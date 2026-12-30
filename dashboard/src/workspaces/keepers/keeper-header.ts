/**
 * Right Keeper Header Hero (48px portrait.png + Candle Brass 14% halo + lifecycle controls + 5 entity tabs).
 */

import { PanelLeftOpen } from 'lucide-react'
import { KeeperDetailTabs } from './keeper-detail-tabs'
import { html } from '../../lib/html'
import {
  Fragment,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { createPortal } from 'react-dom'
import { useFocusScope } from '../../lib/use-focus-scope'
import {
  activeWorkspaceId,
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { formatObserved, resourceCache, type Observed } from '../../core/resource-cache'
import { isUuid } from '../../lib/uuid'
import { actionNotice, failedAction, type KeeperActionNotice } from './keeper-lifecycle-feedback'
import type { KeeperReceipt } from './keeper-lifecycle-receipt'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useAuthenticatedPortrait } from '../../lib/portrait-cache'
import { keeperPortraitUrl, kSigil } from '../../components/keeper-badge'
import { useBackdropPress } from '../../lib/backdrop-press'
import { configChoiceWord } from '../../lib/config-choice-words'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import {
  canAccessKeeperChat,
  canAdminOperatorKeeper,
  canShutdownKeeper,
  isOperatorKeeper,
  isPersonKeeper,
} from './keeper-access'
import { keeperChatDraftScope } from './keeper-chat-draft'
import { captureDeletionDrafts, deletionRequests, unconfirmedDeletion } from './keeper-deletion-drafts'
import { failureOutcome } from '../runtime/write-outcome'
import {
  bootKeeperAction,
  deleteKeeperAction,
  prepareKeeperDeletion,
  type KeeperDeletionTarget,
  interruptKeeperTurnAction,
  pauseKeeperAction,
  resumeKeeperAction,
  shutdownKeeperAction,
} from './keeper-lifecycle-api'
import {
  contextPillTone,
  formatContextDetail,
  needsRosterAttention,
  observeRosterContextPct,
} from './keeper-roster-view'
import {
  APPROVAL_WORDS,
  followKeeperToolApprovalModes,
  loadKeeperToolApprovalModes,
  TOOL_APPROVAL_MODES_KEY,
  toolApprovalModeOf,
} from './keeper-tool-approval-modes'
import { KEEPER_ACTION } from './keeper-action-words'
import { isKeeperPathResting, KEEPER_RETRYING_LABEL, type SharedKeeperLaneFailure } from '../../api/keeper-diagnostics'
import { keeperPath, keeperToolsPath } from '../../routes/paths'
import type { KeeperEntityTab, ResolvedRoute } from '../../routes/router'
import { isMobileViewport, isPhoneOnItsSide, keeperBarSlot, pushShellToast } from '../../shell/shell-state'
import { TURN_LANE_LABELS } from './chat-blocks'
import { turnDoing } from './turn-doing'
import type { KeeperRosterItem, KeeperToolApprovalModesData } from './types'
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
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import {
  DEBUG_FOLD_LABEL,
  formatDueAt,
  keeperStatusSentence,
  type KeeperRestartButton,
} from './keeper-status-sentence'
import { keeperHealthLabel, keeperHealthTone, NOT_STARTED_LABEL, parseKeeperPhase } from './keeper-health'
import { COMMON_COPY, resolveCopy, type BilingualCopy } from '../../lib/copy'

export interface KeeperHeaderProps {
  readonly keeper: KeeperRosterItem
  readonly turnStatus?: Observed<unknown>['kind']
  readonly panelId?: string
  readonly activeTab: KeeperEntityTab
  readonly query?: ResolvedRoute['query']
  readonly onSelectTab: (tab: KeeperEntityTab) => void
  readonly onLifecycleMutated: () => void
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
  const kind = keeper.receipt_disposition?.kind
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
    case 'provider_payment_required': return '구독이나 결제 문제로 거절됨'
    case 'provider_rate_limited': return '제공자 요청 빈도 제한'
    case 'provider_timeout': return '제공자 응답 시간 초과'
    case 'provider_connect_failed': return '제공자 연결 실패'
    case 'provider_network': return '제공자 네트워크 오류'
    default: return null
  }
}

function AttemptDiagnostic({ failure }: { readonly failure: SharedKeeperLaneFailure }) {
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

/** The button that changes whether this Keeper runs. The phase decides it: the status and health words say
 *  "offline" for every phase but running. The server starts or resumes no lane that is still draining or
 *  restarting, so such a lane offers neither. */
function keeperLaneButton(
  { phase, paused, keepalive_running }: Pick<KeeperRosterItem, 'phase' | 'paused' | 'keepalive_running'>,
): 'boot' | 'resume' | 'pause' | 'none' {
  switch (parseKeeperPhase(phase)) {
    case 'running':
      return paused ? 'resume' : 'pause'
    case 'draining':
    case 'restarting':
      return paused ? 'none' : 'pause'
    case 'paused':
      return 'resume'
    case 'offline':
    case 'stopped':
    case 'crashed':
      return paused ? 'resume' : 'boot'
    // A row whose record the server could not read carries no phase, only whether the lane runs.
    case null:
      if (paused) return 'resume'
      return keepalive_running ? 'pause' : 'boot'
  }
}

export function KeeperHeader(props: KeeperHeaderProps) {
  const { keeper } = props
  const rawPortraitUrl = keeperPortraitUrl(keeper.name, 96)
  const authenticatedPortraitSrc = useAuthenticatedPortrait(rawPortraitUrl)
  const [failedSrc, setFailedSrc] = useState<string | null>(null)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const [statusMessage, setStatusMessage] = useState<KeeperActionNotice | null>(null)
  const changing = useRef(false)
  const [deleteOpen, setDeleteOpen] = useState(false)
  const [deleteTarget, setDeleteTarget] = useState<KeeperDeletionTarget | null>(null)
  const deleteGeneration = useRef(0)
  const [deleteConfirmName, setDeleteConfirmName] = useState('')
  const [deleteError, setDeleteError] = useState<string | null>(null)
  const deleting = useRef(false)
  const pending = deletionRequests.value.some(item => item.keeper === keeper.name && item.operation !== null)
  const deleteModalRef = useRef<HTMLDivElement>(null)
  const deleteInputRef = useRef<HTMLInputElement>(null)
  const mountedRef = useRef(true)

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

  const prepareDelete = async () => {
    const generation = ++deleteGeneration.current
    setDeleteOpen(true)
    setDeleteTarget(null)
    setDeleteConfirmName('')
    setDeleteError(null)
    const target = await prepareKeeperDeletion(keeper.name, keeper.phase)
    if (!mountedRef.current || generation !== deleteGeneration.current) return
    if (target.ok) setDeleteTarget(target.value)
    else setDeleteError(target.error.message)
  }

  useEffect(() => {
    if (deleteTarget) deleteInputRef.current?.focus()
  }, [deleteTarget])

  const closeDeleteModal = () => {
    deleteGeneration.current++
    setDeleteOpen(false)
    setDeleteTarget(null)
    setDeleteConfirmName('')
    setDeleteError(null)
  }
  const backdrop = useBackdropPress(closeDeleteModal)

  useEffect(() => {
    if (!deleteOpen) return
    queueMicrotask(() => deleteInputRef.current?.focus())
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (hasOpenModalDialog(undefined, { excluding: deleteModalRef.current })) return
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
  // Even if the second path read outlives this dialog, it cannot submit
  // for a closed dialog, another Keeper or a changed lifecycle phase.
  const liveDeletion = useRef<KeeperDeletionTarget | null>(null)
  useLayoutEffect(() => {
    liveDeletion.current = canAdminLifecycle && !pending && deleteTarget?.name === keeper.name
      && deleteTarget.phase === keeper.phase && deleteTarget.epoch === epoch ? deleteTarget : null
    return () => { liveDeletion.current = null }
  }, [keeper.name, keeper.phase, canAdminLifecycle, pending, epoch, deleteTarget])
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

  const approvalMode = isMember && operatorOwned ? toolApprovalModeOf(keeper.name) : null
  const approvalModeRestoreError = isMember && operatorOwned && approvalModesObs.kind === 'value'
    ? approvalModesObs.data.restoreError
    : null

  const ctxObs = observeRosterContextPct(keeper)
  const ctxDetail = formatContextDetail(keeper)
  const ctxText = ctxObs.kind === 'value' ? ctxDetail.label : formatObserved(ctxObs, (v) => `${v}%`)
  const failing = needsRosterAttention(keeper)
  const laneButton = keeperLaneButton(keeper)
  const booted = laneButton !== 'boot'
  const resting = isKeeperPathResting(keeper)
  const idleHealth = keeper.health === 'idle'
  // A fault the next attempt clears says one word; its cause is the
  // provider's, shown with the provider. Only a fault that waits on a person
  // is red here.
  const retrying = keeper.attention.state === 'retrying'
  const showHealth = !idleHealth || keeper.active_turn === null || failing || retrying || resting || keeper.paused
  const healthLabel = failing ? '막힘' : retrying ? KEEPER_RETRYING_LABEL : keeper.declaration ? NOT_STARTED_LABEL : keeperHealthLabel(keeper.health)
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
  const restartButton: KeeperRestartButton = canAdminLifecycle && laneButton !== 'pause' ? laneButton : 'none'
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
  const statusLabel = approvalMode === 'yolo' ? '상태 · ⚠ 묻지 않음' : statusWarning ? '상태 · ⚠' : '상태'
  const metaTriggerLabel = html`
    <span className="kp-status-label">${statusLabel}${waitingParts.map(part => html`<span key=${part}>· ${part}</span>`)} ▾</span>
  `
  const metaName = waitingLabel ? `Keeper 런타임 상태 세부정보 · ${waitingLabel}` : 'Keeper 런타임 상태 세부정보'
  const observed = keeper.active_turn
  const interruptToken = observed?.lane !== 'maintenance' && isUuid(observed?.interrupt_token)
    ? observed.interrupt_token : null
  const unavailable = observed?.lane === 'maintenance'
    ? say('유지보수 턴은 중단할 수 없습니다.', 'A maintenance turn cannot be interrupted.')
    : say('대상 턴을 확인한 뒤 중단할 수 있습니다.', 'A confirmed running turn is required.')
  const stopObserved = () => {
    if (interruptToken === null) return
    void runLifecycle(KEEPER_ACTION.interrupt, () => interruptKeeperTurnAction(keeper.name, interruptToken), 'chat')
  }
  const overflowActionItems: PopoverMenuItem[] = [
    ...(canInterruptTurn && booted && keeper.active_turn === null
      ? [{
          id: 'interrupt',
          label: resolveCopy(KEEPER_ACTION.interrupt),
          description: unavailable,
          disabled: interruptToken === null || busyAction !== null,
          onSelect: stopObserved,
        }]
      : []),
    ...(canEmergencyShutdown && operatorOwned
      ? [{
          id: 'shutdown',
          label: resolveCopy(KEEPER_ACTION.shutdown),
          description: say('하던 일이 있어도 끄고, 다시 켤 때까지 꺼 둡니다', 'Turns the Keeper off even in the middle of a turn, until it is started again'),
          danger: true,
          separatorBefore: canInterruptTurn && booted && keeper.active_turn === null,
          disabled: busyAction !== null,
          onSelect: () => void runLifecycle(KEEPER_ACTION.shutdown, () => shutdownKeeperAction(keeper.name), 'shutdown'),
        }]
      : []),
    ...(canAdminLifecycle
      ? [{
          id: 'delete',
          label: resolveCopy(KEEPER_ACTION.delete),
          description: say('설정, 기억, 대화까지 모두 지웁니다', 'Removes its settings, memory and conversation'),
          danger: true,
          separatorBefore: !canEmergencyShutdown && canInterruptTurn && booted && keeper.active_turn === null,
          disabled: busyAction !== null || pending,
          onSelect: () => void prepareDelete(),
        }]
      : []),
  ]

  const runLifecycle = async (
    action: BilingualCopy,
    fn: () => Promise<Result<KeeperReceipt, ApiError>>,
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
    if (changing.current || deleting.current) return
    const label = resolveCopy(action)
    const startEpoch = currentSessionEpoch()
    changing.current = true
    setBusyAction(label)
    setStatusMessage(null)
    let notice: KeeperActionNotice
    let refresh = true
    try {
      const res = await fn()
      if (res.ok) notice = actionNotice(label, res.value)
      else {
        notice = failedAction(label, res.error)
        refresh = failureOutcome(res.error.kind) === 'unknown'
      }
    } catch {
      notice = failedAction(label)
    } finally {
      changing.current = false
      if (mountedRef.current && isEpochCurrent(startEpoch)) setBusyAction(null)
    }
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (notice.tone === 'success' || notice.tone === 'info') {
      pushShellToast(notice.text, notice.tone)
    } else {
      setStatusMessage(notice)
    }
    if (refresh) props.onLifecycleMutated()
  }

  const handleConfirmDelete = async () => {
    const cur = authSession.peek()
    if (!canAdminOperatorKeeper(keeper.ownership, cur) || pending || deleting.current || changing.current) return
    const targetKeeper = keeper.name
    if (!deleteTarget || liveDeletion.current !== deleteTarget
      || deleteConfirmName.trim() !== targetKeeper) return
    const generation = deleteGeneration.current
    const startEpoch = currentSessionEpoch()
    const remember = captureDeletionDrafts(targetKeeper, keeperChatDraftScope(keeper, cur, startEpoch), startEpoch)
    deleting.current = true
    setBusyAction('delete')
    setStatusMessage(null)
    setDeleteError(null)
    try {
      const res = await deleteKeeperAction(deleteTarget, () =>
        mountedRef.current && deleteGeneration.current === generation && liveDeletion.current === deleteTarget)
      if (!isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (failureOutcome(res.error.kind) !== 'refused') unconfirmedDeletion(targetKeeper)
        if (!mountedRef.current) return
        setBusyAction(null)
        if (generation !== deleteGeneration.current) return
        setDeleteTarget(null)
        setDeleteConfirmName('')
        const msg = failureOutcome(res.error.kind) === 'refused'
          ? `삭제 거절 · ${res.error.message}`
          : '삭제 접수 여부를 확인할 수 없습니다. 다시 보내기 전에 삭제 기록을 확인하세요.'
        setDeleteError(msg)
        setStatusMessage({ tone: 'bad', text: msg })
        return
      }
      remember(res.value)
      if (mountedRef.current) {
        closeDeleteModal()
        setBusyAction(null)
      }
    } finally {
      deleting.current = false
    }
  }

  // A phone on its side has height for one bar above the conversation: the
  // one-row header joins the Keeper's name there, and the bar names the tabs.
  const barSlot = props.compact && isPhoneOnItsSide.value ? keeperBarSlot.value : null
  // A failed request says so in a row of its own, which the one-row bar has no room for:
  // there it stays in place, above the conversation.
  const statusRow = statusMessage && html`
    <div className="ap-error" data-tone=${statusMessage.tone} role="alert">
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
      ...${backdrop}
    >
      <div className="kp-modal">
        <div className="kp-card-head">
          <h3>Keeper 영구 삭제: ${keeper.name}</h3>
          <button type="button" className="btn-ghost" onClick=${closeDeleteModal}>취소</button>
        </div>
        ${deleteError && html`<div className="ap-error" role="alert">${deleteError}</div>`}
        <p className="ov-sub">다음 산출물이 영구 제거됩니다:</p>
        <ul>
          ${PURGE_ARTIFACTS.map((item) => html`<li key=${item}>${item}</li>`)}
        </ul>
        ${deleteTarget ? html`
          <p className="ov-sub">작업 공간 <code>${deleteTarget.workspace.base_path}</code> · MASC <code>${deleteTarget.workspace.masc_root}</code></p>
        ` : deleteError
          ? html`<button type="button" className="btn-ghost" onClick=${() => void prepareDelete()}>삭제 대상 다시 확인</button>`
          : html`<p role="status">삭제할 작업 공간을 확인하고 있습니다.</p>`}
        <${TargetLockedAction}
          target=${{
            workspaceId: deleteTarget?.workspaceId ?? activeWorkspaceId.value,
            keeper: deleteTarget?.name ?? keeper.name,
            requestId: `purge:${deleteTarget?.name ?? keeper.name}`,
            revision: (deleteTarget ? deleteTarget.phase : keeper.phase) ?? 'unknown',
          }}
          lockedEpoch=${deleteTarget?.epoch}
          currentRevision=${keeper.phase ?? 'unknown'}
          onRefresh=${() => void prepareDelete()}
        >
          <input
            ref=${deleteInputRef}
            type="text"
            className="kp-input"
            placeholder=${`확인하려면 "${keeper.name}" 입력`}
            aria-label="삭제 확인 Keeper 이름"
            disabled=${!deleteTarget || deleteTarget.name !== keeper.name || busyAction !== null}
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
            disabled=${!deleteTarget || deleteTarget.name !== keeper.name || deleteConfirmName.trim() !== keeper.name || busyAction !== null}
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
              aria-expanded=${false}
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
            <h1 className=${props.compact ? 'kp-hero-name sr-only' : 'kp-hero-name'} title=${keeper.name}>${keeper.name}</h1>
            <div className="kp-pill-row">
              ${personOwned && html`
                <span className="kp-pill" data-tone="info" data-testid="keeper-ownership-badge">
                  Person Keeper
                </span>
              `}
              ${showHealth && html`
                <span className="kp-pill" data-tone=${failing ? 'bad' : resting || keeper.paused ? 'warn' : retrying ? 'info' : keeper.declaration?.requirements.includes('declaration_invalid') ? 'bad' : keeperHealthTone(keeper.health)}>
                  ${failing ? `⚠ ${healthLabel}` : resting ? '⏸ 휴식 중' : keeper.paused ? COMMON_COPY.paused.ko : healthLabel}
                </span>
              `}
              <!-- A Keeper that never started has no context to measure and no fork to show. -->
              ${!keeper.declaration && html`
                <span
                  className="kp-pill"
                  data-ctx="true"
                  data-tone=${contextPillTone(ctxObs)}
                  title=${ctxDetail.tooltip}
                >
                  컨텍스트 ${ctxText}
                </span>
              `}
              ${keeper.active_turn && html`
                <span className="kp-pill" data-turn-pill data-tone="brass" title=${turnPreview?.status_text || undefined}>
                  ● ${TURN_LANE_LABELS[keeper.active_turn.lane]}${turnIsDoing ? ` · ${turnIsDoing.phrase}` : ''}
                </span>
              `}
              <!-- A shortcut to the Fork tab: a phone reaches it from the tab picker. -->
              ${canAdminLifecycle && !keeper.declaration && props.activeTab !== 'work-sandbox' && !props.compact && !isMobileViewport.value && html`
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
                  approvalMode === 'yolo' ? `대화 중 승인: ${APPROVAL_WORDS.yolo}` : null,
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
                ${keeper.activation_mode !== null && html`<div className="kp-meta-row" data-testid="keeper-activation-mode">
                  <span className="kp-meta-key">${say('언제 일하나', 'When it works')}</span>
                  <span className="kp-meta-val">
                    ${configChoiceWord('keeper.activation_mode', keeper.activation_mode)}
                    ${canAdminLifecycle && html` · <a className="kp-models-link" href=${`#${keeperPath(keeper.name, 'config')}`}>${say('설정에서 고치기', 'Change it in Settings')}</a>`}
                  </span>
                </div>`}
                ${canAdminLifecycle && html`
                  <div className="kp-models"><${ModelParts}><${KeeperReason} name=${keeper.name} /><//></div>
                `}
                <${LastProviderRequest} keeper=${keeper} />
                ${approvalMode !== null && html`
                  <div className="kp-meta-row">
                    <span className="kp-meta-key">대화 중 승인</span>
                    <span className="kp-meta-val">
                      ${approvalMode === 'yolo' ? '⚠ ' : ''}${APPROVAL_WORDS[approvalMode]}
                      ${canAdminLifecycle && html` · <a className="kp-models-link" href=${`#${keeperPath(keeper.name, 'config')}`}>${say('설정에서 고치기', 'Change it in Settings')}</a>`}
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
                    ${keeper.boot_refusal && html`
                      <div className="kp-diag-row"><strong>켜지 못한 까닭</strong>: ${keeper.boot_refusal}</div>
                    `}
                    ${keeper.runtime_blocker_summary && html`
                      <div className="kp-diag-row">
                        <strong>차단 사유</strong>: ${keeper.runtime_blocker_summary}
                        ${keeper.runtime_blocker_signature && html` <span className="kp-roster-sub">(${keeper.runtime_blocker_signature})</span>`}
                      </div>
                    `}
                    ${resting && keeper.runtime_path_rest && html`
                      <div className="kp-diag-row">
                        <strong>${say('쉬는 모델', 'Resting model')}</strong>: ${keeper.runtime_path_rest.runtime_id != null ? callWords(names, keeper.runtime_path_rest.runtime_id) : goesBy}
                        ${keeper.runtime_path_rest.release_at ? ` · 해제 ${formatDueAt(keeper.runtime_path_rest.release_at)}` : ''}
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
                        <div className="kp-diag-lane-meta">시작 계기: 예약 ${turnBreakdown.causes.scheduled} · 반응 ${turnBreakdown.causes.reacted} · 대화 ${turnBreakdown.causes.chat} · 스스로 ${turnBreakdown.causes.own} · 모름 ${turnBreakdown.causes.unknown}</div>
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
              <div className="kp-lifecycle-bar" role="group" aria-label="Keeper 켜고 끄기">
                ${laneButton === 'boot' && html`
                  <button
                    type="button"
                    className="btn-primary"
                    disabled=${busyAction !== null}
                    onClick=${() => void runLifecycle(KEEPER_ACTION.start, () => bootKeeperAction(keeper.name))}
                  >
                    ${resolveCopy(KEEPER_ACTION.start)}
                  </button>
                `}
                ${laneButton === 'resume' && html`
                  <button
                    type="button"
                    className="btn-primary"
                    disabled=${busyAction !== null}
                    onClick=${() => void runLifecycle(KEEPER_ACTION.resume, () => resumeKeeperAction(keeper.name))}
                  >
                    ${resolveCopy(KEEPER_ACTION.resume)}
                  </button>
                `}
                ${laneButton === 'pause' && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${busyAction !== null}
                    onClick=${() => void runLifecycle(KEEPER_ACTION.pause, () => pauseKeeperAction(keeper.name))}
                  >
                    ${resolveCopy(KEEPER_ACTION.pause)}
                  </button>
                `}
                ${keeper.active_turn !== null && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${busyAction !== null || interruptToken === null}
                    title=${interruptToken === null ? unavailable : undefined}
                    data-interrupt="true"
                    onClick=${stopObserved}
                  >
                    ${resolveCopy(KEEPER_ACTION.interrupt)}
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
                <div className="kp-lifecycle-bar" role="group" aria-label="개인 Keeper 멈추고 끄기">
                  ${canInterruptTurn && keeper.active_turn !== null && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busyAction !== null || interruptToken === null}
                      title=${interruptToken === null ? unavailable : undefined}
                      data-interrupt="true"
                      onClick=${stopObserved}
                    >
                      ${resolveCopy(KEEPER_ACTION.interrupt)}
                    </button>
                  `}
                  ${canEmergencyShutdown && html`
                    <button
                      type="button"
                      className="kp-btn-danger"
                      data-testid="keeper-emergency-shutdown-btn"
                      disabled=${busyAction !== null}
                      onClick=${() => void runLifecycle(KEEPER_ACTION.shutdown, () => shutdownKeeperAction(keeper.name), 'shutdown')}
                    >
                      ${resolveCopy(KEEPER_ACTION.shutdown)}
                    </button>
                  `}
                  <span className="kp-pill" data-testid="keeper-person-privacy-pill">개인 소유 Keeper</span>
                </div>
              `
            : html`
                <div className="kp-lifecycle-bar" role="group" aria-label="Keeper 켜고 끄기">
                  ${canInterruptTurn && keeper.active_turn !== null && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busyAction !== null || interruptToken === null}
                      title=${interruptToken === null ? unavailable : undefined}
                      data-interrupt="true"
                      onClick=${stopObserved}
                    >
                      ${resolveCopy(KEEPER_ACTION.interrupt)}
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
                  <span className="kp-pill" data-testid="keeper-lifecycle-admin-locked">켜고 끄기는 관리자만 할 수 있습니다</span>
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
