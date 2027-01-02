/**
 * Keepers 4-Preset Fixed-Grid Docking Workbench (`1+1`, `2-col`, `1+2`, `2×2`).
 *
 * - Builds on `KeeperSplitWall` without introducing any new top-level route.
 * - Enforces strict per-workbench stream-cap protection via `useWorkbenchStreamPlan`
 *   (`WORKBENCH_LIVE_STREAM_CAP = 2`, backing off to `1` when `view-stream-slot` is
 *   occupied externally, `1` on mobile single-slot mode, `0` when tab is hidden),
 *   without ever acquiring or starving Layer-3 `view-stream-slot`, Observer SSE,
 *   or Shell HITL approvals.
 * - Each `'chat'` slot isolates per-Keeper preview updates via `computed`, shares
 *   `keeperChatDraft` with full chat, guards attachments, refreshes steer tokens,
 *   and isolates keyboard focus inside its own composer.
 */

import {
  Activity,
  Code2,
  Columns2,
  ExternalLink,
  LayoutGrid,
  MessageSquare,
  Network,
  PanelLeftOpen,
  PanelTop,
  PinOff,
  Rows2,
  Square,
  Terminal,
} from 'lucide-react'
import {
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { computed, type ReadonlySignal } from '@preact/signals-react'
import type { ComposerAttachmentItem } from '../../components/attachments'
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
import { keeperRosterSources, observerStreamLost } from '../../core/observer'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { COMMON_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing, keyboardNavigationIndex } from '../../lib/keyboard'
import type { KeeperOperationState } from '../../lib/keeper-chat-stream-contract'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { isUuid, randomUuid } from '../../lib/uuid'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import { callWords } from '../runtime/call-words'
import { callNames } from '../runtime/model-names'
import { failureOutcome } from '../runtime/write-outcome'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { TURN_LANE_LABELS } from './chat-blocks'
import type { TurnSnapshot } from './chat-live-turn'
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
import {
  keeperChatDraft,
  keeperChatDraftScope,
  returnedOperationId,
  typeMessage,
} from './keeper-chat-draft'
import { OpenWorkRows } from './keeper-chat-live-turn'
import type { KeeperCodeSidePanelProps } from './keeper-code-side-panel'
import type { KeeperCollabGraphPaneProps } from './keeper-collab-graph'
import { keeperHealthLabel, keeperHealthTone, NOT_STARTED_LABEL } from './keeper-health'
import { interruptKeeperTurnAction } from './keeper-lifecycle-api'
import { actionNotice, failedAction } from './keeper-lifecycle-feedback'
import { assignedWords } from './keeper-model-words'
import { fetchKeeperChatControl } from './keeper-roster-read'
import type { KeeperTurns } from './keeper-turns-relay'
import {
  contextPillTone,
  formatContextDetail,
  needsRosterAttention,
  observeRosterContextPct,
} from './keeper-roster-view'
import {
  applyWorkbenchPreset,
  paneKindOf,
  SPLIT_WALL_MAX_PINS,
  WORKBENCH_GRID_PRESETS,
  WORKBENCH_PANE_KINDS,
  WORKBENCH_PRESET_PANES,
  type SplitWallLayout,
  type WorkbenchPaneKind,
} from './keeper-split-wall-state'
import { keeperStatusSentence } from './keeper-status-sentence'
import {
  slotStreamModeLabel,
  useWorkbenchStreamPlan,
  type SlotStreamMode,
} from './keeper-workbench-stream-budget'
import type { KeeperWorkbenchPatchbayPaneProps } from './keeper-workbench-patchbay-pane'
import type { KeeperWorkbenchTerminalPaneProps } from './keeper-workbench-terminal-pane'
import { isWaitingUnavailable, waitingCounts } from './turn-context'
import { TURN_RUNNING_PHRASE, turnDoing } from './turn-doing'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from './turn-elapsed'
import type { KeeperActiveTurn, KeeperRosterItem } from './types'
import './keeper-split-wall.css'

const workbenchCodePane = createPreloadableLazy<KeeperCodeSidePanelProps>(
  async () => (await import('./keeper-code-side-panel')).KeeperCodeSidePanel,
)

const workbenchPatchbayPane = createPreloadableLazy<KeeperWorkbenchPatchbayPaneProps>(
  async () => (await import('./keeper-workbench-patchbay-pane')).KeeperWorkbenchPatchbayPane,
)

const workbenchGraphPane = createPreloadableLazy<KeeperCollabGraphPaneProps>(
  async () => (await import('./keeper-collab-graph')).KeeperCollabGraphPane,
)

const workbenchTerminalPane = createPreloadableLazy<KeeperWorkbenchTerminalPaneProps>(
  async () => (await import('./keeper-workbench-terminal-pane')).KeeperWorkbenchTerminalPane,
)

function preloadPaneKind(kind: WorkbenchPaneKind): void {
  switch (kind) {
    case 'chat':
      return
    case 'code_diff':
      void workbenchCodePane.preload().catch(() => {})
      return
    case 'patchbay_monitor':
      void workbenchPatchbayPane.preload().catch(() => {})
      return
    case 'collab_graph':
      void workbenchGraphPane.preload().catch(() => {})
      return
    case 'sandbox_pty':
      void workbenchTerminalPane.preload().catch(() => {})
      return
  }
}

const PRESET_META: Readonly<Record<SplitWallLayout, { readonly label: string; readonly title: string }>> = Object.freeze({
  '1+1': { label: '코드·채팅', title: '상하 1+1 · 위쪽 채팅, 아래쪽 코드 변경' },
  '2-col': { label: '듀오 채팅', title: '좌우 2열 · 채팅 두 개' },
  '1+2': { label: '협업 모니터', title: '1+2 · 채팅, 협업 그래프, 패치베이' },
  '2x2': { label: '관제 2×2', title: '2×2 · 채팅, 코드 변경, 협업 그래프, 패치베이' },
})

const PANE_KIND_META: Readonly<Record<WorkbenchPaneKind, { readonly label: string; readonly title: string }>> = Object.freeze({
  chat: { label: '채팅', title: 'Keeper 실시간 대화 · 빠른 전송' },
  code_diff: { label: '코드 · Diff', title: 'Keeper 작업 공간 변경 파일과 Diff' },
  patchbay_monitor: { label: '패치베이', title: '읽기 전용 패치베이 케이블 · 전달 모니터' },
  collab_graph: { label: '협업', title: 'Keeper 간 위임, 패치베이 전달, 검증 관계' },
  sandbox_pty: { label: '터미널', title: '샌드박스 실시간 출력(읽기 전용) 및 확인 후 VM 셸' },
})

function PresetIcon({ preset }: { readonly preset: SplitWallLayout }) {
  switch (preset) {
    case '1+1':
      return html`<${Rows2} size=${13} aria-hidden="true" />`
    case '2-col':
      return html`<${Columns2} size=${13} aria-hidden="true" />`
    case '1+2':
      return html`<${PanelTop} size=${13} aria-hidden="true" />`
    case '2x2':
      return html`<${LayoutGrid} size=${13} aria-hidden="true" />`
  }
}

function PaneKindIcon({ kind }: { readonly kind: WorkbenchPaneKind }) {
  switch (kind) {
    case 'chat':
      return html`<${MessageSquare} size=${12} aria-hidden="true" />`
    case 'code_diff':
      return html`<${Code2} size=${12} aria-hidden="true" />`
    case 'patchbay_monitor':
      return html`<${Activity} size=${12} aria-hidden="true" />`
    case 'collab_graph':
      return html`<${Network} size=${12} aria-hidden="true" />`
    case 'sandbox_pty':
      return html`<${Terminal} size=${12} aria-hidden="true" />`
  }
}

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

const NO_ATTACHMENTS: readonly ComposerAttachmentItem[] = Object.freeze([])
const EMPTY_PANE_KINDS: Readonly<Record<string, WorkbenchPaneKind>> = Object.freeze({})

interface TileFeedback {
  readonly tone: 'ok' | 'warn' | 'bad'
  readonly text: string
}

/** Honest server-acceptance copy derived strictly from the returned `KeeperOperationState`. */
export function splitWallAcceptedFeedback(state: KeeperOperationState): TileFeedback {
  switch (state) {
    case 'Queued':
      return { tone: 'ok', text: '대기열에 접수되었습니다.' }
    case 'Running':
      return { tone: 'ok', text: '전달되어 처리 중입니다.' }
    case 'Succeeded':
      return { tone: 'ok', text: '처리가 완료되었습니다.' }
    case 'Failed':
      return { tone: 'bad', text: '작업이 실패로 끝났습니다.' }
    case 'Cancelled':
      return { tone: 'warn', text: '작업이 취소되었습니다.' }
  }
}

export interface SplitWallTileProps {
  readonly keeper: KeeperRosterItem
  readonly rosterItems?: readonly KeeperRosterItem[]
  readonly onOpenGraphKeeper?: (from: string, name: string) => void
  readonly turnPreviews: ReadonlySignal<FleetTurnPreviews>
  readonly turnsObservation: KeeperTurnsObservation | null
  readonly turnSnapshot?: TurnSnapshot
  /** Active pane kind inside this workbench slot (defaults to `'chat'`). */
  readonly paneKind?: WorkbenchPaneKind
  /** Stream allocation mode enforced by the workbench stream budget governor (defaults to `'live'`). */
  readonly streamMode?: SlotStreamMode
  readonly focused?: boolean
  readonly slotIndex?: number
  readonly onFocusSlot?: (name: string) => void
  readonly onPaneKindChange?: (name: string, kind: WorkbenchPaneKind) => void
  readonly onNavigate?: (path: string) => void
  /** Optional Patchbay read transport seam for tests. */
  readonly patchbayTransport?: Pick<PatchbayTransport, 'loadSnapshot'>
  readonly onUnpin: (name: string) => void
  readonly onOpenFullChat: (name: string) => void
  readonly onMutated: () => void
}

function tileWaitingLabel(keeper: KeeperRosterItem): string | null {
  if (isWaitingUnavailable(keeper.waiting_summary)) return '대기 ?'
  if (!keeper.waiting_summary) return null
  return waitingCounts(keeper.waiting_summary)
}

function tileTurnStatus(
  keeper: KeeperRosterItem,
  turnSnapshot: TurnSnapshot | undefined,
): Observed<unknown>['kind'] | undefined {
  if (turnSnapshot === undefined) return undefined
  if (turnSnapshot.kind !== 'value') return turnSnapshot.kind
  const row = turnSnapshot.data.get(keeper.name)
  if (row?.status === 'unavailable') return 'unreported'
  if (!keeper.declaration && keeper.phase === 'running' && !keeper.paused && row === undefined) {
    return 'unreported'
  }
  return 'value'
}

export function SplitWallTile(props: SplitWallTileProps) {
  const {
    keeper,
    turnPreviews,
    turnsObservation,
    turnSnapshot,
    paneKind = 'chat',
    streamMode = 'live',
    focused = false,
    slotIndex,
    onFocusSlot,
    onPaneKindChange,
    onNavigate,
    patchbayTransport,
    onUnpin,
    onOpenFullChat,
    onMutated,
  } = props
  const name = keeper.name
  const isLiveStream = streamMode === 'live'

  // Per-tile signal isolation + stream-cap enforcement:
  // Only `'live'` slots subscribe to high-frequency `fleetTurnPreviews` frames;
  // `'shared_snapshot'`, `'paused_hidden'`, and `'disconnected'` slots read the
  // shared roster snapshot with zero per-frame re-renders until promoted on focus.
  const received = useMemo(
    () => computed(() => (isLiveStream ? turnPreviews.value.get(name) : undefined)),
    [isLiveStream, turnPreviews, name],
  )
  const liveKeeper = withObservedTurn(keeper, received.value)

  const session = authSession.value
  const epoch = sessionEpoch.value
  const names = callNames.value

  const canChat = canAccessKeeperChat(liveKeeper.ownership, session)
  const isDeclaration = Boolean(liveKeeper.declaration)
  const canOperateChat = canChat && !isDeclaration
  const readOnly = isSharedWorkspaceReadOnly(session)

  const draftScope = canOperateChat ? keeperChatDraftScope(liveKeeper, session, epoch) : null
  const chatDraft = draftScope !== null ? keeperChatDraft(draftScope) : null
  const draft = chatDraft ? chatDraft.text.value : ''
  const draftAttachments = chatDraft ? chatDraft.attachments.value : NO_ATTACHMENTS
  const hasDraftAttachments = draftAttachments.length > 0

  const [sending, setSending] = useState(false)
  const [interrupting, setInterrupting] = useState(false)
  const [feedback, setFeedback] = useState<TileFeedback | null>(null)
  const [localControlToken, setLocalControlToken] = useState<string | null>(null)

  const sendingRef = useRef(false)
  const interruptingRef = useRef(false)
  const mountedRef = useRef(true)
  // Cancels only pre-dispatch steer reads (before POST); once `enqueueKeeperChat`
  // is dispatched, leaving the tile must let the send settle and clean `activeDraft`.
  const preDispatchAbortRef = useRef<AbortController | null>(null)
  const inputRef = useRef<HTMLTextAreaElement>(null)
  const approvalsRef = useRef<KeeperChatApprovalsHandle | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      preDispatchAbortRef.current?.abort('tile_unmounted')
      preDispatchAbortRef.current = null
    }
  }, [])

  useEffect(() => {
    setLocalControlToken(null)
    setFeedback(null)
    return () => {
      preDispatchAbortRef.current?.abort('session_epoch_changed')
      preDispatchAbortRef.current = null
    }
  }, [epoch, name])

  const observedTurn = liveKeeper.active_turn
  const turnPreview = observedTurn?.preview ?? null
  const turnStatus = tileTurnStatus(liveKeeper, turnSnapshot)
  const isTurnObservationStale =
    turnsObservation?.stale === true
    || observerStreamLost.value
    || streamMode === 'disconnected'
    || (turnSnapshot?.kind === 'value' && turnSnapshot.stale === true)
    || (turnStatus !== undefined && turnStatus !== 'value')
  const isTurnLive = observedTurn !== null && !isTurnObservationStale && isLiveStream
  const interruptToken =
    canOperateChat
    && observedTurn !== null
    && !isTurnObservationStale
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
    if (!canOperateChat || readOnly || sendingRef.current || chatDraft === null || draftScope === null) return
    const curSession = authSession.peek()
    const startEpoch = currentSessionEpoch()
    if (
      !canAccessKeeperChat(liveKeeper.ownership, curSession)
      || isSharedWorkspaceReadOnly(curSession)
      || draftScope !== keeperChatDraftScope(liveKeeper, curSession, startEpoch)
    ) {
      return
    }
    const activeDraft = chatDraft
    const submittedText = activeDraft.text.peek()
    const submittedAttachments = activeDraft.attachments.peek()
    const trimmed = submittedText.trim()
    if (trimmed === '') return

    // Never strip attachments from the shared chat draft or record unsent files in `returned`.
    if (submittedAttachments.length > 0) {
      setFeedback({
        tone: 'warn',
        text: '첨부 파일이 있는 초안은 「전체 채팅 열기」에서 확인 후 보내세요.',
      })
      return
    }

    const approvalCmd = parseApprovalCommand(trimmed)
    if (approvalCmd !== null) {
      const handled = await approvalsRef.current?.run(approvalCmd)
      if (handled && isEpochCurrent(startEpoch) && activeDraft.text.peek() === submittedText && activeDraft.attachments.peek().length === 0) {
        activeDraft.text.value = ''
      }
      return
    }

    sendingRef.current = true
    setSending(true)
    setFeedback(null)

    const preDispatchController = new AbortController()
    preDispatchAbortRef.current = preDispatchController

    try {
      let resolvedControlToken = liveKeeper.chat_control_token ?? localControlToken
      let resolvedTurn = observedTurn

      if (intent === 'steer') {
        if (resolvedTurn?.lane === 'maintenance') {
          setFeedback({
            tone: 'warn',
            text: '유지보수 턴에는 끼어들 수 없습니다. Enter로 대기열에 넣으세요.',
          })
          return
        }
        // Always refresh the turn & control token right before a steer (matching `keeper-chat-send.ts`)
        // so stale tokens never shadow fresh roster state and workspace switches fail closed.
        const fetched = await fetchKeeperChatControl(name)
        if (!mountedRef.current || !isEpochCurrent(startEpoch) || preDispatchController.signal.aborted) return
        if (!fetched.ok) {
          if (fetched.error === 'workspace_unconfirmed' || resolvedControlToken === null) {
            setFeedback({
              tone: 'bad',
              text: 'Keeper 작업 공간을 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.',
            })
            return
          }
        } else {
          const freshTurns = resourceCache.peek<KeeperTurns>(keeperRosterSources.turns)
          const freshRow = freshTurns?.kind === 'value' ? freshTurns.data.rows.get(name) : undefined
          if (freshRow?.status === 'ok') {
            resolvedControlToken = fetched.value.controlToken
            setLocalControlToken(fetched.value.controlToken)
            resolvedTurn = freshRow.active
          } else {
            if (fetched.value.controlToken !== null) {
              resolvedControlToken = fetched.value.controlToken
              setLocalControlToken(fetched.value.controlToken)
            }
            if (
              resolvedTurn !== null
              && fetched.value.autonomousTurnToken !== null
              && isUuid(fetched.value.autonomousTurnToken)
            ) {
              resolvedTurn = { ...resolvedTurn, interrupt_token: fetched.value.autonomousTurnToken }
            }
          }
        }
      }

      if (preDispatchAbortRef.current === preDispatchController) preDispatchAbortRef.current = null
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || preDispatchController.signal.aborted) return
      // Re-check attachments in case files were added while steer control was resolving.
      if (activeDraft.attachments.peek().length > 0) {
        setFeedback({
          tone: 'warn',
          text: '첨부 파일이 있는 초안은 「전체 채팅 열기」에서 확인 후 보내세요.',
        })
        return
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

      const operationId = returnedOperationId(activeDraft) ?? `op-${randomUuid()}`
      // Stamp `returned` BEFORE dispatching so navigating to full chat while the
      // POST is still in flight still carries the exact `operationId` for deduplication.
      if (activeDraft.text.peek() === submittedText && activeDraft.attachments.peek().length === 0) {
        activeDraft.returned = {
          operationId,
          text: submittedText,
          attachments: submittedAttachments,
        }
      }

      // Do NOT pass the unmount AbortController to an already-dispatched send:
      // `enqueueKeeperChat` aborts on `sessionEpoch` changes internally, and letting
      // the in-flight ack settle cleans the shared `activeDraft` even after unmount.
      const res = await enqueueKeeperChat({
        keeper: name,
        message: trimmed,
        operationId,
        mode: resolution.mode,
      })

      if (!isEpochCurrent(startEpoch)) return

      if (res.accepted) {
        if (activeDraft.returned?.operationId === operationId) {
          activeDraft.returned = null
        }
        // Clean the shared draft even if the tile unmounted while waiting for ack,
        // without wiping newer text or attachments added while the send was in flight.
        if (activeDraft.text.peek() === submittedText && activeDraft.attachments.peek().length === 0) {
          activeDraft.text.value = ''
        }
        if (mountedRef.current) {
          if (res.controlToken !== null) setLocalControlToken(res.controlToken)
          setFeedback(splitWallAcceptedFeedback(res.state))
        }
        onMutated()
        return
      }

      if (!mountedRef.current) return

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
      if (preDispatchAbortRef.current === preDispatchController) preDispatchAbortRef.current = null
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
    // Graph activation can move focus here while Enter is still held.
    if (e.repeat) return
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
  const isTurnWorking = isTurnLive && turnPreview?.activity !== 'failed' && doing?.tone !== 'bad'
  const openActivities = turnPreview?.open_activities ?? null
  const runtimeLabel = turnPreview?.runtime_id != null
    ? callWords(names, turnPreview.runtime_id)
    : assignedWords(names, liveKeeper)
  const idleStatus = !observedTurn && canOperateChat
    ? keeperStatusSentence({ keeper: liveKeeper, turnStatus, restartButton: 'none' })
    : null
  const declarationStatus = canChat && isDeclaration
    ? keeperStatusSentence({
        keeper: liveKeeper,
        turnStatus,
        restartButton: canAdminOperatorKeeper(liveKeeper.ownership, session) ? 'boot' : 'none',
      })
    : null

  const interruptTitle = isTurnObservationStale
    ? '연결이 복구되어 현재 턴을 다시 확인한 뒤 중단할 수 있습니다.'
    : observedTurn?.lane === 'maintenance'
      ? '유지보수 턴은 중단할 수 없습니다.'
      : interruptToken === null
        ? '대상 턴을 확인한 뒤 중단할 수 있습니다.'
        : '실행 중인 턴 중단'

  const handleFocusComposerFromCode = useCallback(() => {
    onFocusSlot?.(name)
    if (paneKind !== 'chat' && onPaneKindChange) {
      onPaneKindChange(name, 'chat')
      queueMicrotask(() => inputRef.current?.focus({ preventScroll: true }))
    } else {
      inputRef.current?.focus({ preventScroll: true })
    }
  }, [name, paneKind, onFocusSlot, onPaneKindChange])

  const renderSlotBody = () => {
    switch (paneKind) {
      case 'code_diff':
        return html`
          <${Suspense} fallback=${html`<div className="kp-wall-tile-idle" role="status"><p className="kp-wall-tile-idle-lead">코드 · Diff 패널을 여는 중…</p></div>`}>
            <${workbenchCodePane.Component}
              keeper=${liveKeeper}
              embedded=${true}
              liveSync=${isLiveStream}
              onFocusComposer=${handleFocusComposerFromCode}
            />
          <//>
        `
      case 'patchbay_monitor':
        return html`
          <${Suspense} fallback=${html`<div className="kp-wall-tile-idle" role="status"><p className="kp-wall-tile-idle-lead">패치베이 모니터를 여는 중…</p></div>`}>
            <${workbenchPatchbayPane.Component}
              keeperName=${name}
              streamMode=${streamMode}
              onNavigate=${onNavigate}
              transport=${patchbayTransport}
            />
          <//>
        `
      case 'collab_graph':
        return html`
          <${Suspense} fallback=${html`<p role="status">협업 그래프를 여는 중…</p>`}>
            <${workbenchGraphPane.Component}
              keeperName=${name}
              rosterItems=${props.rosterItems ?? [keeper]}
              streamMode=${streamMode}
              onOpenKeeper=${(target: string) => {
                if (props.onOpenGraphKeeper) props.onOpenGraphKeeper(name, target)
                else onOpenFullChat(target)
              }}
            />
          <//>
        `
      case 'sandbox_pty':
        return html`
          <${Suspense} fallback=${html`<div className="kp-wall-tile-idle" role="status"><p className="kp-wall-tile-idle-lead">샌드박스 터미널을 여는 중…</p></div>`}>
            <${workbenchTerminalPane.Component}
              keeper=${liveKeeper}
              streamMode=${streamMode}
              onPromoteLive=${onFocusSlot ? () => onFocusSlot(name) : undefined}
            />
          <//>
        `
      case 'chat':
        return !canChat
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
                      <div className="kp-wall-tile-turn" data-testid="split-tile-live-turn" data-stale=${isTurnObservationStale ? 'true' : 'false'}>
                        <div className="kp-wall-tile-turn-head">
                          <span className="kp-pill" data-tone=${isTurnLive ? 'brass' : 'warn'}>${TURN_LANE_LABELS[observedTurn.lane]}</span>
                          ${isTurnObservationStale && html`
                            <span className="kp-pill" data-tone="warn" data-testid="split-tile-stale-label">마지막 확인</span>
                          `}
                          ${!isTurnObservationStale && streamMode === 'shared_snapshot' && html`
                            <span className="kp-pill" data-testid="split-tile-shared-label">공유 스냅샷</span>
                          `}
                          ${turnsObservation && observedTurn.started_at_unix > 0 && html`
                            <${KeeperTurnElapsed}
                              startedAt=${observedTurn.started_at_unix * 1000}
                              observedAt=${turnsObservation.observedAt}
                              live=${isTurnLive}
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
                          data-tone=${isTurnLive ? doing?.tone : isTurnObservationStale ? 'warn' : undefined}
                        >
                          ${isTurnLive
                            ? (doing ? doing.phrase : TURN_RUNNING_PHRASE)
                            : isTurnObservationStale
                              ? (doing ? `마지막 확인 · ${doing.phrase}` : '마지막 확인')
                              : (doing ? `공유 스냅샷 · ${doing.phrase}` : '공유 스냅샷 · 실행 중')}
                        </div>

                        ${openActivities !== null && openActivities.length > 0 && html`
                          <${OpenWorkRows}
                            activities=${openActivities}
                            live=${isTurnWorking}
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
                        ${isTurnObservationStale && turnStatus === 'value' && html`
                          <p className="kp-wall-tile-idle-sub" data-testid="split-tile-stale-label">마지막 확인 기준 (실시간 갱신 대기 중)</p>
                        `}
                        ${runtimeLabel !== null && html`
                          <p className="kp-wall-tile-idle-sub">모델: ${runtimeLabel}</p>
                        `}
                        ${liveKeeper.last_failure && html`
                          <p className="kp-wall-tile-idle-sub">최근 실패: ${liveKeeper.last_failure.cause}</p>
                        `}
                      </div>
                    `}
              `
    }
  }

  const streamModeLabel = slotStreamModeLabel(streamMode)
  const streamModeTitle =
    streamMode === 'live'
      ? '이 슬롯은 실시간 스트림 우선순위를 사용 중입니다.'
      : streamMode === 'shared_snapshot'
        ? '동시 스트림 상한 보호를 위해 공유 스냅샷 모드입니다. 클릭·포커스하면 실시간으로 전환됩니다.'
        : streamMode === 'paused_hidden'
          ? '브라우저 탭이 비활성화되어 스트림이 일시정지되었습니다.'
          : 'Observer 연결이 끊겨 마지막 스냅샷을 표시 중입니다.'

  return html`
    <article
      className="kp-wall-tile"
      data-testid=${`split-wall-tile-${name}`}
      data-keeper=${name}
      data-pane-kind=${paneKind}
      data-stream-mode=${streamMode}
      data-focused=${focused ? 'true' : 'false'}
      data-slot-index=${slotIndex}
      data-in-turn=${canOperateChat && isTurnLive ? 'true' : 'false'}
      data-attention=${failing ? 'true' : 'false'}
      tabIndex=${-1}
      aria-label=${`${name} ${PANE_KIND_META[paneKind].label} 슬롯`}
      onFocusCapture=${() => onFocusSlot?.(name)}
      onPointerDown=${() => onFocusSlot?.(name)}
    >
      <header className="kp-wall-tile-head">
        <div className="kp-wall-tile-id">
          <${KeeperBadge}
            id=${name}
            size="sm"
            variant="sigil"
            portrait=${canOperateChat}
            beat=${canOperateChat && isTurnLive}
          />
          <div className="kp-wall-tile-meta">
            <div className="kp-wall-tile-name-row">
              ${slotIndex !== undefined && html`
                <span className="kp-wall-slot-index" aria-hidden="true">${slotIndex + 1}</span>
              `}
              <h3 className="kp-wall-tile-name" title=${name}>${name}</h3>
            </div>
            <div className="kp-wall-tile-pills">
              <span className="kp-pill" data-tone=${healthTone}>${healthLabel}</span>
              ${onFocusSlot && (streamMode === 'shared_snapshot' || streamMode === 'live')
                ? html`
                    <button
                      type="button"
                      className=${`kp-wall-stream-badge is-${streamMode}`}
                      data-testid="workbench-slot-stream-mode"
                      data-stream-mode=${streamMode}
                      title=${streamModeTitle}
                      onClick=${() => onFocusSlot(name)}
                    >
                      ${streamModeLabel}
                    </button>
                  `
                : html`
                    <span
                      className=${`kp-wall-stream-badge is-${streamMode}`}
                      data-testid="workbench-slot-stream-mode"
                      data-stream-mode=${streamMode}
                      title=${streamModeTitle}
                    >
                      ${streamModeLabel}
                    </span>
                  `}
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
          ${onPaneKindChange && html`
            <div
              className="kp-wall-pane-switcher"
              role="group"
              aria-label=${`${name} 패널 종류`}
              data-testid="workbench-pane-kind-switcher"
            >
              ${WORKBENCH_PANE_KINDS.map((kind) => html`
                <button
                  key=${kind}
                  type="button"
                  className="kp-wall-pane-btn"
                  data-testid=${`workbench-pane-btn-${kind}`}
                  data-pane-option=${kind}
                  aria-label=${PANE_KIND_META[kind].label}
                  aria-pressed=${paneKind === kind}
                  title=${PANE_KIND_META[kind].title}
                  onPointerEnter=${() => preloadPaneKind(kind)}
                  onFocus=${() => preloadPaneKind(kind)}
                  onClick=${() => {
                    onFocusSlot?.(name)
                    onPaneKindChange(name, kind)
                  }}
                >
                  <${PaneKindIcon} kind=${kind} />
                  <span>${PANE_KIND_META[kind].label}</span>
                </button>
              `)}
            </div>
          `}
          ${paneKind === 'chat' && canOperateChat && observedTurn !== null && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="split-tile-interrupt"
              aria-label=${`${name} 턴 중단`}
              title=${interruptTitle}
              disabled=${readOnly || interrupting || interruptToken === null || isTurnObservationStale}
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
            title="워크벤치에서 제거"
            onClick=${() => onUnpin(name)}
          >
            <${PinOff} size=${13} aria-hidden="true" />
          </button>
        </div>
      </header>

      <div className="kp-wall-tile-body" data-pane-kind=${paneKind}>
        ${renderSlotBody()}
      </div>

      ${paneKind === 'chat' && canOperateChat && html`
        <div className="kp-wall-tile-composer" data-testid="split-tile-composer">
          ${hasDraftAttachments && html`
            <p
              className="kp-wall-tile-feedback"
              data-tone="warn"
              role="status"
              data-testid="split-tile-attachments-notice"
            >
              첨부 파일 ${draftAttachments.length}개가 대기 중입니다. 첨부 확인 및 전송은 「전체 채팅 열기」에서 진행하세요.
            </p>
          `}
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
              if (chatDraft) typeMessage(chatDraft, e.currentTarget.value)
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
                disabled=${readOnly || sending || hasDraftAttachments || draft.trim() === ''}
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
                  disabled=${readOnly || sending || hasDraftAttachments || draft.trim() === '' || !canSteerNow}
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
  readonly rosterStatus?: Observed<unknown>['kind']
  readonly rosterTruncated?: boolean
  readonly rosterError?: string | null
  readonly onRetryRoster?: () => void
  readonly turnPreviews: ReadonlySignal<FleetTurnPreviews>
  readonly turnsObservation: KeeperTurnsObservation | null
  readonly turnSnapshot?: TurnSnapshot
  readonly layout: SplitWallLayout
  readonly paneKinds?: Readonly<Record<string, WorkbenchPaneKind>>
  readonly onPaneKindChange?: (name: string, kind: WorkbenchPaneKind) => void
  readonly onNavigate?: (path: string) => void
  /** Optional Patchbay read transport seam for tests. */
  readonly patchbayTransport?: Pick<PatchbayTransport, 'loadSnapshot'>
  readonly rosterCollapsed?: boolean
  readonly onToggleRoster?: () => void
  readonly onLayoutChange: (layout: SplitWallLayout, candidates: readonly string[]) => void
  readonly onOpenGraphKeeper?: (from: string, name: string) => void
  readonly onUnpinKeeper: (name: string) => void
  readonly onOpenFullChat: (name: string) => void
  readonly onExitSplitWall: () => void
  readonly onMutated: () => void
}

export function KeeperSplitWall(props: KeeperSplitWallProps) {
  const {
    pinnedNames,
    rosterItems,
    rosterStatus,
    rosterTruncated = false,
    rosterError = null,
    onRetryRoster,
    turnPreviews,
    turnsObservation,
    turnSnapshot,
    layout,
    paneKinds = EMPTY_PANE_KINDS,
    onPaneKindChange,
    onNavigate,
    patchbayTransport,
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
  const wallRef = useRef<HTMLElement>(null)
  const [pendingChatFocus, setPendingChatFocus] = useState<string | null>(null)

  const [focusedSlotId, setFocusedSlotId] = useState<string | null>(() => pinnedNames[0] ?? null)
  const [recencyOrder, setRecencyOrder] = useState<readonly string[]>(() => pinnedNames.slice(0, 2))
  const [localPaneKinds, setLocalPaneKinds] = useState<Readonly<Record<string, WorkbenchPaneKind>>>(() => paneKinds)

  const effectivePaneKinds = onPaneKindChange ? paneKinds : localPaneKinds
  const template = WORKBENCH_PRESET_PANES[layout]
  const matchesPreset = pinnedNames.length >= template.length
    && pinnedNames.every((name, i) => paneKindOf(effectivePaneKinds, name) === (template[i] ?? 'chat'))
  const handlePaneKindChange = useCallback(
    (keeperName: string, kind: WorkbenchPaneKind) => {
      if (onPaneKindChange) {
        onPaneKindChange(keeperName, kind)
      } else {
        setLocalPaneKinds((prev) => {
          const next = { ...prev, [keeperName]: kind }
          if (kind === 'chat') delete next[keeperName]
          return next
        })
      }
    },
    [onPaneKindChange],
  )

  const resolvedFocusedSlot =
    focusedSlotId !== null && pinnedNames.includes(focusedSlotId)
      ? focusedSlotId
      : pinnedNames[0] ?? null

  const promoteSlotFocus = useCallback((name: string) => {
    setFocusedSlotId(name)
    setRecencyOrder((prev) => {
      if (prev[0] === name) return prev
      return [name, ...prev.filter((item) => item !== name)].slice(0, SPLIT_WALL_MAX_PINS)
    })
  }, [])

  // Keyboard shortcut: Alt+1..4 focuses slot 1..4 inside the workbench and promotes
  // its stream priority without leaking into modals, xterm PTY, or IME composition.
  useShortcutHandler(
    'workspace',
    (event) => {
      if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return false
      const match = /^Digit([1-4])$/.exec(event.code)
      if (!match) return false
      const idx = Number(match[1]) - 1
      const targetName = pinnedNames[idx]
      if (!targetName) return false
      event.preventDefault()
      promoteSlotFocus(targetName)
      queueMicrotask(() => {
        const root = wallRef.current
        if (!root) return
        const tile = Array.from(root.querySelectorAll<HTMLElement>('.kp-wall-tile')).find(
          (el) => el.dataset.keeper === targetName,
        )
        tile?.focus({ preventScroll: true })
      })
      return true
    },
    {
      id: 'keepers:workbench-slot-focus',
      enabled: pinnedNames.length > 0,
    },
  )

  const visiblePinnedNames = useMemo<readonly string[]>(() => {
    if (!mobile) return pinnedNames
    return resolvedFocusedSlot !== null ? [resolvedFocusedSlot] : []
  }, [mobile, pinnedNames, resolvedFocusedSlot])

  const streamPlan = useWorkbenchStreamPlan({
    visibleSlotIds: visiblePinnedNames,
    focusedSlotId: resolvedFocusedSlot,
    recencyOrder,
    mobile,
  })

  const rosterByName = useMemo(
    () => new Map(rosterItems.map((item) => [item.name, item])),
    [rosterItems],
  )

  const applyPreset = (preset: SplitWallLayout) => {
    const session = authSession.peek()
    const candidates = rosterItems.filter(item => !item.declaration && canAccessKeeperChat(item.ownership, session))
      .map(item => item.name)
    if (new Set([...pinnedNames, ...candidates]).size < WORKBENCH_PRESET_PANES[preset].length) {
      pushShellToast('사용할 수 있는 Keeper가 부족해 일부 패널만 열었습니다.', 'warning')
    }
    if (!onPaneKindChange) {
      setLocalPaneKinds(applyWorkbenchPreset({
        pinned: pinnedNames, active: true, layout, paneKinds: effectivePaneKinds,
      }, preset, []).paneKinds)
    }
    onLayoutChange(preset, candidates)
  }

  const openGraphKeeper = (from: string, name: string) => {
    if (!canAccessKeeperChat(rosterByName.get(name)?.ownership, authSession.peek())) return
    if (!props.onOpenGraphKeeper && !pinnedNames.includes(name)) {
      onOpenFullChat(name)
      return
    }
    setPendingChatFocus(name)
    if (props.onOpenGraphKeeper) props.onOpenGraphKeeper(from, name)
    else handlePaneKindChange(name, 'chat')
    promoteSlotFocus(name)
  }

  // A newly pinned Keeper and the mobile single-slot view mount on commit.
  useLayoutEffect(() => {
    if (!pendingChatFocus || !wallRef.current) return
    const tile = Array.from(wallRef.current.querySelectorAll<HTMLElement>('.kp-wall-tile'))
      .find(item => item.dataset.keeper === pendingChatFocus)
    const target = tile?.querySelector<HTMLTextAreaElement>('.kp-wall-tile-input:enabled') ?? tile
    target?.focus()
    setPendingChatFocus(null)
  }, [pendingChatFocus])

  const budgetTone = streamPlan.documentHidden
    ? 'warn'
    : !streamPlan.observerLive
      ? 'bad'
      : streamPlan.sharedSnapshotCount > 0 || streamPlan.viewStreamOccupied
        ? 'info'
        : 'ok'
  const budgetLabel = streamPlan.documentHidden
    ? '스트림 일시정지'
    : !streamPlan.observerLive
      ? '연결 끊김'
      : streamPlan.viewStreamOccupied
        ? `실시간 ${streamPlan.liveCount}/${streamPlan.effectiveCap} · 외부 스트림 활성`
        : `실시간 ${streamPlan.liveCount}/${streamPlan.effectiveCap}`
  const budgetTitle = streamPlan.documentHidden
    ? '탭이 비활성화되어 모든 워크벤치 스트림을 일시정지했습니다.'
    : !streamPlan.observerLive
      ? 'Observer SSE 연결이 끊겨 스냅샷만 표시 중입니다.'
      : `동시 실시간 구독 보호(2+1 정책): 최대 ${streamPlan.effectiveCap}개 슬롯만 실시간 갱신하고 나머지 ${streamPlan.sharedSnapshotCount}개 슬롯은 공유 스냅샷을 사용해 백그라운드 재조회와 연결 점유를 억제합니다.`

  return html`
    <section
      ref=${wallRef}
      className="kp-wall"
      data-testid="keeper-split-wall"
      data-layout=${layout}
      data-mobile-single-slot=${mobile ? 'true' : 'false'}
      data-stream-cap=${streamPlan.effectiveCap}
      data-live-streams=${streamPlan.liveCount}
      aria-label="Keeper 워크벤치 분할 그리드"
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
          <h2 className="kp-wall-title">워크벤치</h2>
          <span className="kp-pill" data-testid="split-wall-pin-count">
            ${pinnedNames.length} / ${SPLIT_WALL_MAX_PINS}
          </span>
          <span
            className="kp-pill kp-wall-budget-pill"
            data-tone=${budgetTone}
            data-testid="workbench-stream-budget"
            data-live-count=${streamPlan.liveCount}
            data-effective-cap=${streamPlan.effectiveCap}
            title=${budgetTitle}
          >
            ${budgetLabel}
          </span>
        </div>

        <div className="kp-wall-toolbar-right">
          ${!mobile && html`
            <div
              className="kp-wall-layout-modes"
              ...${layoutBar.list}
              aria-label="워크벤치 그리드 프리셋"
              data-testid="workbench-preset-toolbar"
            >
              ${WORKBENCH_GRID_PRESETS.map((preset) => html`
                <button
                  key=${preset}
                  type="button"
                  className="kp-wall-layout-btn"
                  data-testid=${`split-wall-layout-${preset}`}
                  data-preset=${preset}
                  title=${`${PRESET_META[preset].title} · 빈 칸은 목록 순서로 고정하고 남는 칸은 채팅으로 표시`}
                  ...${layoutBar.toggle(preset)}
                  aria-pressed=${matchesPreset && layout === preset}
                  onClick=${() => applyPreset(preset)}
                >
                  <${PresetIcon} preset=${preset} />
                  <span>${PRESET_META[preset].label}</span>
                </button>
              `)}
            </div>
          `}
          <button
            type="button"
            className="btn-ghost btn-sm"
            data-testid="split-wall-exit-btn"
            onClick=${onExitSplitWall}
          >
            워크벤치 종료
          </button>
        </div>
      </header>

      ${mobile && pinnedNames.length > 0 && html`
        <div
          className="kp-wall-mobile-switcher"
          role="tablist"
          aria-label="모바일 슬롯 전환"
          data-testid="workbench-mobile-slot-switcher"
        >
          ${pinnedNames.map((name, idx) => {
            const active = name === resolvedFocusedSlot
            const kind = paneKindOf(effectivePaneKinds, name)
            return html`
              <button
                key=${name}
                type="button"
                role="tab"
                className="kp-wall-mobile-tab"
                tabIndex=${active ? 0 : -1}
                aria-selected=${active}
                data-testid=${`workbench-mobile-slot-tab-${name}`}
                onKeyDown=${(event: ReactKeyboardEvent<HTMLButtonElement>) => {
                  const next = keyboardNavigationIndex(event, 'horizontal', idx, pinnedNames.length, true)
                  if (next === null) return
                  event.preventDefault()
                  const nextName = pinnedNames[next]
                  if (!nextName) return
                  promoteSlotFocus(nextName)
                  const tabs = event.currentTarget.parentElement?.querySelectorAll<HTMLButtonElement>('[role="tab"]')
                  tabs?.[next]?.focus()
                }}
                onClick=${() => promoteSlotFocus(name)}
              >
                <span className="kp-wall-slot-index" aria-hidden="true">${idx + 1}</span>
                <span className="kp-wall-mobile-tab-name">${name}</span>
                <span className="kp-wall-mobile-tab-kind">${PANE_KIND_META[kind].label}</span>
              </button>
            `
          })}
        </div>
      `}

      ${rosterStatus === 'failed' && html`
        <div className="kp-notice kp-read-notice" data-tone="bad" role="alert" data-testid="split-wall-roster-error">
          <span>Keeper 목록을 읽지 못했습니다.${rosterError ? ` · ${rosterError}` : ''}</span>
          ${onRetryRoster && html`
            <button
              type="button"
              className="btn-ghost btn-sm"
              data-testid="split-wall-retry-roster"
              onClick=${onRetryRoster}
            >
              다시 불러오기
            </button>
          `}
        </div>
      `}

      <div
        className="kp-wall-grid"
        data-testid="split-wall-grid"
        data-layout=${mobile ? 'single' : layout}
        data-count=${visiblePinnedNames.length}
      >
        ${visiblePinnedNames.map((name) => {
          const slotIndex = pinnedNames.indexOf(name)
          const keeper = rosterByName.get(name)
          const slotMode: SlotStreamMode = streamPlan.modes.get(name) ?? 'shared_snapshot'
          const paneKind = paneKindOf(effectivePaneKinds, name)
          if (!keeper) {
            const tileKind = rosterStatus === 'failed'
              ? 'failed'
              : rosterStatus === 'value'
                ? 'missing'
                : 'loading'
            const statusText = tileKind === 'failed'
              ? `Keeper 목록을 읽지 못했습니다.${rosterError ? ` (${rosterError})` : ''}`
              : tileKind === 'missing'
                ? (rosterTruncated
                    ? '받은 명단에 없음 · 목록 일부만 받아 이 Keeper의 상태를 표시할 수 없습니다.'
                    : '받은 명단에 없음 · 현재 목록에서 이 Keeper를 찾을 수 없습니다.')
                : 'Keeper 상태를 읽는 중입니다…'
            return html`
              <article
                key=${`${tileKind}:${epoch}:${name}`}
                className="kp-wall-tile"
                data-testid=${`split-wall-tile-${tileKind}-${name}`}
                data-keeper=${name}
                data-slot-index=${slotIndex}
                data-stream-mode=${slotMode}
                aria-label=${`${name} ${tileKind === 'failed' ? '읽기 실패' : tileKind === 'missing' ? '명단에 없음' : '읽는 중'}`}
              >
                <header className="kp-wall-tile-head">
                  <div className="kp-wall-tile-id">
                    <h3 className="kp-wall-tile-name">${name}</h3>
                  </div>
                  <div className="kp-wall-tile-actions">
                    ${tileKind === 'missing' && html`
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="split-tile-open-chat"
                        aria-label=${`${name} 전체 채팅 열기`}
                        onClick=${() => onOpenFullChat(name)}
                      >
                        <${ExternalLink} size=${12} aria-hidden="true" />
                        <span>전체 채팅 열기</span>
                      </button>
                    `}
                    ${tileKind !== 'loading' && onRetryRoster && html`
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="split-tile-retry-roster"
                        onClick=${onRetryRoster}
                      >
                        다시 불러오기
                      </button>
                    `}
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
                  <div
                    className=${tileKind === 'failed' ? 'kp-wall-tile-feedback' : 'kp-wall-tile-locked'}
                    data-tone=${tileKind === 'failed' ? 'bad' : undefined}
                    role=${tileKind === 'failed' ? 'alert' : 'status'}
                  >
                    ${statusText}
                  </div>
                </div>
              </article>
            `
          }
          return html`
            <${SplitWallTile}
              key=${`tile:${epoch}:${name}`}
              keeper=${keeper}
              rosterItems=${rosterItems}
              onOpenGraphKeeper=${openGraphKeeper}
              turnPreviews=${turnPreviews}
              turnsObservation=${turnsObservation}
              turnSnapshot=${turnSnapshot}
              paneKind=${paneKind}
              streamMode=${slotMode}
              focused=${resolvedFocusedSlot === name}
              slotIndex=${slotIndex}
              onFocusSlot=${mobile ? undefined : promoteSlotFocus}
              onPaneKindChange=${handlePaneKindChange}
              onNavigate=${onNavigate}
              patchbayTransport=${patchbayTransport}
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
