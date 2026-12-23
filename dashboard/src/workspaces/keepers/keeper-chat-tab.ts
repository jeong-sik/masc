/**
 * Entity Tab 1: `Chat` (`/keepers/:name/chat`)
 *
 * - `Origin_bare` live AG-UI SSE transcript (`POST /api/v1/keepers/chat/stream`),
 *   paginated history (`/keepers/:k/chat/history/page`), autonomous turns while
 *   「메모리·내부」 is shown (`/keepers/:k/chat/history`), cut-reply journal recovery
 *   (`/keepers/:k/chat/events`), explicit delivery states
 *   (`Queued | Sending | Pending_processing | Confirming_delivery | Streaming | Delivered | Cut_recovered | Failed`).
 * - Hermes-style Composer Footer: Model/Lane pill, circular SVG Context Ring %,
 *   attachments + voice STT trigger, `Enter` Queue vs `⌘↵` Steer (interrupts the running turn), `/btw` side-query.
 * - Opens the Debug Companion on demand (`⌘.`).
 */

import type { WorkspaceInspectPayload } from '../types'
import { html, lazy } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport } from '../../shell/shell-state'
import { useEagerState } from '../../lib/eager-state'
import {
  Suspense,
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { decodeSourcePayload } from '../../components/common/source-payload'
import { callWords } from '../runtime/call-words'
import { callNames } from '../runtime/model-names'
import { KeeperWaitingStrip } from './keeper-waiting-strip'
import { isWaitingUnavailable } from './turn-context'
import { KeeperChatQueueStrip } from './keeper-chat-queue-strip'
import { KeeperChatApprovals, parseApprovalCommand, type KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import { VoiceInput } from '../../components/common/voice-input'
import { KeeperSourcePayload } from './keeper-code-outline'
import { keeperChatDraftScope, useKeeperChatDraft, type KeeperChatDraft } from './keeper-chat-draft'
import {
  AttachmentComposer,
  AttachmentGallery,
  hasFailedAttachments,
  hasUploadingAttachments,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../components/attachments'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { shouldDefaultCollapse, StructuredPayloadView } from '../../components/primitives/structured-payload'

const TOOL_UTF8_ENCODER = new TextEncoder()
import { contextSeverityTone } from '../../api/keeper-diagnostics'
import {
  decodeAttachmentRef,
  dedupeAttachments,
  type AttachmentRef,
} from '../../api/attachments'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { formatObserved, resourceCache } from '../../core/resource-cache'
import type { TurnRecordsResponse } from '../../api/dashboard-turn-records'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
  isPersonKeeper,
  keeperOwnershipKey,
} from './keeper-access'
import {
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
  indexTurnCacheHitsByRef,
  keeperTurnRecordsCacheKey,
  turnCacheHitPillTone,
  type TurnCacheHitMetric,
} from './turn-cache-hit'
import { observerConnected, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { randomUuid } from '../../lib/uuid'
import { readDiscordOperator, type DiscordReplyAuthority } from './discord-reply'
import { DiscordReplyPanel } from './discord-reply-panel'
import {
  cancelQueuedChatOperation,
  createChatStreamFrameDispatcher,
  enqueueKeeperChat,
  fetchKeeperChatHistoryPageApi,
  fetchKeeperChatControl,
  fetchKeeperToolResultApi,
  fetchKeeperTurnRecordsApi,
  fetchKeeperWaitingInventoryApi,
  fetchQueuedChatOperations,
  formatChatSurfaceLabel,
  formatContextDetail,
  moveQueuedChatOperationToEndApi,
  observeRosterContextPct,
  parseKeeperLiveObserverEvent,
  recoverCutReplyFromJournal,
  runQueuedChatOperationNext,
  streamKeeperChat,
  type ChatStreamFrameDispatcher,
  type ChatSubmitMode,
  type KeeperObserverChatSignal,
  type RecoveredChatOperationState,
  type SteerTarget,
  type StreamKeeperChatCallbacks,
  type readKeeperRosterSources,
} from './keepers-api'
import { fetchKeeperAutonomousTurnsApi, withAutonomousTurns } from './chat-autonomous-turns'
import { KeeperTurnElapsed, OpenWorkSince, useNowMs } from './turn-elapsed'
import { isImeComposing } from '../../lib/keyboard'
import { COMMON_COPY, TURN_ACTIVITY_COPY } from '../../lib/copy'
import {
  dedupeHistoryToolRows,
  extractDelegateCardInfo,
  findRecordedOperationReply,
  findToolCallIndex,
  formatElapsedCompact,
  formatTurnActivityLabel,
  formatTurnLaneLabel,
  groupTranscriptEntries,
  hasSettledOperation,
  internalModeLabel,
  isUnaddressedBroadcast,
  loadChatBlockPrefs,
  mergeLatestHistoryPage,
  nextInternalMode,
  nextThinkingMode,
  nextToolsMode,
  parseChatMessageBlocks,
  prettyFormatPayload,
  toolResultMarkdownPreview,
  saveChatBlockPrefs,
  shouldRenderChatEntry,
  summarizeCompact,
  summarizePayloadLine,
  summarizeToolHistogram,
  thinkingModeLabel,
  toolsModeLabel,
  toolStatusMeta,
  upsertStreamToolCall,
  type ChatBlockPrefs,
} from './chat-blocks'
import { previewForObservedTurn, retainTurnPreview, type ReceivedTurnPreview } from './chat-turn-progress'
import {
  acceptedReplyState,
  appendStreamNotice,
  chatProviderRetry,
  providerRetryLabel,
  runtimeAttemptLabel,
  streamNoticePrefix,
} from './chat-stream-notices'
import {
  hasOpenToolCall,
  openActivityLeavesMasc,
  openActivityPhrase,
  openActivityReachLabel,
  openActivityTone,
  openWorkPieces,
} from './turn-open-work'
import {
  type ChatFramePosition,
  chatFramePositionKey,
  compareChatFramePosition,
} from '../../lib/keeper-chat-frame-position'
import { turnDoing, turnDoingBesideRows } from './turn-doing'
import { connectorTemplate } from './connector-results'
import { connectorPresentation, type ConnectorPresentation } from './connector-recorded'
import { mayHaveToolImages } from './tool-result-presentation'
import { ConnectorLabel, ConnectorOutput } from './connector-result-cards'
import {
  TOOL_RESULT_MAX_PAGES_PER_BURST,
  TOOL_RESULT_PAGE_BYTES,
  applyToolResultError,
  applyToolResultPage,
  copyTextToClipboard,
  fetchToolResultContinuation,
  formatByteSize,
  formatToolResultProgress,
  isLongToolOutput,
  readStoredOriginal,
  storedResultLabel,
  type ToolResultState,
} from './tool-result-state'
import type {
  BtwQueryState,
  ChatDeliveryState,
  ChatToolBlock,
  ChatTranscriptEntry,
  KeeperActiveTurn,
  KeeperRosterItem,
  KeeperWaitingInventoryData,
  QueuedChatOperation,
  TurnOpenActivity,
} from './types'

import type { DebugCompanionFocusTurn } from './keeper-debug-companion'
import type { ReplyEvidenceTarget } from './keeper-reply-evidence'

const LazyKeeperDebugCompanion = lazy(async () => ({
  default: (await import('./keeper-debug-companion')).KeeperDebugCompanion,
}))

const LazyKeeperReplyEvidence = lazy(async () => ({
  default: (await import('./keeper-reply-evidence')).KeeperReplyEvidence,
}))

type TurnSnapshot = ReturnType<typeof readKeeperRosterSources>['turns']

export interface KeeperChatTabProps {
  readonly keeper: KeeperRosterItem
  readonly composerDraft?: KeeperChatDraft
  readonly turnSnapshot?: TurnSnapshot
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onSelectKeeper?: (name: string) => void
  readonly onMutated: () => void
}

const RING_CIRCUMFERENCE = 2 * Math.PI * 8.5
const BOTTOM_STICKY_THRESHOLD_PX = 72
const INITIAL_RENDER_WINDOW = 120
const MAX_RENDER_WINDOW = 1000
const STEERED_STREAM = Symbol('steered chat stream')

/** RFC open-tool-carries-cohort-and-reach D4: the turn's open work, one row
 *  each, with how long it has been in its current stage. */
function OpenWorkRows({ activities, live }: {
  readonly activities: readonly TurnOpenActivity[]
  readonly live: boolean
}) {
  const now = useNowMs(live)
  const row = (activity: TurnOpenActivity, key: string) => {
    const reach = openActivityReachLabel(activity)
    const seconds = Math.max(0, (now - activity.since_unix * 1000) / 1000)
    return html`
      <li className="kp-open-work-row" key=${key} data-tone=${openActivityTone(activity)}
        data-leaves-masc=${openActivityLeavesMasc(activity) ? 'true' : 'false'}>
        <span className="kp-open-work-glyph" aria-hidden="true">${activity.kind === 'tool' ? '▪' : '✦'}</span>
        <span className="kp-open-work-phrase">${openActivityPhrase(activity)}</span>
        ${reach && html`<span className="kp-open-work-reach">${reach}</span>`}
        ${live && html`<span className="kp-turn-elapsed kp-open-work-elapsed">${formatElapsedCompact(seconds)}</span>`}
      </li>
    `
  }
  return html`
    <ul className="kp-open-work" data-testid="chat-open-work" aria-label="진행 중인 일">
      ${openWorkPieces(activities).map((piece, index) => piece.kind === 'single'
        ? row(piece.activity, `s${index}`)
        : html`
          <li className="kp-open-work-batch" key=${`b${index}`}>
            <span className="kp-open-work-batch-head">
              ${piece.members.length < piece.batchSize
                ? `동시 실행 ${piece.members.length}/${piece.batchSize}개 진행 중`
                : `동시 실행 ${piece.members.length}개`}
            </span>
            <ul className="kp-open-work">
              ${piece.members.map((member, memberIndex) => row(member, `b${index}:${memberIndex}`))}
            </ul>
          </li>
        `)}
    </ul>
  `
}

type ChatRead = 'history' | 'queue' | 'waiting' | 'delivery'

type PendingStreamSubmission = {
  readonly keeperName: string
  readonly user: ChatTranscriptEntry
  readonly assistant: ChatTranscriptEntry
  readonly state?: RecoveredChatOperationState
  readonly inFlight: boolean
}

// Keep ownership when the Keeper tab unmounts. These entries belong to the
// active browser session epoch; an account or workspace change retires them.
const pendingStreamSubmissions = new Map<string, PendingStreamSubmission>()
const pendingSubmissionListeners = new Set<(keeperName: string, reads: readonly ChatRead[]) => void>()
sessionEpoch.subscribe(() => pendingStreamSubmissions.clear())

function notifyPendingSubmission(keeperName: string, reads: readonly ChatRead[]) {
  for (const listener of pendingSubmissionListeners) listener(keeperName, reads)
}

function releaseInFlightSubmission(
  operationId: string,
  startEpoch: number,
  reads: readonly ChatRead[] = ['delivery'],
) {
  if (!isEpochCurrent(startEpoch)) return
  const existing = pendingStreamSubmissions.get(operationId)
  if (!existing || !existing.inFlight) return
  pendingStreamSubmissions.set(operationId, { ...existing, inFlight: false })
  notifyPendingSubmission(existing.keeperName, reads)
}

function projectPendingSubmission(
  messages: readonly ChatTranscriptEntry[],
  operationId: string,
  pending: PendingStreamSubmission,
): readonly ChatTranscriptEntry[] {
  if (hasSettledOperation(messages, operationId)
    || (pending.assistant.replyOperationId && hasSettledOperation(messages, pending.assistant.replyOperationId))) {
    return messages
  }
  const alreadyAccepted = messages.some((entry) =>
    entry.deliveryProvenance?.delivery_key.kind === 'operation'
    && entry.deliveryProvenance.delivery_key.operation_id === operationId
    && entry.deliveryProvenance.transcript_slot.kind === 'accepted_user')
  const visibleUser = messages.some((entry) => entry.id === pending.user.id)
  const visibleAssistant = messages.some((entry) => entry.id === pending.assistant.id)
  return [
    ...messages,
    ...(!visibleUser && !alreadyAccepted ? [pending.user] : []),
    ...(!visibleAssistant ? [pending.assistant] : []),
  ]
}

type QueueRead = {
  readonly keeperName: string
  readonly epoch: number
  readonly operations: readonly QueuedChatOperation[]
} & (
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly refreshing?: boolean }
  | { readonly kind: 'error'; readonly message: string; readonly retrying?: boolean }
)

type KeeperMessagesState = {
  readonly keeperName: string
  readonly entries: readonly ChatTranscriptEntry[]
}

function readOnOpen(tool: ChatToolBlock) {
  // An inline result can omit the original MCP index. Opening a real
  // execution explicitly should still load its authoritative page.
  return !tool.inferredName && toolStatusMeta(tool.status).tone !== 'bad'
}

/** A tool still open when its run ends, finished or cancelled: it completed
 *  if it has a result, else the run left it interrupted. A continuation that
 *  waited for gate approval and was cancelled in the queue ends here too, so
 *  its tool stops offering the approval. */
function settleToolAtRunEnd(tc: ChatToolBlock): ChatToolBlock {
  return tc.status === 'running' || tc.status === 'awaiting_result' || tc.status === 'awaiting_approval'
    ? {
        ...tc,
        status: tc.executionId || tc.result !== undefined ? 'completed' : 'interrupted',
        progressLabel: undefined,
      }
    : tc
}

function chatInstant(ts: number): Date | null {
  if (!Number.isFinite(ts) || ts <= 0) return null
  const ms = ts < 1_000_000_000_000 ? ts * 1000 : ts
  const instant = new Date(ms)
  return Number.isFinite(instant.getTime()) ? instant : null
}

function formatChatTime(ts: number): string | null {
  const d = chatInstant(ts)
  if (d === null) return null
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  return `${hh}:${mm}`
}

function formatChatSpeakerLabel(msg: ChatTranscriptEntry, keeperName: string, autonomousSummary: string | null, memoryOnly: boolean): string {
  if (msg.role === 'user') {
    const actor = msg.speakerName ?? msg.speakerId ?? null
    if (msg.speakerAuthority === 'keeper') {
      return `Keeper · ${actor ?? 'keeper'}`
    }
    if (msg.speakerAuthority === 'external') {
      return actor ? `${actor} (외부)` : '외부 발신자'
    }
    if (msg.speakerAuthority === 'agent_session') {
      return actor ? `${actor} (에이전트 세션)` : '에이전트 세션'
    }
    if (msg.speakerAuthority === 'owner') {
      return actor && actor.toLowerCase() !== 'operator' ? `Operator (${actor})` : 'Operator'
    }
    return actor ?? msg.speakerLabel ?? '사용자'
  }
  // The Keeper's account sent it; an operator wrote it from the Dashboard.
  if (msg.deliveryProvenance?.delivery_key.kind === 'operator_reply') return `Operator 답장 · ${keeperName} 계정`
  if (autonomousSummary !== null) return `${keeperName} · Autonomous Turn`
  if (memoryOnly) return `${keeperName} · Memory Recall`
  if (msg.toolName) return `Tool · ${msg.toolName}`
  return keeperName
}

function deliveryBadgeLabel(state: ChatDeliveryState | undefined): string | null {
  switch (state) {
    case 'Queued':
      return '전송 대기'
    case 'Sending':
      return '전송 중'
    case 'Pending_processing':
      return '응답 대기'
    case 'Confirming_delivery':
      return '전송 확인 중'
    case 'Streaming':
      return '생성 중'
    case 'Cut_recovered':
      return '복구됨'
    case 'Failed':
      return '전송 실패'
    case 'Delivered':
    default:
      return null
  }
}

function deliveryBadgeTone(state: ChatDeliveryState | undefined): 'ok' | 'warn' | 'bad' | 'info' | 'brass' | undefined {
  switch (state) {
    case 'Queued':
    case 'Pending_processing':
      return 'warn'
    case 'Sending':
    case 'Confirming_delivery':
      return 'info'
    case 'Streaming':
      return 'brass'
    case 'Delivered':
    case 'Cut_recovered':
      return 'ok'
    case 'Failed':
      return 'bad'
    default:
      return undefined
  }
}

const MAX_TOOL_RESULT_CACHE = 50
const MAX_AUTO_HYDRATE_TOOL_RESULTS = 8
const MAX_OBSERVER_SEEN_POSITIONS = 4096
const MAX_OBSERVER_STREAMS = 100
const MAX_LOCAL_OWNED_OPS = 200

interface ObserverOperationStream {
  readonly operationId: string
  executionId: string
  readonly assistantId: string
  dispatcher: ChatStreamFrameDispatcher | null
  cancelPendingDeltas: (() => void) | null
  // Insertion order; the oldest positions leave first and raise the watermark.
  readonly seenPositions: Map<string, ChatFramePosition>
  evictedWatermark: ChatFramePosition | null
  entryCreated: boolean
  terminal: boolean
  completedAtHistorySeq: number | null
  shadowed: boolean
}

function isRecordLike(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function nonBlankStr(value: unknown): string | null {
  return typeof value === 'string' && value.trim().length > 0 ? value.trim() : null
}

function recordObserverPosition(stream: ObserverOperationStream, position: ChatFramePosition): boolean {
  const key = chatFramePositionKey(position)
  const watermark = stream.evictedWatermark
  if ((watermark !== null && compareChatFramePosition(position, watermark) <= 0) || stream.seenPositions.has(key)) {
    return false
  }
  stream.seenPositions.set(key, position)
  while (stream.seenPositions.size > MAX_OBSERVER_SEEN_POSITIONS) {
    const oldest = stream.seenPositions.entries().next().value
    if (oldest === undefined) break
    const [oldestKey, oldestPosition] = oldest
    stream.seenPositions.delete(oldestKey)
    if (stream.evictedWatermark === null || compareChatFramePosition(oldestPosition, stream.evictedWatermark) > 0) {
      stream.evictedWatermark = oldestPosition
    }
  }
  return true
}

function addBoundedOpId(set: Set<string>, id: string, maxSize: number): void {
  if (set.has(id)) {
    set.delete(id)
  }
  set.add(id)
  while (set.size > maxSize) {
    const oldest = set.values().next().value
    if (oldest === undefined) break
    set.delete(oldest)
  }
}

function setBoundedObserverStream(
  map: Map<string, ObserverOperationStream>,
  operationId: string,
  stream: ObserverOperationStream,
): void {
  map.set(operationId, stream)
  while (map.size > MAX_OBSERVER_STREAMS) {
    let evictKey: string | undefined
    for (const [key, candidate] of map) {
      if (key !== operationId && (candidate.terminal || candidate.shadowed)) {
        evictKey = key
        break
      }
    }
    if (evictKey === undefined) {
      for (const key of map.keys()) {
        if (key !== operationId) {
          evictKey = key
          break
        }
      }
    }
    if (evictKey === undefined) break
    map.delete(evictKey)
  }
}

function isOperationSettledInEntries(
  entries: readonly ChatTranscriptEntry[],
  operationId: string,
): boolean {
  if (hasSettledOperation(entries, operationId)) return true
  return entries.some(
    (entry) =>
      entry.role === 'assistant'
      && (entry.operationId === operationId || entry.replyOperationId === operationId)
      && (entry.deliveryState === 'Delivered' || entry.deliveryState === 'Cut_recovered'),
  )
}

function entryDisplayAttachments(msg: ChatTranscriptEntry): readonly AttachmentRef[] {
  const fromCanonical = msg.attachments ?? []
  const fromLegacy = (msg.retainedImages ?? [])
    .map((img) => decodeAttachmentRef({ t: 'image', src: img.path, cap: img.caption }))
    .filter((ref): ref is AttachmentRef => ref !== null)
  if (fromCanonical.length === 0) return fromLegacy
  if (fromLegacy.length === 0) return fromCanonical
  return dedupeAttachments([...fromCanonical, ...fromLegacy])
}

function joinThinkingMap(map: Map<string, string>): string | undefined {
  const ordered = Array.from(map.values()).filter((v) => v.length > 0)
  return ordered.length > 0 ? ordered.join('\n\n') : undefined
}

function setBoundedToolResultCache(
  prev: Record<string, ToolResultState>,
  key: string,
  entry: ToolResultState,
): Record<string, ToolResultState> {
  const next: Record<string, ToolResultState> = { ...prev }
  delete next[key]
  next[key] = entry
  const keys = Object.keys(next)
  while (keys.length > MAX_TOOL_RESULT_CACHE) {
    const oldest = keys.shift()
    if (oldest) delete next[oldest]
  }
  return next
}

export function KeeperChatTab(props: KeeperChatTabProps) {
  const session = authSession.value
  if (!canAccessKeeperChat(props.keeper.ownership, session)) {
    const person = isPersonKeeper(props.keeper.ownership)
    const unknownOwnership = !props.keeper.ownership || props.keeper.ownership.kind === 'unknown'
    return html`
      <div className="kp-scroll-pane" data-keeper-tab="chat">
        <div className="kp-card" data-testid=${person ? 'keeper-chat-owner-only' : 'keeper-chat-access-denied'} role="status">
          <h3>Chat · ${props.keeper.name}</h3>
          <p className="kp-roster-sub">
            ${person
              ? '개인 Keeper의 대화·이력·승인·질문은 소유자 전용입니다.'
              : unknownOwnership
                ? 'Keeper 소유권을 확인할 수 없어 대화 접근이 차단되었습니다.'
                : '워크스페이스 구성원(Admin/Worker)만 Keeper 대화에 접근할 수 있습니다.'}
          </p>
        </div>
      </div>
    `
  }
  return html`<${KeeperChatView} ...${props} />`
}

function KeeperChatView(props: KeeperChatTabProps) {
  const names = callNames.value
  const { keeper } = props
  const ownershipKey = keeperOwnershipKey(keeper.ownership)
  // A stream marks its own record (entryCreated, terminal) inside the updaters below and reads
  // the marks right after, so each updater runs when the setter is called.
  const [messagesState, setMessagesState] = useEagerState<KeeperMessagesState>(() => ({
    keeperName: keeper.name,
    entries: [],
  }))
  const messagesStateRef = useRef<KeeperMessagesState>(messagesState)
  messagesStateRef.current = messagesState
  const isSwitchingKeeper = messagesState.keeperName !== keeper.name
  const scopedMessages = isSwitchingKeeper ? [] : messagesState.entries
  const [nextCursor, setNextCursor] = useState<string | null>(null)
  const [hasMore, setHasMore] = useState(false)
  // Broadcasts the server left out: the newest page's count, replaced on each
  // read of it, plus every older page's count.
  const [omittedBroadcasts, setOmittedBroadcasts] = useState<{
    readonly keeperName: string
    readonly head: number
    readonly earlier: number
  }>({ keeperName: keeper.name, head: 0, earlier: 0 })
  const [loadingHistory, setLoadingHistory] = useState(true)
  const [historyError, setHistoryError] = useState<string | null>(null)

  const [queueRead, setQueueRead] = useState<QueueRead | null>(null)
  const queue = queueRead?.keeperName === keeper.name && isEpochCurrent(queueRead.epoch)
    ? queueRead
    : null
  const queuedOps = queue?.operations ?? []
  const [queueMutating, setQueueMutating] = useState(false)
  const [queueMutationError, setQueueMutationError] = useState<string | null>(null)
  const queueMutSeqRef = useRef(0)
  const queueMutatingRef = useRef(false)
  const composerScope = keeperChatDraftScope(keeper, authSession.value, sessionEpoch.value)
  const composer = useKeeperChatDraft(composerScope, props.composerDraft)
  const draft = composer.text.value
  const setDraft = (next: string | ((cur: string) => string)) => {
    composer.text.value = typeof next === 'function' ? next(composer.text.peek()) : next
  }
  const [discordReplyId, setDiscordReplyId] = useState<string | null>(null)
  const discordReplyTrigger = useRef<HTMLButtonElement | null>(null)
  const discordSession = authSession.value
  const discordEpoch = sessionEpoch.value
  useEffect(() => {
    queueMutSeqRef.current += 1
    queueMutatingRef.current = false
    setQueueMutating(false)
    setQueueMutationError(null)
  }, [keeper.name, discordEpoch])
  const canReadPrivateContent = canAccessKeeperPrivateContent(keeper.ownership, discordSession)
  const canRunQueuedNext = canAdminOperatorKeeper(keeper.ownership, discordSession)
  // A phone composes like a message thread: iOS dictation replaces the
  // server-side microphone, and the debug tools stay on a keyboard device.
  const mobile = isMobileViewport.value
  const canTranscribeVoice = canAccessAdmin(discordSession) && !mobile
  const canAttach = !isSharedWorkspaceReadOnly(discordSession)
  const canTokenReadChat = canAccessKeeperChat(keeper.ownership, discordSession)
  const turnRecordsCacheKey = keeperTurnRecordsCacheKey(keeper.name, 60)
  const turnRecordsObs = resourceCache.observe<TurnRecordsResponse>(turnRecordsCacheKey).value
  const knownTurnRefs = useMemo<ReadonlySet<string>>(() => {
    if (!canTokenReadChat || turnRecordsObs.kind !== 'value') return new Set()
    const refs = new Set<string>()
    for (const row of turnRecordsObs.data.entries) {
      if (row.record.turn_ref) refs.add(row.record.turn_ref)
    }
    return refs
  }, [canTokenReadChat, turnRecordsObs])
  const turnCacheHits = useMemo<ReadonlyMap<string, TurnCacheHitMetric>>(
    () => (canTokenReadChat && turnRecordsObs.kind === 'value'
      ? indexTurnCacheHitsByRef(turnRecordsObs.data.entries)
      : new Map()),
    [canTokenReadChat, turnRecordsObs],
  )
  const latestCompletedTurnRef = useMemo(() => {
    if (!canTokenReadChat) return null
    for (let i = scopedMessages.length - 1; i >= 0; i -= 1) {
      const m = scopedMessages[i]!
      const isSettled =
        !m.deliveryState
        || m.deliveryState === 'Delivered'
        || m.deliveryState === 'Cut_recovered'
        || m.deliveryState === 'Failed'
      if (m.role === 'assistant' && m.turnRef && isSettled) {
        return m.turnRef
      }
    }
    return null
  }, [canTokenReadChat, scopedMessages])
  const needsTurnCacheFetch = latestCompletedTurnRef !== null && !knownTurnRefs.has(latestCompletedTurnRef)
  const [turnCacheRetryGen, setTurnCacheRetryGen] = useState(0)
  const isTurnCacheStale = turnRecordsObs.kind === 'value' && turnRecordsObs.stale === true
  const wasTurnCacheStaleRef = useRef(false)
  useEffect(() => {
    if (isTurnCacheStale && !wasTurnCacheStaleRef.current) {
      setTurnCacheRetryGen((n) => n + 1)
    }
    wasTurnCacheStaleRef.current = isTurnCacheStale
  }, [isTurnCacheStale])
  useEffect(() => subscribeObserverResync(() => {
    setTurnCacheRetryGen((n) => n + 1)
  }), [])
  const attemptedCacheTurnRef = useRef<string | null>(null)
  useEffect(() => {
    attemptedCacheTurnRef.current = null
    wasTurnCacheStaleRef.current = false
  }, [keeper.name, discordEpoch])
  useEffect(() => {
    if (!canTokenReadChat || !needsTurnCacheFetch || !latestCompletedTurnRef) return
    const attemptKey = `${keeper.name}:${discordEpoch}:${latestCompletedTurnRef}:${turnCacheRetryGen}`
    if (attemptedCacheTurnRef.current === attemptKey) return
    attemptedCacheTurnRef.current = attemptKey
    // Always invalidate before fetching so a newly completed turn never coalesces into a stale in-flight read
    resourceCache.invalidateKey(turnRecordsCacheKey)
    void resourceCache.fetch(
      turnRecordsCacheKey,
      () => fetchKeeperTurnRecordsApi(keeper.name, 60),
      { ttlMs: 12_000, topics: ['keeper_turn', 'keeper_turns', 'keeper-prompt'], reason: 'mount' },
    )
  }, [canTokenReadChat, keeper.name, discordEpoch, turnRecordsCacheKey, needsTurnCacheFetch, latestCompletedTurnRef, turnCacheRetryGen])
  const [discordAuthority, setDiscordAuthority] = useState<(DiscordReplyAuthority & { epoch: number }) | null>(null)
  const hasDiscordReplySource = scopedMessages.some(msg => msg.discordReplyOrigin)
  const canDiscordReply = canAdminOperatorKeeper(keeper.ownership, discordSession) && 'accountId' in discordSession
  const discordOperator = canDiscordReply && discordAuthority?.epoch === discordEpoch ? discordAuthority : null
  useEffect(() => {
    if (!canDiscordReply || !hasDiscordReplySource) return
    let live = true
    void readDiscordOperator().then(authority => {
      if (authority && live && isEpochCurrent(discordEpoch)) {
        setDiscordAuthority({ ...authority, epoch: discordEpoch })
      }
    })
    return () => { live = false }
  }, [discordEpoch, canDiscordReply, hasDiscordReplySource])
  const composerAttachments = composer.attachments.value
  const setComposerAttachments = useCallback((update: (items: readonly ComposerAttachmentItem[]) => readonly ComposerAttachmentItem[]) => {
    composer.attachments.value = update(composer.attachments.peek())
  }, [composer])
  const [sending, setSending] = useState(false)
  const [followUpSubmitting, setFollowUpSubmitting] = useState(false)
  const composerSubmitDisabled = followUpSubmitting
    || hasUploadingAttachments(composerAttachments) || hasFailedAttachments(composerAttachments)
  const [controlToken, setControlToken] = useState<string | null>(keeper.chat_control_token)
  const [companionOpen, setCompanionOpen] = useState(false)
  const [companionFocusTurn, setCompanionFocusTurn] = useState<DebugCompanionFocusTurn | null>(null)
  const [replyEvidence, setReplyEvidence] = useState<{
    readonly keeperName: string
    readonly epoch: number
    readonly messageId: string
    readonly target: ReplyEvidenceTarget
    readonly preview: string
    readonly time: Date | null
  } | null>(null)
  const replyEvidenceId = useId()
  const replyEvidenceTrigger = useRef<HTMLButtonElement>(null)
  const activeReplyEvidence = replyEvidence !== null
    && canReadPrivateContent
    && replyEvidence.keeperName === keeper.name
    && replyEvidence.epoch === discordEpoch
    ? replyEvidence : null
  useEffect(() => {
    if (activeReplyEvidence?.target.kind !== 'pending') return
    const live = scopedMessages.find((entry) =>
      entry.id === activeReplyEvidence.messageId && entry.deliveryProvenance === undefined)
    const turnRef = activeReplyEvidence.target.turnRef ?? live?.turnRef
    if (turnRef === undefined) return
    const operationId = live?.replyOperationId ?? activeReplyEvidence.target.operationId
    const recorded = findRecordedOperationReply(scopedMessages, operationId, turnRef)
    if (recorded === null) return
    setReplyEvidence((current) => current !== activeReplyEvidence ? current : {
      ...current,
      target: { kind: 'reply', replyId: recorded.id, turnRef },
      preview: summarizeCompact(parseChatMessageBlocks(recorded).bodyText, 200),
      time: chatInstant(recorded.ts),
    })
  }, [activeReplyEvidence, scopedMessages])
  const evidenceMessageId = activeReplyEvidence?.target.kind === 'reply'
    ? activeReplyEvidence.target.replyId : activeReplyEvidence?.messageId
  const sidePanelOpen = companionOpen || activeReplyEvidence !== null
  const companionFocusSeqRef = useRef(0)
  useEffect(() => {
    setCompanionFocusTurn(null)
    setReplyEvidence(null)
  }, [keeper.name, discordEpoch])
  const closeReplyEvidence = useCallback(() => {
    setReplyEvidence(null)
    const trigger = replyEvidenceTrigger.current
    if (trigger?.isConnected) trigger.focus({ preventScroll: true })
    else composerRef.current?.focus({ preventScroll: true })
  }, [])
  const closeCompanion = useCallback(() => {
    setCompanionOpen(false)
    setCompanionFocusTurn(null)
  }, [])
  const toggleCompanion = useCallback(() => {
    setReplyEvidence(null)
    setCompanionFocusTurn(null)
    setCompanionOpen((prev) => !prev)
  }, [])
  const openCompanionForTurn = useCallback((turnRef: string) => {
    companionFocusSeqRef.current += 1
    setReplyEvidence(null)
    setCompanionFocusTurn({ turnRef, tab: 'context', seq: companionFocusSeqRef.current })
    setCompanionOpen(true)
  }, [])
  const chatShellRef = useRef<HTMLDivElement>(null)
  const { size: companionWidth, setSize: setCompanionWidth } = useSplitSize({
    id: 'keeper-debug-companion',
    defaultSize: 380,
    min: 280,
    max: 680,
  })
  const [blockPrefs, setBlockPrefs] = useState<ChatBlockPrefs>(() => loadChatBlockPrefs())

  const updateBlockPrefs = useCallback((updater: (cur: ChatBlockPrefs) => ChatBlockPrefs) => {
    const cur = blockPrefsRef.current
    const next = updater(cur)
    blockPrefsRef.current = next
    saveChatBlockPrefs(next)
    setBlockPrefs(next)
    if (next.tools !== cur.tools) {
      autoOpenedGroupsRef.current.clear()
      expandedCardKeysRef.current = {}
      renderedOpenRef.current.clear()
      setExpandedCardKeys({})
    }
    if (next.thinking !== cur.thinking) {
      setExpandedThinkingKeys({})
    }
  }, [])

  // Autonomous turns sit under 「메모리·내부」 and are read only while it is
  // shown. A finished turn or an observer resync bumps the generation.
  const showInternal = blockPrefs.internal === 'shown'
  const [autonomousGen, setAutonomousGen] = useState(0)
  const [autonomousRead, setAutonomousRead] = useState<{
    readonly keeperName: string
    readonly epoch: number
    readonly entries: readonly ChatTranscriptEntry[]
    readonly error: string | null
  } | null>(null)
  useEffect(() => {
    if (!showInternal || !canTokenReadChat) return
    const ctrl = new AbortController()
    const keeperName = keeper.name
    const epoch = currentSessionEpoch()
    void fetchKeeperAutonomousTurnsApi(keeperName, ctrl.signal).then((result) => {
      if (ctrl.signal.aborted || !isEpochCurrent(epoch)) return
      setAutonomousRead((previous) => {
        // A failed reread keeps the turns already shown and reports the failure.
        const shown = previous?.keeperName === keeperName && previous.epoch === epoch ? previous.entries : []
        return result.ok
          ? { keeperName, epoch, entries: result.value, error: null }
          : { keeperName, epoch, entries: shown, error: result.error.message }
      })
    })
    return () => ctrl.abort()
  }, [showInternal, canTokenReadChat, keeper.name, discordEpoch, autonomousGen])
  const autonomous = showInternal && canTokenReadChat
    && autonomousRead?.keeperName === keeper.name && autonomousRead.epoch === discordEpoch
    ? autonomousRead : null

  const [btw, setBtw] = useState<BtwQueryState>({
    status: 'idle',
    prompt: '',
    reply: '',
    error: null,
  })
  const [btwOpen, setBtwOpen] = useState(false)
  const [btwInput, setBtwInput] = useState('')
  const [renderWindow, setRenderWindow] = useState(INITIAL_RENDER_WINDOW)
  const [isNearBottom, setIsNearBottom] = useState(true)
  const [unseenBelowCount, setUnseenBelowCount] = useState(0)
  const [toolResultCache, setToolResultCache] = useState<Record<string, ToolResultState>>({})
  const [expandedCardKeys, setExpandedCardKeys] = useState<Record<string, boolean>>({})
  const [expandedThinkingKeys, setExpandedThinkingKeys] = useState<Record<string, boolean>>({})
  const [expandedPreKeys, setExpandedPreKeys] = useState<Record<string, boolean>>({})
  const [foldedPreKeys, setFoldedPreKeys] = useState<Record<string, boolean>>({})
  const [treePreKeys, setTreePreKeys] = useState<Record<string, boolean>>({})
  const [rawSourcePreKeys, setRawSourcePreKeys] = useState<Record<string, boolean>>({})
  const [copiedPreKey, setCopiedPreKey] = useState<string | null>(null)
  const [waitingInventory, setWaitingInventory] = useState<KeeperWaitingInventoryData | null>(null)
  // On a phone the status chip above the conversation counts the waiting rows
  // and its menu names the first of each kind, so the strip under the
  // conversation is left out, unless it says what the chip cannot: why a row
  // is blocked (only the strip reads `detail`), or anything at all when the
  // turns read brought no summary. Half the Keepers wait on a schedule all
  // day, and the strip would repeat 예약 1건 over the composer in each.
  const waitingSummary = props.keeper.waiting_summary
  const chipShowsWaiting = waitingSummary != null && !isWaitingUnavailable(waitingSummary)
    && (waitingInventory?.rows.every((row) => row.detail_lines.length === 0) ?? true)
  const showWaitingStrip = (waitingInventory?.rows.length ?? 0) > 0 && !(isMobileViewport.value && chipShowsWaiting)
  const [turnPreviews, setTurnPreviews] = useState<readonly ReceivedTurnPreview[]>([])
  const [invalidatedTurnData, setInvalidatedTurnData] = useState<
    Extract<TurnSnapshot, { kind: 'value' }>['data'] | undefined
  >()

  const chatListRef = useRef<HTMLDivElement>(null)
  const chatFeedRef = useRef<HTMLDivElement>(null)
  const composerRef = useRef<HTMLTextAreaElement>(null)
  const approvalsRef = useRef<KeeperChatApprovalsHandle>(null)
  useLayoutEffect(() => {
    if (composer.focusOnOpen && composerRef.current) {
      composer.focusOnOpen = false
      composerRef.current.focus()
      const end = composerRef.current.value.length
      composerRef.current.setSelectionRange(end, end)
    }
  }, [composer])
  const openAttachmentPickerRef = useRef<(() => void) | null>(null)
  const streamAbortRef = useRef<AbortController | null>(null)
  const btwAbortRef = useRef<AbortController | null>(null)
  const sendingRef = useRef(false)
  const followUpSubmittingRef = useRef(false)
  // The draft a Steer holds while it reads the turn row. The draft stays in the
  // composer during that read, so the same draft is not sent a second time.
  const steerReadDraftRef = useRef<{
    readonly text: string
    readonly items: readonly ComposerAttachmentItem[]
  } | null>(null)
  const streamRunIdRef = useRef(0)
  const sendingOperationRef = useRef<{ operationId: string; executionId: string } | null>(null)
  const observerStreamsRef = useRef<Map<string, ObserverOperationStream>>(new Map())
  const localOwnedOpIdsRef = useRef<Set<string>>(new Set())
  const refreshChatRef = useRef<(...reads: ChatRead[]) => void>(() => {})
  const retryQueueRef = useRef<() => void>(() => {})
  const stickToBottomRef = useRef(true)
  const forceScrollBottomRef = useRef(true)
  const pendingPrependAnchorRef = useRef<{ readonly prevScrollHeight: number; readonly prevScrollTop: number } | null>(null)
  const prevTailSigRef = useRef('')
  const mountedRef = useRef(true)
  const activeKeeperRef = useRef(keeper.name)
  const turnRead = props.turnSnapshot
  const turnReadRef = useRef(turnRead)
  turnReadRef.current = turnRead
  const lastTurn = useRef<{
    readonly keeper: string
    readonly epoch: number
    readonly active: KeeperActiveTurn | null
    readonly updatedAt: number
    readonly retiredOwners: Set<string>
    readonly currentData?: Extract<TurnSnapshot, { kind: 'value' }>['data']
  } | null>(null)
  const row = turnRead?.kind === 'value' ? turnRead.data.get(keeper.name) : undefined
  let snapshot = lastTurn.current?.keeper === keeper.name && isEpochCurrent(lastTurn.current.epoch)
    ? lastTurn.current : null
  if (turnRead?.kind === 'value' && row?.status === 'ok' && (!turnRead.stale || !snapshot)) {
    const retiredOwners = snapshot?.retiredOwners ?? new Set<string>()
    const previousOwner = snapshot?.active?.owner_key
    const observedOwner = row.active?.owner_key
    // An idle or replacement receipt can end an owner before its first
    // preview arrives. A preview for another owner may still be ahead of HTTP.
    if (!turnRead.stale && previousOwner
        && (row.active === null || (observedOwner && observedOwner !== previousOwner))) {
      retiredOwners.add(previousOwner)
    }
    snapshot = {
      keeper: keeper.name, epoch: currentSessionEpoch(),
      active: row.active, updatedAt: turnRead.updatedAt, retiredOwners,
      currentData: turnRead.stale ? undefined : turnRead.data,
    }
    lastTurn.current = snapshot
  }
  const activeTurn = turnRead ? snapshot?.active ?? null : keeper.active_turn
  const turnOwnerRef = useRef(activeTurn?.owner_key)
  turnOwnerRef.current = activeTurn?.owner_key
  const invalidateTurn = useCallback(() => {
    const read = turnReadRef.current
    const confirmedData = lastTurn.current?.currentData
    setInvalidatedTurnData(confirmedData ?? (read?.kind === 'value' ? read.data : undefined))
    setTurnPreviews((previous) => previous.some((sample) => sample.live)
      ? previous.map((sample) => ({ ...sample, live: false }))
      : previous)
  }, [])
  useLayoutEffect(() => {
    if (turnRead?.kind === 'failed' || turnRead?.kind === 'absent'
      || (turnRead?.kind === 'value' && row?.status !== 'ok')) invalidateTurn()
  }, [turnRead, row, invalidateTurn])
  const hasLoadedEarlierRef = useRef(false)
  const earlierAbortRef = useRef<AbortController | null>(null)
  const earlierGenRef = useRef(0)
  const requestedExecIdsRef = useRef<Set<string>>(new Set())
  const toolFetchControllersRef = useRef<Map<string, AbortController>>(new Map())
  const toolResultCacheRef = useRef<Record<string, ToolResultState>>(toolResultCache)
  toolResultCacheRef.current = toolResultCache
  const expandedCardKeysRef = useRef<Record<string, boolean>>(expandedCardKeys)
  expandedCardKeysRef.current = expandedCardKeys
  const blockPrefsRef = useRef<ChatBlockPrefs>(blockPrefs)
  blockPrefsRef.current = blockPrefs
  const autoOpenedGroupsRef = useRef<Set<string>>(new Set())
  const renderedOpenRef = useRef<Map<string, boolean>>(new Map())
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  // NOTE: Intentionally keep evicted keys in `requestedExecIdsRef` so auto-hydration
  // never thrash-fetches in an infinite loop when >MAX_TOOL_RESULT_CACHE cards stay open.
  // Explicit user clicks ("실행 결과 불러오기") and manual re-toggles pass `force = true`.
  const updateToolResultCache = useCallback((key: string, entry: ToolResultState) => {
    toolResultCacheRef.current = setBoundedToolResultCache(toolResultCacheRef.current, key, entry)
    setToolResultCache((prev) => {
      const next = setBoundedToolResultCache(prev, key, entry)
      toolResultCacheRef.current = next
      return next
    })
  }, [])

  const resetToolResultCache = useCallback(() => {
    toolResultCacheRef.current = {}
    setToolResultCache({})
  }, [])

  const resetExpandUiState = useCallback(() => {
    autoOpenedGroupsRef.current.clear()
    renderedOpenRef.current.clear()
    expandedCardKeysRef.current = {}
    setExpandedCardKeys({})
    setExpandedThinkingKeys({})
    setExpandedPreKeys({})
    setFoldedPreKeys({})
    setTreePreKeys({})
    setRawSourcePreKeys({})
    setCopiedPreKey(null)
    if (copyTimerRef.current) {
      clearTimeout(copyTimerRef.current)
      copyTimerRef.current = null
    }
  }, [])

  const setCardExpanded = useCallback((cardKey: string, open: boolean, executionId?: string) => {
    const trimmedExec = executionId?.trim() || ''
    const execKey = trimmedExec ? `exec:${trimmedExec}` : ''
    const curRef = expandedCardKeysRef.current
    if (curRef[cardKey] !== open || (execKey && curRef[execKey] !== open)) {
      const syncNext: Record<string, boolean> = { ...curRef, [cardKey]: open }
      if (execKey) syncNext[execKey] = open
      expandedCardKeysRef.current = syncNext
    }
    setExpandedCardKeys((prev) => {
      if (prev[cardKey] === open && (!execKey || prev[execKey] === open)) {
        return prev
      }
      const next: Record<string, boolean> = { ...prev, [cardKey]: open }
      if (execKey) next[execKey] = open
      expandedCardKeysRef.current = next
      return next
    })
  }, [])

  const handleCopyPre = useCallback(async (preKey: string, text: string) => {
    const ok = await copyTextToClipboard(text)
    if (!ok || !mountedRef.current) return
    setCopiedPreKey(preKey)
    if (copyTimerRef.current) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      if (mountedRef.current) setCopiedPreKey(null)
    }, 1500)
  }, [])

  const scrollToBottom = useCallback((behavior: ScrollBehavior = 'auto') => {
    const el = chatListRef.current
    if (!el) return
    stickToBottomRef.current = true
    setIsNearBottom(true)
    setUnseenBelowCount(0)
    if (behavior === 'auto' || typeof el.scrollTo !== 'function') {
      el.scrollTop = el.scrollHeight
    } else {
      el.scrollTo({ top: el.scrollHeight, behavior })
    }
  }, [])

  useEffect(() => {
    const feed = chatFeedRef.current
    if (!feed || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => {
      if (stickToBottomRef.current) scrollToBottom()
    })
    observer.observe(feed)
    return () => observer.disconnect()
  }, [scrollToBottom])

  const handleChatScroll = useCallback(() => {
    const el = chatListRef.current
    if (!el) return
    const distanceFromBottom = el.scrollHeight - el.scrollTop - el.clientHeight
    const near = distanceFromBottom <= BOTTOM_STICKY_THRESHOLD_PX
    stickToBottomRef.current = near
    setIsNearBottom(near)
    if (near) setUnseenBelowCount(0)
  }, [])

  const abortAllToolFetches = useCallback(() => {
    for (const ctrl of toolFetchControllersRef.current.values()) {
      ctrl.abort()
    }
    toolFetchControllersRef.current.clear()
  }, [])

  const invalidateEarlierReads = useCallback(() => {
    earlierGenRef.current += 1
    earlierAbortRef.current?.abort()
    earlierAbortRef.current = null
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      invalidateEarlierReads()
      abortAllToolFetches()
      if (copyTimerRef.current) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [abortAllToolFetches, invalidateEarlierReads])

  useEffect(() => {
    const switchedKeeper = activeKeeperRef.current !== keeper.name
    activeKeeperRef.current = keeper.name
    stickToBottomRef.current = true
    forceScrollBottomRef.current = true
    pendingPrependAnchorRef.current = null
    setRenderWindow(INITIAL_RENDER_WINDOW)
    setIsNearBottom(true)
    setUnseenBelowCount(0)
    hasLoadedEarlierRef.current = false
    invalidateEarlierReads()
    abortAllToolFetches()
    requestedExecIdsRef.current.clear()
    resetToolResultCache()
    resetExpandUiState()
    setWaitingInventory(null)
    setTurnPreviews([])
    setInvalidatedTurnData(undefined)
    if (switchedKeeper) {
      setMessagesState({ keeperName: keeper.name, entries: [] })
      setHasMore(false)
      setNextCursor(null)
      setQueueRead(null)
    }
  }, [keeper.name, abortAllToolFetches, invalidateEarlierReads, resetToolResultCache, resetExpandUiState])

  useEffect(() => {
    let lastEpoch = currentSessionEpoch()
    return sessionEpoch.subscribe((ep) => {
      if (ep !== lastEpoch) {
        lastEpoch = ep
        hasLoadedEarlierRef.current = false
        invalidateEarlierReads()
        streamAbortRef.current?.abort('session_epoch_changed')
        btwAbortRef.current?.abort('session_epoch_changed')
        abortAllToolFetches()
        requestedExecIdsRef.current.clear()
        resetToolResultCache()
        resetExpandUiState()
      }
    })
  }, [abortAllToolFetches, invalidateEarlierReads, resetToolResultCache, resetExpandUiState])

  useEffect(() => {
    if (!canReadPrivateContent) {
      abortAllToolFetches()
      requestedExecIdsRef.current.clear()
      resetToolResultCache()
    }
  }, [canReadPrivateContent, abortAllToolFetches, resetToolResultCache])

  const requestToolResult = useCallback(async (executionId: string, request: 'automatic' | 'explicit' | 'settled' = 'automatic') => {
    const force = request !== 'automatic'
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) return
    const trimmed = executionId.trim()
    if (!trimmed) return
    if (!force && (requestedExecIdsRef.current.has(trimmed) || toolFetchControllersRef.current.has(trimmed))) {
      return
    }
    if (force) {
      toolFetchControllersRef.current.get(trimmed)?.abort()
      toolFetchControllersRef.current.delete(trimmed)
    }
    requestedExecIdsRef.current.add(trimmed)
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    const ctrl = new AbortController()
    toolFetchControllersRef.current.set(trimmed, ctrl)
    const isCurrent = () =>
      mountedRef.current
      && activeKeeperRef.current === targetKeeper
      && isEpochCurrent(startEpoch)
      && canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
      && toolFetchControllersRef.current.get(trimmed) === ctrl
      && !ctrl.signal.aborted
    updateToolResultCache(trimmed, { status: 'loading' })
    try {
      // Keep the settled read separate from the otherwise identical in-flight
      // preview a second pane may still be awaiting.
      const res = await fetchKeeperToolResultApi(targetKeeper, trimmed, TOOL_RESULT_PAGE_BYTES, ctrl.signal,
        request === 'settled' ? { offset: 0 } : undefined)
      if (!isCurrent()) {
        if (toolFetchControllersRef.current.get(trimmed) === ctrl) {
          requestedExecIdsRef.current.delete(trimmed)
        }
        return
      }
      if (!res.ok) {
        requestedExecIdsRef.current.delete(trimmed)
        if (res.error.kind === 'epoch_stale' || res.error.kind === 'aborted') return
        updateToolResultCache(trimmed, applyToolResultError(undefined, res.error))
        return
      }
      const payload = res.value
      if (payload.state === 'pending') {
        requestedExecIdsRef.current.delete(trimmed)
      }
      const recorded = applyToolResultPage(undefined, payload)
      // The operator route holds the artifact a stored reference names. The
      // recorded page and the artifact's first page reach the card together,
      // so the marker does not flash before the original replaces it.
      const next = canAccessAdmin(authSession.peek())
        ? await readStoredOriginal({
          read: fetchKeeperToolResultApi,
          keeperName: targetKeeper, executionId: trimmed, recorded, signal: ctrl.signal,
        })
        : recorded
      if (!isCurrent()) {
        if (toolFetchControllersRef.current.get(trimmed) === ctrl) {
          requestedExecIdsRef.current.delete(trimmed)
        }
        return
      }
      updateToolResultCache(trimmed, next)
    } finally {
      if (toolFetchControllersRef.current.get(trimmed) === ctrl) {
        toolFetchControllersRef.current.delete(trimmed)
      }
    }
  }, [keeper.name, ownershipKey, updateToolResultCache])

  const loadMoreToolResult = useCallback(async (executionId: string, maxPages: number) => {
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) return
    const trimmed = executionId.trim()
    if (!trimmed) return
    if (toolFetchControllersRef.current.has(trimmed)) return
    const current = toolResultCacheRef.current[trimmed]
    if (!current || current.status !== 'loaded' || current.eof || current.isBinary) return
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    const ctrl = new AbortController()
    toolFetchControllersRef.current.set(trimmed, ctrl)
    const isCurrent = () =>
      mountedRef.current
      && activeKeeperRef.current === targetKeeper
      && isEpochCurrent(startEpoch)
      && canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
      && toolFetchControllersRef.current.get(trimmed) === ctrl
      && !ctrl.signal.aborted
    try {
      await fetchToolResultContinuation({
        keeperName: targetKeeper,
        executionId: trimmed,
        initialState: current,
        maxPages,
        signal: ctrl.signal,
        isCurrent,
        onUpdate: (next) => {
          if (isCurrent()) updateToolResultCache(trimmed, next)
        },
      })
    } finally {
      if (toolFetchControllersRef.current.get(trimmed) === ctrl) {
        toolFetchControllersRef.current.delete(trimmed)
      }
    }
  }, [keeper.name, ownershipKey, updateToolResultCache])

  useEffect(() => {
    setControlToken(keeper.chat_control_token)
  }, [keeper.chat_control_token])

  const updateEntryById = useCallback((
    entryId: string,
    updater: (cur: ChatTranscriptEntry) => ChatTranscriptEntry,
  ) => {
    const ownerKeeper = keeper.name
    setMessagesState((prev) => {
      if (prev.keeperName !== ownerKeeper) return prev
      const idx = prev.entries.findIndex((m) => m.id === entryId)
      if (idx < 0) return prev
      const cur = prev.entries[idx]!
      const next = updater(cur)
      if (next === cur) return prev
      const nextEntries = prev.entries.slice()
      nextEntries[idx] = next
      return {
        keeperName: prev.keeperName,
        entries: nextEntries,
      }
    })
  }, [keeper.name])

  const updateAssistantEntry = updateEntryById

  const recordLocalOwnedOp = useCallback((id: string) => {
    addBoundedOpId(localOwnedOpIdsRef.current, id, MAX_LOCAL_OWNED_OPS)
  }, [])

  const shadowObserverStreamsForExecution = useCallback((
    executionId: string,
    exceptOperationId?: string,
  ) => {
    const ownerKeeper = keeper.name
    const removedAssistantIds: string[] = []
    for (const stream of observerStreamsRef.current.values()) {
      if (stream.operationId === exceptOperationId || stream.shadowed) continue
      if (stream.operationId === executionId || stream.executionId === executionId) {
        stream.shadowed = true
        stream.terminal = true
        stream.cancelPendingDeltas?.()
        if (stream.entryCreated) removedAssistantIds.push(stream.assistantId)
      }
    }
    if (removedAssistantIds.length > 0) {
      const removedSet = new Set(removedAssistantIds)
      setMessagesState((prev) => {
        if (prev.keeperName !== ownerKeeper) return prev
        if (!prev.entries.some((m) => removedSet.has(m.id))) return prev
        return {
          keeperName: prev.keeperName,
          entries: prev.entries.filter((m) => !removedSet.has(m.id)),
        }
      })
    }
  }, [keeper.name])

  const createAssistantStreamCallbacks = useCallback((opts: {
    readonly assistantId: string
    readonly userId: string
    readonly initialAcceptedByServer: boolean
    readonly updateAssistant: (
      updater: (cur: ChatTranscriptEntry) => ChatTranscriptEntry,
      initialDelivery?: ChatDeliveryState,
    ) => void
    readonly updateExistingAssistant: (
      updater: (cur: ChatTranscriptEntry) => ChatTranscriptEntry,
    ) => void
    readonly onBatchBound?: (memberId: string, executionId: string) => void
    readonly onServerAccepted?: () => void
  }): {
    readonly callbacks: StreamKeeperChatCallbacks
    readonly flushAndCancel: () => void
    readonly cancelPending: () => void
  } => {
    const { assistantId, userId, updateAssistant, updateExistingAssistant } = opts
    let acceptedByServer = opts.initialAcceptedByServer
    let userMarkedDelivered = false
    const thinkingByBlock = new Map<string, string>()
    let liveTools: readonly ChatToolBlock[] = []
    let pendingTextDelta = ''
    let pendingThinkingDirty = false
    let deltaRafId: number | null = null
    let disposed = false
    const promoteStreaming = (cur: ChatDeliveryState | undefined): ChatDeliveryState =>
      cur === 'Failed' || cur === 'Delivered' || cur === 'Cut_recovered' || cur === 'Confirming_delivery'
        ? cur
        : 'Streaming'
    const cancelDeltaRaf = () => {
      if (deltaRafId !== null && typeof cancelAnimationFrame === 'function') {
        cancelAnimationFrame(deltaRafId)
      }
      deltaRafId = null
    }
    const flushPendingDeltas = () => {
      cancelDeltaRaf()
      if (disposed || (pendingTextDelta === '' && !pendingThinkingDirty)) return
      const textChunk = pendingTextDelta
      const thinkingDirty = pendingThinkingDirty
      pendingTextDelta = ''
      pendingThinkingDirty = false
      const combinedThinking = thinkingDirty ? joinThinkingMap(thinkingByBlock) : undefined
      updateAssistant((m) => {
        if (m.deliveryState === 'Cut_recovered' || m.deliveryState === 'Confirming_delivery') {
          return m
        }
        return {
          ...m,
          content: textChunk ? m.content + textChunk : m.content,
          providerRetry: textChunk ? undefined : m.providerRetry,
          thinking: thinkingDirty ? combinedThinking : m.thinking,
          deliveryState: promoteStreaming(m.deliveryState),
        }
      }, 'Streaming')
    }
    const flushAndCancel = () => {
      flushPendingDeltas()
      disposed = true
    }
    const cancelPending = () => {
      disposed = true
      cancelDeltaRaf()
      pendingTextDelta = ''
      pendingThinkingDirty = false
    }
    const scheduleDeltaFlush = () => {
      if (disposed) return
      if (typeof requestAnimationFrame !== 'function') {
        flushPendingDeltas()
        return
      }
      if (deltaRafId !== null) return
      deltaRafId = requestAnimationFrame(() => {
        deltaRafId = null
        flushPendingDeltas()
      })
    }
    const markUserDelivered = () => {
      acceptedByServer = true
      opts.onServerAccepted?.()
      if (userMarkedDelivered) return
      userMarkedDelivered = true
      updateEntryById(userId, (m) =>
        m.deliveryState === 'Delivered' ? m : { ...m, deliveryState: 'Delivered' },
      )
    }

    // TOOL_RESULT_READY can precede the enclosing turn record. A continuation
    // checkpoint and RUN_FINISHED both follow it. Only inspect this stream.
    const streamEpoch = currentSessionEpoch()
    const loadCompletedConnectors = () => {
      if (disposed || !isEpochCurrent(streamEpoch) || blockPrefsRef.current.tools === 'hidden') return
      const expanded = expandedCardKeysRef.current
      if (expanded[`turn-tools:${assistantId}`] === false) return
      liveTools.forEach((tool, index) => {
        const id = tool.executionId
        if (!id || toolStatusMeta(tool.status).tone === 'bad') return
        const key = `${assistantId}:tool:${tool.streamKey ?? index}`
        const explicit = expanded[key] ?? expanded[`exec:${id}`]
        if (explicit === false) return
        const prior = toolResultCacheRef.current[id]
        if (prior && prior.status !== 'pending' && prior.status !== 'loading') return
        // READY can precede the enclosing turn and carries no image hint.
        // Finish only reads already requested for an open, unknown tool.
        const opened = explicit ?? (blockPrefsRef.current.tools === 'full')
        const native = canAccessAdmin(authSession.peek())
          && (mayHaveToolImages(tool.result) || (opened && prior && !tool.result))
        const requested = (explicit === true || (opened && !!prior)) && readOnOpen(tool)
        if (requested || native || (!tool.result && connectorTemplate(tool.name))) {
          void requestToolResult(id, 'settled')
        }
      })
    }

    const callbacks: StreamKeeperChatCallbacks = {
      onBatchBound: opts.onBatchBound,
      onAccepted: (info) => {
        acceptedByServer = true
        userMarkedDelivered = info.state !== 'Queued'
        opts.onServerAccepted?.()
        if (info.controlToken) setControlToken(info.controlToken)
        const accepted = acceptedReplyState(info.state)
        const interruptProblem = info.interruptProblem
        updateEntryById(userId, (m) => ({
          ...m,
          deliveryState: info.state === 'Queued' ? 'Queued' : 'Delivered',
        }))
        updateExistingAssistant((m) => ({
          ...m,
          deliveryState: accepted.delivery,
          errorDetail: accepted.detail ?? m.errorDetail,
          streamNotices: interruptProblem === null
            ? m.streamNotices
            : appendStreamNotice(m.streamNotices, { kind: 'interrupt', text: interruptProblem }),
        }))
      },
      onTurnStarted: () => {
        markUserDelivered()
        updateAssistant((m) => ({ ...m, deliveryState: 'Pending_processing' }), 'Pending_processing')
      },
      onAttemptStarted: (attempt) => {
        markUserDelivered()
        if (deltaRafId !== null && typeof cancelAnimationFrame === 'function') {
          cancelAnimationFrame(deltaRafId)
        }
        deltaRafId = null
        pendingTextDelta = ''
        pendingThinkingDirty = false
        thinkingByBlock.clear()
        liveTools = []
        updateAssistant((m) => ({
          ...m,
          content: '',
          thinking: undefined,
          toolCalls: undefined,
          attachments: undefined,
          retainedImages: undefined,
          providerRetry: undefined,
          runtimeAttempt: attempt ?? m.runtimeAttempt,
          deliveryState: 'Streaming',
        }), 'Streaming')
      },
      onProviderRetry: (retry) => {
        const projected = chatProviderRetry(retry)
        updateAssistant((m) => (m.content === ''
          ? { ...m, providerRetry: projected, deliveryState: promoteStreaming(m.deliveryState) }
          : m), 'Streaming')
      },
      onStreamProtocolError: ({ message, quarantinedStreamKey }) => {
        if (quarantinedStreamKey !== undefined) {
          liveTools = liveTools.map((tc) => (tc.streamKey === quarantinedStreamKey
            ? { ...tc, status: 'error' }
            : tc))
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: quarantinedStreamKey === undefined ? m.toolCalls : snapshotTools,
          streamNotices: appendStreamNotice(m.streamNotices, { kind: 'protocol_error', text: message }),
        }), 'Streaming')
      },
      onContinuationCheckpoint: (message) => {
        loadCompletedConnectors()
        updateAssistant((m) => ({
          ...m,
          streamNotices: appendStreamNotice(m.streamNotices, {
            kind: 'checkpoint',
            text: message ?? '턴이 체크포인트에서 멈췄고 이어서 진행합니다.',
          }),
        }), 'Streaming')
      },
      onModelActivity: () => {
        markUserDelivered()
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
        }), 'Streaming')
      },
      onTextDelta: (delta) => {
        markUserDelivered()
        pendingTextDelta += delta
        scheduleDeltaFlush()
      },
      onThinkingDelta: (delta, blockKey = '0:0:0') => {
        markUserDelivered()
        thinkingByBlock.set(blockKey, (thinkingByBlock.get(blockKey) ?? '') + delta)
        pendingThinkingDirty = true
        scheduleDeltaFlush()
      },
      onAttachment: (event) => {
        markUserDelivered()
        if (event.role === 'user') {
          updateEntryById(userId, (m) => ({
            ...m,
            attachments: dedupeAttachments([...(m.attachments ?? []), event.attachment]),
          }))
          return
        }
        if (event.toolCallId) {
          liveTools = upsertStreamToolCall(
            liveTools,
            { toolCallId: event.toolCallId },
            (cur) => ({
              ...cur,
              attachments: dedupeAttachments([...(cur.attachments ?? []), event.attachment]),
            }),
          )
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          attachments: dedupeAttachments([...(m.attachments ?? []), event.attachment]),
          toolCalls: event.toolCallId && snapshotTools.length > 0 ? snapshotTools : m.toolCalls,
          deliveryState: promoteStreaming(m.deliveryState),
        }), 'Streaming')
      },
      onRetainedImages: (retainedImages) => {
        if (retainedImages.length > 0) markUserDelivered()
        updateAssistant((m) => ({
          ...m,
          retainedImages,
          deliveryState: retainedImages.length > 0 ? promoteStreaming(m.deliveryState) : m.deliveryState,
        }), 'Streaming')
      },
      onThinkingSnapshot: (snapshot, blockKey = '0:0:0') => {
        markUserDelivered()
        thinkingByBlock.set(blockKey, snapshot)
        pendingThinkingDirty = false
        flushPendingDeltas()
        const combined = joinThinkingMap(thinkingByBlock)
        updateAssistant((m) => ({
          ...m,
          thinking: combined,
          deliveryState: promoteStreaming(m.deliveryState),
        }), 'Streaming')
      },
      onToolStart: (toolName, toolCallId, streamKey) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            id: toolCallId ?? cur.id,
            streamKey: cur.streamKey ?? streamKey,
            name: toolName || cur.name,
            status: 'running',
          }),
          () => ({
            id: toolCallId,
            streamKey,
            name: toolName,
            status: 'running',
          }),
        )
        if (liveTools.length > 1) {
          autoOpenedGroupsRef.current.add(`turn-tools:${assistantId}`)
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolAdmitted: (toolName, toolCallId, streamKey) => {
        const prevIdx = findToolCallIndex(liveTools, { toolCallId, streamKey })
        const prevStreamKey = prevIdx >= 0 ? liveTools[prevIdx]!.streamKey : undefined
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            id: toolCallId ?? cur.id,
            streamKey: cur.streamKey ?? streamKey,
            name: toolName,
          }),
        )
        if (prevIdx >= 0 && !prevStreamKey && streamKey) {
          const oldKey = `${assistantId}:tool:${prevIdx}`
          const newKey = `${assistantId}:tool:${streamKey}`
          const prevOpen = expandedCardKeysRef.current[oldKey]
          if (prevOpen !== undefined) {
            setCardExpanded(newKey, prevOpen)
          }
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolArgsDelta: (toolCallId, delta, streamKey) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({ ...cur, args: (cur.args ?? '') + delta }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolArgsSnapshot: (toolCallId, snapshot, streamKey) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({ ...cur, args: snapshot }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolEnd: (toolCallId, streamKey) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            status: cur.status === 'running' ? 'awaiting_result' : cur.status,
          }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolResultReady: ({ executionId, toolCallId, streamKey, isError }) => {
        const readyStatus = isError === true
          ? 'error'
          : isError === false
            ? 'completed'
            : 'result_ready'
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            executionId,
            status: cur.status === 'error' ? 'error' : readyStatus,
          }),
          () => ({
            id: toolCallId,
            streamKey,
            executionId,
            name: 'tool',
            status: readyStatus,
          }),
        )
        const matchedIdx = findToolCallIndex(liveTools, { toolCallId, streamKey })
        const slotIdx = matchedIdx >= 0 ? matchedIdx : Math.max(0, liveTools.length - 1)
        const matchedBlock = liveTools[slotIdx]
        const cardKey = `${assistantId}:tool:${matchedBlock?.streamKey ?? slotIdx}`
        const explicitOpen = expandedCardKeysRef.current[cardKey]
        const isCardOpen = explicitOpen ?? blockPrefsRef.current.tools === 'full'
        if (explicitOpen !== undefined) {
          setCardExpanded(cardKey, explicitOpen, executionId)
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools,
        }), 'Streaming')
        if (
          canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
          && blockPrefsRef.current.tools !== 'hidden'
          && expandedCardKeysRef.current[`turn-tools:${assistantId}`] !== false
          && isCardOpen
          && (!matchedBlock?.result || (explicitOpen === true && readOnOpen(matchedBlock)))
        ) {
          void requestToolResult(executionId)
        }
      },
      onToolResult: (toolCallId, content, streamKey) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({ ...cur, result: content, status: cur.status === 'error' ? 'error' : 'completed' }),
          () => ({
            id: toolCallId || undefined,
            streamKey,
            name: 'tool',
            result: content,
            status: 'completed',
          }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onNativeToolProgress: ({ toolName, toolCallId, streamKey, progressLabel }) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            name: toolName ?? cur.name,
            progressLabel,
          }),
          () => ({
            id: toolCallId,
            streamKey,
            name: toolName ?? 'native_tool',
            status: 'running',
            progressLabel,
          }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onNativeToolEnd: ({ toolName, toolCallId, streamKey, status, summary }) => {
        liveTools = upsertStreamToolCall(
          liveTools,
          { toolCallId, streamKey },
          (cur) => ({
            ...cur,
            name: toolName ?? cur.name,
            status,
            progressLabel: summary ?? cur.progressLabel,
          }),
          () => ({
            id: toolCallId,
            streamKey,
            name: toolName ?? 'native_tool',
            status,
            progressLabel: summary,
          }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolApprovalRequested: ({ toolCallId, toolName, args, question, because }) => {
        const label = question ?? because ?? '운영자 승인 대기 중'
        const trimmedId = toolCallId.trim()
        const matchRef = trimmedId
          ? { toolCallId: trimmedId }
          : { streamKey: `approval:${randomUuid()}` }
        liveTools = upsertStreamToolCall(
          liveTools,
          matchRef,
          (cur) => ({
            ...cur,
            name: toolName || cur.name,
            args: args ?? cur.args,
            status: 'awaiting_approval',
            progressLabel: label,
          }),
          () => ({
            id: trimmedId || undefined,
            streamKey: matchRef.streamKey,
            name: toolName,
            args,
            status: 'awaiting_approval',
            progressLabel: label,
          }),
        )
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          deliveryState: promoteStreaming(m.deliveryState),
          toolCalls: snapshotTools,
        }), 'Streaming')
      },
      onToolApprovalSettled: ({ toolCallId, toolName, outcome: approvalOutcome }) => {
        const normalizedOutcome = approvalOutcome.trim().toLowerCase()
        const approved =
          normalizedOutcome === 'approve' || normalizedOutcome === 'remembered_approve'
        const trimmedId = toolCallId.trim()
        if (trimmedId) {
          liveTools = upsertStreamToolCall(
            liveTools,
            { toolCallId: trimmedId },
            (cur) => ({
              ...cur,
              status: approved ? 'running' : 'error',
              progressLabel: approvalOutcome,
            }),
          )
        } else {
          const list = [...liveTools]
          let targetIdx = -1
          for (let i = list.length - 1; i >= 0; i -= 1) {
            const cur = list[i]!
            if (cur.status !== 'awaiting_approval') continue
            if (!toolName || cur.name === toolName) {
              targetIdx = i
              break
            }
            if (targetIdx < 0) targetIdx = i
          }
          if (targetIdx >= 0) {
            list[targetIdx] = {
              ...list[targetIdx]!,
              status: approved ? 'running' : 'error',
              progressLabel: approvalOutcome,
            }
            liveTools = list
          }
        }
        const snapshotTools = liveTools
        updateAssistant((m) => ({
          ...m,
          toolCalls: snapshotTools.length > 0 ? snapshotTools : m.toolCalls,
        }), 'Streaming')
      },
      onReplyDetails: (reply, turnRef, turnOutcome) => {
        markUserDelivered()
        flushPendingDeltas()
        // Terminal_effect_settled (wire label "external_effect_completed") and
        // No_visible_reply ("no_visible_reply") never persist an assistant text
        // row; do not copy discarded diagnostic prose into the live bubble.
        const discardsProse =
          turnOutcome === 'external_effect_completed' || turnOutcome === 'no_visible_reply'
        updateAssistant((m) => ({
          ...m,
          content: discardsProse ? m.content : (reply || m.content),
          turnRef: turnRef ?? m.turnRef,
        }), 'Streaming')
      },
      onError: (msg) => {
        flushPendingDeltas()
        const settleOnError = (tc: ChatToolBlock): ChatToolBlock =>
          tc.status === 'running' || tc.status === 'awaiting_result' || tc.status === 'awaiting_approval'
            ? { ...tc, status: 'error' }
            : tc
        liveTools = liveTools.map(settleOnError)
        const snapshotTools = liveTools.length > 0 ? liveTools : undefined
        updateEntryById(userId, (m) => ({
          ...m,
          deliveryState: acceptedByServer ? 'Delivered' : 'Failed',
        }))
        updateAssistant((m) => ({
          ...m,
          deliveryState: 'Failed',
          errorDetail: msg,
          toolCalls: snapshotTools ?? m.toolCalls?.map(settleOnError),
        }), 'Failed')
      },
      onCancelled: () => {
        // Cancelled while queued: before any turn, or a continuation put back
        // in the queue after its turns ran. Those turns' tools settle as at
        // a finished run's end. The row reads the same as a response that
        // opened on a Cancelled operation.
        markUserDelivered()
        flushPendingDeltas()
        liveTools = liveTools.map(settleToolAtRunEnd)
        const snapshotTools = liveTools.length > 0 ? liveTools : undefined
        const cancelled = acceptedReplyState('Cancelled')
        updateAssistant((m) => ({
          ...m,
          deliveryState: cancelled.delivery,
          errorDetail: cancelled.detail ?? m.errorDetail,
          toolCalls: snapshotTools ?? m.toolCalls?.map(settleToolAtRunEnd),
        }), cancelled.delivery)
      },
      onFinished: () => {
        markUserDelivered()
        flushPendingDeltas()
        liveTools = liveTools.map(settleToolAtRunEnd)
        loadCompletedConnectors()
        const snapshotTools = liveTools.length > 0 ? liveTools : undefined
        updateExistingAssistant((m) => ({
          ...m,
          deliveryState: m.deliveryState === 'Failed' ? 'Failed' : 'Delivered',
          toolCalls: snapshotTools ?? m.toolCalls?.map(settleToolAtRunEnd),
        }))
      },
    }
    return { callbacks, flushAndCancel, cancelPending }
  }, [updateEntryById, setCardExpanded, requestToolResult])

  useEffect(() => {
    let stopped = false
    let drainScheduled = false
    let historyReadSeq = 0
    const pending = new Set<ChatRead>()
    const running = new Map<ChatRead, AbortController>()
    observerStreamsRef.current.clear()
    localOwnedOpIdsRef.current.clear()

    const abortReads = () => {
      for (const controller of running.values()) controller.abort()
      running.clear()
      pending.clear()
    }

    const refresh = (...reads: ChatRead[]) => {
      if (stopped) return
      for (const read of reads) pending.add(read)
      if (reads.includes('queue')) {
        const epoch = currentSessionEpoch()
        setQueueRead((previous) => {
          const sameScope = previous?.keeperName === keeper.name && previous.epoch === epoch
          if (sameScope && previous.kind === 'ready') {
            return { ...previous, refreshing: true }
          }
          if (sameScope && previous.kind === 'error') {
            return { ...previous, retrying: true }
          }
          return {
            keeperName: keeper.name,
            epoch,
            kind: 'loading',
            operations: sameScope ? previous.operations : [],
          }
        })
      }
      if (drainScheduled) return
      drainScheduled = true
      queueMicrotask(() => {
        drainScheduled = false
        if (stopped) return
        for (const read of pending) {
          if (running.has(read)) continue
          pending.delete(read)
          const controller = new AbortController()
          running.set(read, controller)
          const signal = controller.signal
          const epoch = currentSessionEpoch()
          const current = () => !signal.aborted
            && activeKeeperRef.current === keeper.name && isEpochCurrent(epoch)
          void readChat(read, signal, epoch, current).finally(() => {
            if (!current()) return
            running.delete(read)
            if (pending.has(read)) refresh()
          })
        }
      })
    }

    const readChat = async (read: ChatRead, signal: AbortSignal, epoch: number, current: () => boolean) => {
      switch (read) {
        case 'history': {
          const readStartedAtSeq = ++historyReadSeq
          const broadcasts = blockPrefsRef.current.broadcast
          const result = await fetchKeeperChatHistoryPageApi(keeper.name, undefined, 40, signal, broadcasts)
          if (!current()) return
          // A broadcast toggle during this read queued a read in the new mode.
          if (broadcasts !== blockPrefsRef.current.broadcast) return
          setLoadingHistory(false)
          setHistoryError(result.ok ? null : result.error.message)
          if (result.ok) {
            // With broadcasts hidden, an empty page that has more rows only
            // means its rows were all broadcasts; the transcript is not empty.
            const authoritativeEmpty = result.value.messages.length === 0 && !result.value.hasMore
            const headOmitted = result.value.omittedBroadcasts
            setOmittedBroadcasts((previous) => ({
              keeperName: keeper.name,
              head: headOmitted,
              earlier: previous.keeperName === keeper.name && !authoritativeEmpty ? previous.earlier : 0,
            }))
            if (authoritativeEmpty) {
              invalidateEarlierReads()
              hasLoadedEarlierRef.current = false
            }
            for (const [id, candidate] of pendingStreamSubmissions) {
              const executionId = candidate.assistant.replyOperationId
              if (candidate.keeperName === keeper.name
                && (hasSettledOperation(result.value.messages, id)
                  || (executionId && hasSettledOperation(result.value.messages, executionId)))) {
                pendingStreamSubmissions.delete(id)
              }
            }
            const reconciledObserverOpIds = new Set<string>()
            for (const candidate of observerStreamsRef.current.values()) {
              if (
                candidate.terminal
                && candidate.completedAtHistorySeq !== null
                && readStartedAtSeq > candidate.completedAtHistorySeq
              ) {
                reconciledObserverOpIds.add(candidate.operationId)
              }
            }
            // An empty page that is not authoritative holds no rows to merge;
            // merging it would drop the rows already loaded.
            if (result.value.messages.length > 0 || authoritativeEmpty) {
              setMessagesState((previous) => ({
                keeperName: keeper.name,
                entries: mergeLatestHistoryPage(
                  previous.keeperName === keeper.name ? previous.entries : [],
                  result.value.messages,
                  sendingOperationRef.current,
                  reconciledObserverOpIds.size > 0 ? reconciledObserverOpIds : undefined,
                ),
              }))
            }
            if (authoritativeEmpty || !hasLoadedEarlierRef.current) {
              setHasMore(authoritativeEmpty ? false : result.value.hasMore)
              setNextCursor(authoritativeEmpty ? null : result.value.nextCursor)
            }
          }
          return
        }
        case 'queue': {
          const result = await fetchQueuedChatOperations(keeper.name, signal)
          if (!current()) return
          const anotherReadPending = pending.has('queue')
          if (result.ok) {
            setQueueRead({
              keeperName: keeper.name,
              epoch,
              kind: 'ready',
              refreshing: anotherReadPending,
              operations: result.value,
            })
          } else {
            const { kind, message } = result.error
            const clear = kind === 'unauthorized' || kind === 'forbidden' || kind === 'epoch_stale'
            setQueueRead((previous) => {
              const sameScope = !clear && previous?.keeperName === keeper.name && previous.epoch === epoch
              const operations = sameScope ? previous.operations : []
              const scope = { keeperName: keeper.name, epoch, operations }
              if (anotherReadPending) {
                return sameScope && previous.kind === 'ready'
                  ? { ...scope, kind: 'ready', refreshing: true }
                  : { ...scope, kind: 'loading' }
              }
              return { ...scope, kind: 'error', message }
            })
          }
          return
        }
        case 'delivery': {
          const submissions = [...pendingStreamSubmissions].filter(([id, candidate]) =>
            candidate.keeperName === keeper.name
            && !candidate.inFlight
            && sendingOperationRef.current?.operationId !== id)
          await Promise.all(submissions.map(async ([operationId, candidate]) => {
            const recovered = await recoverCutReplyFromJournal(keeper.name, operationId, {
              signal, statusFirst: true, ownership: keeper.ownership,
            })
            if (!current() || pendingStreamSubmissions.get(operationId) !== candidate) return
            if (!recovered.ok && (recovered.error.kind === 'epoch_stale' || recovered.error.kind === 'aborted')) {
              return
            }
            const queue = recovered.ok ? null : await fetchQueuedChatOperations(keeper.name, signal)
            if (!current() || pendingStreamSubmissions.get(operationId) !== candidate) return
            const queued = queue?.ok ? queue.value.find((entry) => entry.operationId === operationId) : undefined
            const state = recovered.ok ? recovered.value.state : candidate.state ?? (queued ? 'Queued' : undefined)
            const observation = state === undefined ? null : acceptedReplyState(state)
            const terminal = state !== undefined && state !== 'Queued' && state !== 'Running'
            const replyRecovered = candidate.assistant.deliveryState === 'Cut_recovered'
              || (recovered.ok && recovered.value.finished)
            const uncertain = '수락 여부 확인 중 — 같은 요청의 상태를 다시 확인합니다.'
            const user: ChatTranscriptEntry = {
              ...candidate.user,
              deliveryState: state === undefined ? 'Confirming_delivery' : state === 'Queued' ? 'Queued' : 'Delivered',
              errorDetail: observation ? undefined : uncertain,
            }
            const assistant: ChatTranscriptEntry = {
              ...candidate.assistant,
              content: (recovered.ok ? recovered.value.text : '') || candidate.assistant.content,
              replyOperationId: (recovered.ok ? recovered.value.executionId : null) ?? candidate.assistant.replyOperationId,
              turnRef: (recovered.ok ? recovered.value.turnRef : null) ?? candidate.assistant.turnRef,
              deliveryState: state === 'Succeeded' && replyRecovered
                ? 'Cut_recovered' : observation?.delivery ?? 'Confirming_delivery',
              cutStream: !terminal || (state === 'Succeeded' && !replyRecovered),
              errorDetail: (recovered.ok ? recovered.value.failureDetail : null) ?? observation?.detail
                ?? (observation ? undefined : uncertain),
            }
            const projected: PendingStreamSubmission = {
              keeperName: keeper.name,
              user,
              assistant,
              state,
              inFlight: false,
            }
            pendingStreamSubmissions.set(operationId, projected)
            if (terminal) refresh('history', 'queue', 'waiting')
            setMessagesState((previous) => {
              if (previous.keeperName !== keeper.name) return previous
              const entries = previous.entries.map((entry) => entry.id === user.id
                ? { ...entry, deliveryState: user.deliveryState, errorDetail: user.errorDetail }
                : entry.id === assistant.id
                  ? { ...entry, ...assistant, content: assistant.content || entry.content,
                    turnRef: assistant.turnRef ?? entry.turnRef, toolCalls: entry.toolCalls }
                  : entry)
              return { keeperName: keeper.name, entries: projectPendingSubmission(entries, operationId, projected) }
            })
          }))
          return
        }
        case 'waiting': {
          const result = await fetchKeeperWaitingInventoryApi(keeper.name, signal)
          if (current() && result.ok) setWaitingInventory(result.value)
          return
        }
      }
    }

    const recover = () => {
      // The preceding connection's reads cannot settle this observation.
      abortReads()
      invalidateEarlierReads()
      invalidateTurn()
      refresh('history', 'queue', 'waiting', 'delivery')
      setAutonomousGen((n) => n + 1)
    }

    refreshChatRef.current = refresh
    retryQueueRef.current = () => {
      running.get('queue')?.abort()
      running.delete('queue')
      refresh('queue')
    }
    const isOwnedLocally = (id: string): boolean => {
      if (localOwnedOpIdsRef.current.has(id)) return true
      const active = sendingOperationRef.current
      return sendingRef.current && active !== null
        && (active.operationId === id || active.executionId === id)
    }

    const hasOtherStreamForExecution = (executionId: string, exceptOpId: string): boolean => {
      for (const candidate of observerStreamsRef.current.values()) {
        if (candidate.operationId === exceptOpId || candidate.shadowed) continue
        if (candidate.operationId === executionId || candidate.executionId === executionId) {
          return true
        }
      }
      return false
    }

    const handleObserverOperationEvent = (
      event: Extract<KeeperObserverChatSignal, { readonly kind: 'chat_operation_event' }>,
    ) => {
      if (stopped || activeKeeperRef.current !== keeper.name) return
      const { operationId, position, agUiEvent } = event
      const pendingSubmission = pendingStreamSubmissions.get(operationId)
      if (pendingSubmission) {
        if (!pendingSubmission.inFlight
          && (agUiEvent.type === 'RUN_STARTED' || agUiEvent.type === 'RUN_FINISHED' || agUiEvent.type === 'RUN_ERROR')) {
          refresh('delivery')
        }
        return
      }
      if (isOwnedLocally(operationId)) return

      const streams = observerStreamsRef.current
      let stream = streams.get(operationId)
      if (stream) {
        if (stream.shadowed || stream.terminal) return
        if (position !== null && !recordObserverPosition(stream, position)) return
      } else {
        const currentEntries =
          messagesStateRef.current.keeperName === keeper.name
            ? messagesStateRef.current.entries
            : []
        if (isOperationSettledInEntries(currentEntries, operationId)) return

        const agType = nonBlankStr(agUiEvent.type)
        const agCustomName = agType === 'CUSTOM' ? nonBlankStr(agUiEvent.name) : null
        const agCustomVal = agType === 'CUSTOM' && isRecordLike(agUiEvent.value) ? agUiEvent.value : null
        // The observer never gets a response head (RUN_STARTED): a lone run
        // end is how it learns that an operation it did not follow settled.
        const isLoneTerminalFinish = agType === 'RUN_FINISHED'

        if (isLoneTerminalFinish) {
          const settledMarker: ObserverOperationStream = {
            operationId,
            executionId: operationId,
            assistantId: `obs-asst-${operationId}`,
            dispatcher: null,
            cancelPendingDeltas: null,
            seenPositions: new Map<string, ChatFramePosition>(),
            evictedWatermark: null,
            entryCreated: false,
            terminal: true,
            completedAtHistorySeq: historyReadSeq,
            shadowed: false,
          }
          if (position !== null) recordObserverPosition(settledMarker, position)
          setBoundedObserverStream(streams, operationId, settledMarker)
          refresh('history', 'queue', 'waiting')
          return
        }

        if (agCustomName === 'masc.KEEPER_CHAT_BATCH_BOUND' && agCustomVal) {
          const boundExecId = nonBlankStr(agCustomVal.execution_id)
          if (
            boundExecId
            && (isOwnedLocally(boundExecId)
              || hasOtherStreamForExecution(boundExecId, operationId)
              || isOperationSettledInEntries(currentEntries, boundExecId))
          ) {
            const shadowedMarker: ObserverOperationStream = {
              operationId,
              executionId: boundExecId,
              assistantId: `obs-asst-${operationId}`,
              dispatcher: null,
              cancelPendingDeltas: null,
              seenPositions: new Map<string, ChatFramePosition>(),
              evictedWatermark: null,
              entryCreated: false,
              terminal: true,
              completedAtHistorySeq: historyReadSeq,
              shadowed: true,
            }
            if (position !== null) recordObserverPosition(shadowedMarker, position)
            setBoundedObserverStream(streams, operationId, shadowedMarker)
            return
          }
        }

        const targetKeeper = keeper.name
        const streamEpoch = currentSessionEpoch()
        const assistantId = `obs-asst-${operationId}`
        const userId = `user-${operationId}`

        const nextStream: ObserverOperationStream = {
          operationId,
          executionId: operationId,
          assistantId,
          dispatcher: null,
          cancelPendingDeltas: null,
          seenPositions: new Map<string, ChatFramePosition>(),
          evictedWatermark: null,
          entryCreated: false,
          terminal: false,
          completedAtHistorySeq: null,
          shadowed: false,
        }

        const updateObserverAssistant = (
          updater: (cur: ChatTranscriptEntry) => ChatTranscriptEntry,
          initialDelivery: ChatDeliveryState = 'Streaming',
        ) => {
          if (stopped || nextStream.shadowed || !isEpochCurrent(streamEpoch)) return
          setMessagesState((prev) => {
            if (prev.keeperName !== targetKeeper) return prev
            const exists = prev.entries.some((m) => m.id === assistantId)
            if (exists) {
              return {
                keeperName: prev.keeperName,
                entries: prev.entries.map((m) => (m.id === assistantId ? updater(m) : m)),
              }
            }
            if (nextStream.entryCreated) return prev
            if (
              isOperationSettledInEntries(prev.entries, operationId)
              || (nextStream.executionId !== operationId
                && isOperationSettledInEntries(prev.entries, nextStream.executionId))
            ) {
              nextStream.terminal = true
              return prev
            }
            nextStream.entryCreated = true
            const baseEntry: ChatTranscriptEntry = {
              id: assistantId,
              role: 'assistant',
              content: '',
              ts: Date.now() / 1000,
              operationId,
              replyOperationId:
                nextStream.executionId !== operationId ? nextStream.executionId : undefined,
              deliveryState: initialDelivery,
            }
            return {
              keeperName: prev.keeperName,
              entries: [...prev.entries, updater(baseEntry)],
            }
          })
        }

        const updateExistingObserverAssistant = (
          updater: (cur: ChatTranscriptEntry) => ChatTranscriptEntry,
        ) => {
          if (stopped || nextStream.shadowed || !isEpochCurrent(streamEpoch)) return
          updateEntryById(assistantId, updater)
        }

        const createdObserverCallbacks = createAssistantStreamCallbacks({
          assistantId,
          userId,
          initialAcceptedByServer: true,
          updateAssistant: updateObserverAssistant,
          updateExistingAssistant: updateExistingObserverAssistant,
          onBatchBound: (memberId, executionId) => {
            if (memberId !== operationId || nextStream.shadowed) return
            if (
              isOwnedLocally(executionId)
              || hasOtherStreamForExecution(executionId, operationId)
              || isOperationSettledInEntries(
                messagesStateRef.current.keeperName === targetKeeper
                  ? messagesStateRef.current.entries
                  : [],
                executionId,
              )
            ) {
              nextStream.shadowed = true
              nextStream.terminal = true
              nextStream.cancelPendingDeltas?.()
              if (nextStream.entryCreated) {
                setMessagesState((prev) => {
                  if (prev.keeperName !== targetKeeper) return prev
                  if (!prev.entries.some((m) => m.id === assistantId)) return prev
                  return {
                    keeperName: prev.keeperName,
                    entries: prev.entries.filter((m) => m.id !== assistantId),
                  }
                })
              }
              return
            }
            nextStream.executionId = executionId
            if (nextStream.entryCreated) {
              updateEntryById(assistantId, (entry) => ({
                ...entry,
                replyOperationId: executionId,
              }))
            }
          },
        })
        const dispatcher = createChatStreamFrameDispatcher({
          operationId,
          startEpoch: streamEpoch,
          callbacks: createdObserverCallbacks.callbacks,
        })

        nextStream.dispatcher = dispatcher
        nextStream.cancelPendingDeltas = createdObserverCallbacks.cancelPending
        stream = nextStream
        if (position !== null) recordObserverPosition(stream, position)
        setBoundedObserverStream(streams, operationId, stream)
      }

      if (!stream.dispatcher || stream.shadowed || stream.terminal) return
      const outcome = stream.dispatcher.dispatch(agUiEvent)
      if (outcome.terminal && !stream.shadowed) {
        stream.terminal = true
        stream.completedAtHistorySeq = historyReadSeq
        refresh('history', 'queue', 'waiting')
      }
    }

    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      const event = parseKeeperLiveObserverEvent(frame.event, frame.data, keeper.name)
      switch (event?.kind) {
        case 'turn_preview': {
          if (!event.ownerKey) break
          const sample = { ownerKey: event.ownerKey, preview: event.preview, receivedAt: Date.now(), live: true }
          const owner = turnOwnerRef.current
          const snapshot = lastTurn.current
          const retiredOwners = snapshot?.keeper === keeper.name && isEpochCurrent(snapshot.epoch)
            ? snapshot.retiredOwners : undefined
          setTurnPreviews((previous) => retainTurnPreview(previous, owner, sample, retiredOwners))
          break
        }
        case 'turn_changed':
          invalidateTurn()
          break
        case 'turn_succeeded':
          setAutonomousGen((n) => n + 1)
          break
        case 'chat_appended':
          refresh('history', 'delivery')
          break
        case 'waiting_changed':
          refresh('waiting')
          if (event.queueChanged) refresh('queue', 'delivery')
          break
        case 'chat_operation_event':
          handleObserverOperationEvent(event)
          break
        case undefined:
          break
      }
    })
    const unsubscribeResync = subscribeObserverResync(recover)
    const unsubscribeReconnect = subscribeObserverReconnect(recover)
    let epoch = currentSessionEpoch()
    const unsubscribeEpoch = sessionEpoch.subscribe((nextEpoch) => {
      if (nextEpoch === epoch) return
      epoch = nextEpoch
      for (const s of observerStreamsRef.current.values()) s.cancelPendingDeltas?.()
      observerStreamsRef.current.clear()
      localOwnedOpIdsRef.current.clear()
      setMessagesState({ keeperName: keeper.name, entries: [] })
      setQueueRead(null)
      setHasMore(false)
      setNextCursor(null)
      setWaitingInventory(null)
      setTurnPreviews([])
      setHistoryError(null)
      setLoadingHistory(true)
      btwAbortRef.current?.abort()
      setBtwOpen(false)
      setBtw({ status: 'idle', prompt: '', reply: '', error: null })
      recover()
    })
    const onPendingSubmission = (target: string, reads: readonly ChatRead[]) => {
      if (!stopped && target === keeper.name) refresh(...reads)
    }
    pendingSubmissionListeners.add(onPendingSubmission)
    setLoadingHistory(true)
    setHistoryError(null)
    const saved = [...pendingStreamSubmissions].filter(([, candidate]) =>
      candidate.keeperName === keeper.name && !candidate.inFlight)
    if (saved.length > 0) {
      setMessagesState((previous) => ({
        keeperName: keeper.name,
        entries: saved.reduce(
          (entries, [id, candidate]) => projectPendingSubmission(entries, id, candidate),
          previous.keeperName === keeper.name ? previous.entries : [],
        ),
      }))
    }
    refresh('history', 'queue', 'waiting', 'delivery')
    return () => {
      stopped = true
      pendingSubmissionListeners.delete(onPendingSubmission)
      abortReads()
      invalidateEarlierReads()
      unsubscribeFrames()
      unsubscribeResync()
      unsubscribeReconnect()
      unsubscribeEpoch()
      for (const s of observerStreamsRef.current.values()) s.cancelPendingDeltas?.()
      observerStreamsRef.current.clear()
      localOwnedOpIdsRef.current.clear()
      refreshChatRef.current = () => {}
      retryQueueRef.current = () => {}
      streamRunIdRef.current += 1
      sendingRef.current = false
      sendingOperationRef.current = null
      followUpSubmittingRef.current = false
      steerReadDraftRef.current = null
      streamAbortRef.current?.abort()
      btwAbortRef.current?.abort()
    }
  }, [keeper.name, invalidateEarlierReads, invalidateTurn, updateEntryById, createAssistantStreamCallbacks])

  const updateQueueOperation = async (
    operationId: string,
    action: typeof moveQueuedChatOperationToEndApi,
  ) => {
    if (
      queueMutatingRef.current
      || queue?.kind !== 'ready'
      || queue.refreshing === true
      || !isEpochCurrent(queue.epoch)
      || activeKeeperRef.current !== keeper.name
    ) return
    const targetKeeper = keeper.name
    const startEpoch = queue.epoch
    const mutSeq = ++queueMutSeqRef.current
    queueMutatingRef.current = true
    setQueueMutating(true)
    setQueueMutationError(null)
    try {
      const res = await action(targetKeeper, operationId)
      if (!mountedRef.current || queueMutSeqRef.current !== mutSeq || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setQueueMutationError(`대기열 작업 실패: ${res.error.message}`)
        return
      }
      refreshChatRef.current('queue', 'waiting')
    } finally {
      if (queueMutSeqRef.current === mutSeq) {
        queueMutatingRef.current = false
        if (mountedRef.current) setQueueMutating(false)
      }
    }
  }

  // Global shortcuts: ⌘. / Ctrl+. (Debug Companion) and Alt+T (Thinking block visibility)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing || e.keyCode === 229) return
      if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) return
      if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key === '.') {
        e.preventDefault()
        toggleCompanion()
        return
      }
      if (e.altKey && !e.metaKey && !e.ctrlKey && !e.shiftKey && (e.code === 'KeyT' || e.key.toLowerCase() === 't')) {
        e.preventDefault()
        updateBlockPrefs((cur) => ({ ...cur, thinking: nextThinkingMode(cur.thinking) }))
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [toggleCompanion, updateBlockPrefs])

  const handleLoadEarlier = async () => {
    if (!nextCursor || loadingHistory) return
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    earlierAbortRef.current?.abort()
    const ctrl = new AbortController()
    earlierAbortRef.current = ctrl
    const reqGen = ++earlierGenRef.current
    setLoadingHistory(true)
    const broadcasts = blockPrefsRef.current.broadcast
    const res = await fetchKeeperChatHistoryPageApi(targetKeeper, nextCursor, 40, ctrl.signal, broadcasts)
    if (
      !mountedRef.current
      || activeKeeperRef.current !== targetKeeper
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || reqGen !== earlierGenRef.current
    ) {
      return
    }
    if (earlierAbortRef.current === ctrl) {
      earlierAbortRef.current = null
    }
    setLoadingHistory(false)
    if (!res.ok) {
      if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
        setHistoryError(res.error.message)
      }
      return
    }
    const el = chatListRef.current
    if (el) {
      pendingPrependAnchorRef.current = {
        prevScrollHeight: el.scrollHeight,
        prevScrollTop: el.scrollTop,
      }
    }
    setRenderWindow((cur) => Math.min(MAX_RENDER_WINDOW, cur + res.value.messages.length))
    hasLoadedEarlierRef.current = true
    const earlierOmitted = res.value.omittedBroadcasts
    setOmittedBroadcasts((previous) => previous.keeperName === targetKeeper
      ? { ...previous, earlier: previous.earlier + earlierOmitted }
      : { keeperName: targetKeeper, head: 0, earlier: earlierOmitted })
    setMessagesState((prev) => {
      const baseEntries = prev.keeperName === targetKeeper ? prev.entries : []
      const existingIds = new Set(baseEntries.map((m) => m.id))
      const fresh = res.value.messages.filter((m) => !existingIds.has(m.id))
      return {
        keeperName: targetKeeper,
        entries: [...dedupeHistoryToolRows([...fresh, ...baseEntries])],
      }
    })
    setHasMore(res.value.hasMore)
    setNextCursor(res.value.nextCursor)
  }

  const handleRecoverCut = async (
    assistantId: string,
    operationId: string,
  ) => {
    const pendingSubmission = pendingStreamSubmissions.get(operationId)
    if (pendingSubmission) {
      if (!pendingSubmission.inFlight) refreshChatRef.current('delivery')
      return
    }
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) {
      updateAssistantEntry(assistantId, (m) => ({
        ...m,
        cutStream: false,
        deliveryState: m.content ? 'Delivered' : 'Failed',
        errorDetail: m.content ? undefined : '스트림이 중단되었습니다. 대화 이력을 새로고침했습니다.',
      }))
      refreshChatRef.current('history', 'queue', 'waiting')
      return
    }
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    const stillActive = () =>
      mountedRef.current && activeKeeperRef.current === targetKeeper && isEpochCurrent(startEpoch)
    updateAssistantEntry(assistantId, (m) => ({
      ...m,
      deliveryState: 'Confirming_delivery',
    }))
    const recovered = await recoverCutReplyFromJournal(targetKeeper, operationId, { ownership: keeper.ownership })
    if (!stillActive()) return
    if (recovered.ok) {
      const { state, text, executionId, turnRef, failureDetail } = recovered.value
      const observed = acceptedReplyState(state)
      updateAssistantEntry(assistantId, (m) => ({
        ...m,
        content: text || m.content,
        replyOperationId: executionId ?? m.replyOperationId,
        turnRef: turnRef ?? m.turnRef,
        deliveryState: state === 'Succeeded' ? 'Cut_recovered' : observed.delivery,
        cutStream: state === 'Queued' || state === 'Running',
        errorDetail: failureDetail ?? observed.detail ?? undefined,
      }))
      refreshChatRef.current('history')
      return
    }
    if (recovered.error.kind === 'epoch_stale' || recovered.error.kind === 'aborted') return
    updateAssistantEntry(assistantId, (m) => ({
      ...m,
      deliveryState: 'Failed',
      errorDetail: `저널 복구 실패: ${recovered.error.message}`,
    }))
  }

  const runBtwQuery = async (promptText: string) => {
    const trimmed = promptText.trim()
    if (!trimmed) return
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    btwAbortRef.current?.abort()
    const btwController = new AbortController()
    btwAbortRef.current = btwController
    const isStillActive = () =>
      mountedRef.current
      && activeKeeperRef.current === targetKeeper
      && isEpochCurrent(startEpoch)
      && !btwController.signal.aborted
    setBtwOpen(true)
    setBtw({ status: 'streaming', prompt: trimmed, reply: '', error: null })
    const operationId = `btw-${randomUuid()}`
    recordLocalOwnedOp(operationId)
    const outcome = await streamKeeperChat({
      keeper: targetKeeper,
      message: trimmed,
      operationId,
      mode: { kind: 'btw' },
      signal: btwController.signal,
      callbacks: {
        onTurnStarted: () => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, reply: '' }))
        },
        onTextDelta: (delta) => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, reply: cur.reply + delta }))
        },
        onReplyDetails: (reply) => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, reply: reply || cur.reply }))
        },
        onError: (msg) => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, status: 'error', error: msg }))
        },
        onFinished: () => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, status: cur.status === 'error' ? 'error' : 'done' }))
        },
        onCancelled: () => {
          if (!isStillActive()) return
          setBtw((cur) => ({ ...cur, status: 'error', error: acceptedReplyState('Cancelled').detail }))
        },
      },
    })
    if (!outcome.terminal && isStillActive()) {
      if (outcome.error) {
        if (outcome.error !== 'aborted' && outcome.error !== 'session_epoch_changed') {
          setBtw((cur) => (cur.status === 'error' ? cur : { ...cur, status: 'error', error: outcome.error }))
        }
      } else if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) {
        setBtw((cur) => ({
          ...cur,
          status: 'error',
          error: '작업이 끝나기 전에 스트림 연결이 끊어졌습니다.',
        }))
      } else {
        const rec = await recoverCutReplyFromJournal(targetKeeper, operationId, { ownership: keeper.ownership })
        if (!isStillActive()) return
        if (rec.ok) {
          setBtw((cur) => ({
            ...cur,
            status: rec.value.state === 'Succeeded' ? 'done' : 'error',
            reply: rec.value.text || cur.reply,
            error: rec.value.state === 'Succeeded' ? null
              : rec.value.failureDetail ?? acceptedReplyState(rec.value.state).detail
                ?? '작업이 끝나기 전에 스트림 연결이 끊어졌습니다.',
          }))
        } else if (rec.error.kind !== 'aborted' && rec.error.kind !== 'epoch_stale') {
          setBtw((cur) => ({
            ...cur,
            status: 'error',
            error: rec.error.message,
          }))
        }
      }
    }
  }

  const submitMessage = async (intent: 'queue' | 'steer') => {
    if (followUpSubmittingRef.current || !composerScope ||
      composerScope !== keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())) return
    const submittedText = composer.text.peek()
    const submittedItems = composer.attachments.peek()
    const steerRead = steerReadDraftRef.current
    if (steerRead !== null && steerRead.text === submittedText && steerRead.items === submittedItems) return
    if (hasUploadingAttachments(submittedItems)) {
      setHistoryError('첨부 파일 업로드가 완료된 뒤 전송하세요.')
      return
    }
    if (hasFailedAttachments(submittedItems)) {
      setHistoryError('업로드에 실패한 첨부 파일을 재시도하거나 제거한 뒤 전송하세요.')
      return
    }
    const trimmed = submittedText.trim()
    const readyAttachments = readyAttachmentsOf(submittedItems)
    if (!trimmed && readyAttachments.length === 0) return

    // `/btw <question>` shortcut inside main composer (bare `/btw` opens the side-query box)
    if (/^\/btw(?:\s|$)/.test(trimmed)) {
      const sidePrompt = trimmed.slice(4).trim()
      setDraft('')
      if (!sidePrompt) {
        setBtwOpen(true)
        return
      }
      await runBtwQuery(sidePrompt)
      return
    }

    // `/승인` and `/거절 [이유]` answer the approval card above the composer. They never reach the Keeper as a message.
    const approvalCommand = parseApprovalCommand(trimmed)
    if (approvalCommand !== null) {
      const used = await approvalsRef.current?.run(approvalCommand)
      if (used) setDraft((current) => (current === submittedText ? '' : current))
      return
    }

    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    const operationId = `op-${randomUuid()}`
    const nowSec = Date.now() / 1000
    const userId = `user-${operationId}`
    const userEntry: ChatTranscriptEntry = {
      id: userId,
      role: 'user',
      speakerLabel: 'Operator',
      content: trimmed,
      attachments: readyAttachments.length > 0 ? readyAttachments : undefined,
      ts: nowSec,
      operationId,
      deliveryState: 'Sending',
    }
    const currentAttachments = [...readyAttachments]
    const assistantId = `asst-${operationId}`
    const assistantEntry: ChatTranscriptEntry = {
      id: assistantId,
      role: 'assistant',
      content: '',
      ts: nowSec,
      operationId,
      deliveryState: 'Sending',
    }

    const clearSubmittedDraft = () => {
      if (composer.text.peek() !== submittedText || composer.attachments.peek() !== submittedItems) return
      revokeComposerPreviews(submittedItems)
      composer.attachments.value = []
      composer.text.value = ''
    }

    const trackSubmission = () => {
      pendingStreamSubmissions.set(operationId, {
        keeperName: targetKeeper,
        user: { ...userEntry, deliveryState: 'Confirming_delivery' },
        assistant: { ...assistantEntry, deliveryState: 'Confirming_delivery', cutStream: true },
        inFlight: true,
      })
    }

    // Resolve the Steer control token BEFORE touching the stream slot. Without
    // a token a Steer is only a queued message, and it must not abort the
    // running turn's live stream or take over its slot bookkeeping. Only a
    // confirmed workspace, or one the failed read did not show to change, can
    // fall back to an ordinary send when idle.
    // Every Steer reads the turn row again. An autonomous turn there is the
    // one to cut, also while this tab's own request waits queued behind it,
    // and an older turn's token cuts nothing. When the read fails without a
    // workspace change, a cached control token keeps the Steer working as it
    // did before it read the row: it names this tab's own request, if any.
    let steerToken: string | null = null
    let steerAutonomousTurn: string | null = null
    if (intent === 'steer') {
      const steerReadDraft = { text: submittedText, items: submittedItems }
      steerReadDraftRef.current = steerReadDraft
      const control = await fetchKeeperChatControl(targetKeeper).finally(() => {
        if (steerReadDraftRef.current === steerReadDraft) steerReadDraftRef.current = null
      })
      if (!mountedRef.current || activeKeeperRef.current !== targetKeeper
        || composerScope !== keeperChatDraftScope(keeper, authSession.peek(), currentSessionEpoch())) {
        return
      }
      if (!control.ok && (control.error === 'workspace_unconfirmed' || controlToken === null)) {
        setHistoryError('Keeper 워크스페이스를 확인하지 못했습니다. 대상을 확인한 뒤 다시 보내세요.')
        return
      }
      steerToken = (control.ok ? control.value.controlToken : null) ?? controlToken
      steerAutonomousTurn = control.ok ? control.value.autonomousTurnToken : null
      if (steerToken) {
        setControlToken(steerToken)
      } else if (sendingRef.current || steerAutonomousTurn !== null) {
        setHistoryError('실행 중인 턴에 끼어들려면 control token 이 필요합니다. 잠시 뒤 다시 시도하거나 Enter 로 보내세요.')
        return
      }
    }

    // While a turn is already streaming on the Layer 3 view-stream slot:
    // - Queue submits via a short-lived acceptance request so the active stream is NOT aborted.
    // - Steer preempts the active stream cleanly (after fetching controlToken) and hands off
    //   the live slot to the steering turn.
    if (sendingRef.current && intent === 'queue') {
      followUpSubmittingRef.current = true
      setFollowUpSubmitting(true)
      forceScrollBottomRef.current = true
      setMessagesState((prev) => ({
        keeperName: targetKeeper,
        entries: prev.keeperName === targetKeeper ? [...prev.entries, userEntry] : [userEntry],
      }))
      clearSubmittedDraft()
      queueMicrotask(() => composerRef.current?.focus())
      let submissionSettled = false
      try {
        trackSubmission()
        const res = await enqueueKeeperChat({
          keeper: targetKeeper,
          message: trimmed,
          operationId,
          mode: { kind: 'queue' },
          attachments: currentAttachments,
        })
        if (res.accepted || res.rejected || res.error === 'session_epoch_changed' || res.error === 'aborted') {
          pendingStreamSubmissions.delete(operationId)
          submissionSettled = true
          if (res.accepted && isEpochCurrent(startEpoch)) {
            notifyPendingSubmission(targetKeeper, ['queue', 'waiting'])
          }
        } else {
          releaseInFlightSubmission(operationId, startEpoch, ['delivery', 'queue', 'waiting'])
          submissionSettled = true
        }
        if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) {
          return
        }
        if (res.controlToken) setControlToken(res.controlToken)
        if (!res.accepted) {
          if (res.error === 'session_epoch_changed' || res.error === 'aborted') {
            return
          }
          if (res.rejected) {
            setMessagesState((prev) => {
              if (prev.keeperName !== targetKeeper) return prev
              return {
                keeperName: prev.keeperName,
                entries: prev.entries
                  .filter((m) => m.id !== assistantId)
                  .map((m) => (m.id === userId
                    ? {
                        ...m,
                        deliveryState: 'Failed',
                        errorDetail: res.error ?? '대기열 등록 실패',
                      }
                    : m)),
              }
            })
            return
          }
          // A transport break cannot establish whether the server recorded
          // the request. Observe the same ID without interrupting the live turn.
          updateEntryById(userId, (m) => ({
            ...m,
            deliveryState: 'Confirming_delivery',
            errorDetail: undefined,
          }))
          refreshChatRef.current('delivery', 'queue', 'waiting')
          props.onMutated()
          return
        }
        const accepted = acceptedReplyState(res.state ?? '')
        setMessagesState((prev) => {
          if (prev.keeperName !== targetKeeper) return prev
          return {
            keeperName: prev.keeperName,
            entries: prev.entries
              .filter((m) => m.id !== assistantId)
              .map((m) => (m.id === userId
                ? {
                    ...m,
                    deliveryState: accepted.delivery,
                    errorDetail: accepted.detail ?? undefined,
                  }
                : m)),
          }
        })
        refreshChatRef.current('queue', 'waiting')
        props.onMutated()
      } finally {
        if (!submissionSettled) {
          releaseInFlightSubmission(operationId, startEpoch, ['delivery', 'queue', 'waiting'])
        }
        followUpSubmittingRef.current = false
        if (mountedRef.current) setFollowUpSubmitting(false)
      }
      return
    }

    const runId = ++streamRunIdRef.current

    sendingRef.current = true
    // Steer (⌘↵) must interrupt the currently running turn. An autonomous turn the
    // turn row shows is named by its interrupt token; while it holds the Keeper,
    // this tab's own request cannot be running. Otherwise this tab's own request is
    // named by the batch execution id once bound (the request id before binding).
    // Capture it BEFORE the new submission overwrites the ref below — the new
    // message's own id never matches a running turn, so with neither the target is `null`.
    const ownOperation = intent === 'steer' ? sendingOperationRef.current?.executionId ?? null : null
    const steerInterruptTarget: SteerTarget | null =
      intent === 'steer' && steerAutonomousTurn !== null
        ? { kind: 'autonomous_turn', interruptToken: steerAutonomousTurn }
        : ownOperation !== null
          ? { kind: 'operation', operationId: ownOperation }
          : null
    sendingOperationRef.current = { operationId, executionId: operationId }
    recordLocalOwnedOp(operationId)
    shadowObserverStreamsForExecution(operationId)
    forceScrollBottomRef.current = true
    setMessagesState((prev) => ({
      keeperName: targetKeeper,
      entries: prev.keeperName === targetKeeper
        ? [...prev.entries, userEntry, assistantEntry]
        : [userEntry, assistantEntry],
    }))
    clearSubmittedDraft()
    setSending(true)
    queueMicrotask(() => composerRef.current?.focus())

    let abortController: AbortController | null = null
    let acceptedByServer = false
    let requestStarted = false
    let outcome: { readonly terminal: boolean; readonly error: string | null } = {
      terminal: false,
      error: null,
    }
    let streamCallbackHandle: {
      readonly flushAndCancel: () => void
      readonly cancelPending: () => void
    } | null = null
    try {
      let submitMode: ChatSubmitMode = { kind: 'queue' }
      if (steerToken) {
        submitMode = { kind: 'steer', controlToken: steerToken, target: steerInterruptTarget }
      }

      if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch) || streamRunIdRef.current !== runId) {
        return
      }

      streamAbortRef.current?.abort(STEERED_STREAM)
      abortController = new AbortController()
      streamAbortRef.current = abortController

      const createdStreamCallbacks = createAssistantStreamCallbacks({
        assistantId,
        userId,
        initialAcceptedByServer: false,
        onServerAccepted: () => {
          acceptedByServer = true
          pendingStreamSubmissions.delete(operationId)
        },
        updateAssistant: (updater) => updateAssistantEntry(assistantId, updater),
        updateExistingAssistant: (updater) => updateAssistantEntry(assistantId, updater),
        onBatchBound: (memberId, executionId) => {
          if (memberId !== operationId) return
          sendingOperationRef.current = { operationId, executionId }
          recordLocalOwnedOp(executionId)
          shadowObserverStreamsForExecution(executionId)
          updateAssistantEntry(assistantId, (entry) => ({ ...entry, replyOperationId: executionId }))
        },
      })
      streamCallbackHandle = createdStreamCallbacks
      outcome = await streamKeeperChat({
        keeper: targetKeeper,
        message: trimmed,
        operationId,
        mode: submitMode,
        attachments: currentAttachments,
        signal: abortController.signal,
        onRequestStarted: () => {
          requestStarted = true
          trackSubmission()
        },
        callbacks: createdStreamCallbacks.callbacks,
      })
    } finally {
      if (outcome.terminal) {
        pendingStreamSubmissions.delete(operationId)
      } else if (!acceptedByServer && requestStarted) {
        releaseInFlightSubmission(operationId, startEpoch, ['delivery'])
      }
      const sameView =
        mountedRef.current
        && activeKeeperRef.current === targetKeeper
        && isEpochCurrent(startEpoch)
      const stillCurrent = streamRunIdRef.current === runId && !abortController?.signal.aborted
      const wasSteered = abortController?.signal.reason === STEERED_STREAM
      // A steer leaves the prior reply in this view, including text already read.
      if (sameView && (stillCurrent || wasSteered)) {
        streamCallbackHandle?.flushAndCancel()
      } else {
        streamCallbackHandle?.cancelPending()
      }
      if (streamRunIdRef.current === runId) {
        sendingRef.current = false
        sendingOperationRef.current = null
        if (mountedRef.current) {
          setSending(false)
        }
      }
    }

    if (
      !mountedRef.current
      || activeKeeperRef.current !== targetKeeper
      || !isEpochCurrent(startEpoch)
      || streamRunIdRef.current !== runId
      || outcome.error === 'session_epoch_changed'
      || outcome.error === 'aborted'
    ) {
      return
    }

    // Mid-stream cut without RUN_FINISHED -> explicit HTTP rejection already
    // returned terminal=true via onError. Any non-terminal cut here either had
    // acceptance confirmed or dropped mid-transport with uncertain server receipt;
    // reconcile against journal + queue by operationId before concluding Failed.
    if (!outcome.terminal && !abortController?.signal.aborted) {
      if (acceptedByServer) {
        updateEntryById(userId, (m) => (m.deliveryState === 'Sending' ? { ...m, deliveryState: 'Delivered' } : m))
        updateAssistantEntry(assistantId, (m) => ({
          ...m,
          cutStream: true,
          deliveryState: 'Confirming_delivery',
        }))
        await handleRecoverCut(assistantId, operationId)
      } else {
        if (requestStarted) {
          updateEntryById(userId, (m) => ({ ...m, deliveryState: 'Confirming_delivery' }))
          updateAssistantEntry(assistantId, (m) => ({
            ...m, cutStream: true, deliveryState: 'Confirming_delivery',
          }))
          refreshChatRef.current('delivery')
        } else {
          const notStarted = '보내기 전에 채팅 화면이 비활성화되었습니다.'
          updateEntryById(userId, (m) => ({ ...m, deliveryState: 'Failed', errorDetail: notStarted }))
          updateAssistantEntry(assistantId, (m) => ({
            ...m, deliveryState: 'Failed', cutStream: false, errorDetail: notStarted,
          }))
        }
      }
    }

    if (!mountedRef.current || activeKeeperRef.current !== targetKeeper || !isEpochCurrent(startEpoch)) {
      return
    }

    refreshChatRef.current('history', 'queue', 'waiting')
    props.onMutated()
  }

  const handleComposerKeyDown = (e: ReactKeyboardEvent) => {
    // Guard Korean/CJK IME composition & brief follow-up enqueue handshake
    if (isImeComposing(e)) return
    if (e.key !== 'Enter') return
    if (e.shiftKey) return
    e.preventDefault()
    if (followUpSubmittingRef.current) return
    if (e.metaKey || e.ctrlKey) {
      void submitMessage('steer')
    } else {
      void submitMessage('queue')
    }
  }

  const ctxObs = observeRosterContextPct(keeper)
  const ctxPct = ctxObs.kind === 'value' ? ctxObs.data : null
  const ringOffset = ctxPct !== null
    ? RING_CIRCUMFERENCE * (1 - ctxPct / 100)
    : RING_CIRCUMFERENCE
  const ringTone = contextSeverityTone(ctxPct)

  // The render window counts direct rows only. Autonomous turns join inside
  // its span, so up to 200 retained turns never push the conversation off screen.
  const transcript = useMemo(() => {
    const direct = scopedMessages.slice(-renderWindow)
    return autonomous
      ? withAutonomousTurns(direct, autonomous.entries, hasMore || direct.length < scopedMessages.length)
      : direct
  }, [scopedMessages, autonomous, hasMore, renderWindow])
  const parsedEntries = useMemo(
    () => transcript.map((msg) => ({ msg, blocks: parseChatMessageBlocks(msg) })),
    [transcript],
  )
  const { hiddenInternalCount, hiddenBroadcastCount, visibleEntries, displayItems } = useMemo(() => {
    let hidden = 0
    let hiddenBroadcasts = 0
    const visible = []
    for (let i = 0; i < parsedEntries.length; i++) {
      const entry = parsedEntries[i]!
      if (isUnaddressedBroadcast(entry.msg) && blockPrefs.broadcast === 'hidden') {
        hiddenBroadcasts += 1
      } else if (entry.blocks.isInternalOnly && blockPrefs.internal === 'hidden') {
        hidden += 1
      }
      if (shouldRenderChatEntry(entry.msg, entry.blocks, blockPrefs)) {
        visible.push(entry)
      }
    }
    return {
      hiddenInternalCount: hidden,
      hiddenBroadcastCount: hiddenBroadcasts,
      visibleEntries: visible,
      displayItems: groupTranscriptEntries(visible),
    }
  }, [parsedEntries, blockPrefs])
  const omittedBroadcastCount = blockPrefs.broadcast === 'hidden' && omittedBroadcasts.keeperName === keeper.name
    ? omittedBroadcasts.head + omittedBroadcasts.earlier
    : 0
  const broadcastHiddenTotal = hiddenBroadcastCount + omittedBroadcastCount

  // The broadcast setting changes which rows a page carries, so the loaded
  // pages and their cursor stop matching. Keep only local requests still
  // waiting for a receipt and read the newest page again in the new mode.
  const toggleBroadcasts = () => {
    updateBlockPrefs((cur) => ({ ...cur, broadcast: nextInternalMode(cur.broadcast) }))
    invalidateEarlierReads()
    hasLoadedEarlierRef.current = false
    pendingPrependAnchorRef.current = null
    setRenderWindow(INITIAL_RENDER_WINDOW)
    setHasMore(false)
    setNextCursor(null)
    setOmittedBroadcasts({ keeperName: keeper.name, head: 0, earlier: 0 })
    setMessagesState((previous) => ({
      keeperName: keeper.name,
      entries: mergeLatestHistoryPage(previous.keeperName === keeper.name ? previous.entries : [], []),
    }))
    setLoadingHistory(true)
    refreshChatRef.current('history')
  }

  const templateFor = (tb: ChatToolBlock) =>
    canReadPrivateContent && !tb.inferredName ? connectorTemplate(tb.name) : undefined
  const needsOriginal = (tb: ChatToolBlock) => !tb.result || (!!tb.executionId && !!templateFor(tb) && readOnOpen(tb))
    || (!tb.inferredName && canAccessAdmin(discordSession) && (tb.tracePreview || mayHaveToolImages(tb.result)))
  // The group, card and result pane share this decision. Never auto-expand
  // raw arguments, errors, partial results or unrecognised documents.
  const connectorCards = useMemo(() => {
    const cards = new Map<ChatToolBlock, ConnectorPresentation>()
    if (!canReadPrivateContent || blockPrefs.tools === 'hidden') return cards
    for (const { blocks, msg } of visibleEntries) {
      for (const tb of blocks.toolBlocks) {
        if (tb.inferredName) continue
        const cached = tb.executionId ? toolResultCache[tb.executionId] : undefined
        const tone = toolStatusMeta(tb.status).tone
        if (tone === 'bad') continue
        if (!cached && (msg.deliveryState === 'Streaming' || tb.tracePreview || tone !== 'ok')) continue
        const presentation = connectorPresentation(tb.name, tb.args, cached?.displayContent ?? tb.result ?? '', cached,
          keeper.name, tb.executionId, discordEpoch, canAccessAdmin(discordSession))
        if (presentation) cards.set(tb, presentation)
      }
    }
    return cards
  }, [canReadPrivateContent, blockPrefs.tools, visibleEntries, toolResultCache, keeper.name, discordSession, discordEpoch])
  const hasConnectorResult = (tb: ChatToolBlock) => connectorCards.has(tb)
  const toolGroupOpen = (key: string, tools: readonly ChatToolBlock[]) =>
    expandedCardKeys[key] ?? (blockPrefs.tools === 'full' || autoOpenedGroupsRef.current.has(key)
      || tools.some(hasConnectorResult))
  // Bounded auto-hydration for `Tools: full` (latest 8 visible cards) plus
  // immediate hydration for explicitly user-opened cards once `executionId` attaches.
  const explicitExpandedExecIds: string[] = []
  const fullModeVisibleExecIds: string[] = []
  if (blockPrefs.tools !== 'hidden') {
    const collectHydrationTarget = (
      tb: ChatToolBlock,
      idx: number,
      keyPrefix: string,
      parentOpen: boolean,
    ) => {
      const eid = tb.executionId?.trim()
      if (!parentOpen || !eid) return
      const cardKey = `${keyPrefix}:tool:${tb.streamKey ?? idx}`
      const explicit = expandedCardKeys[cardKey] ?? expandedCardKeys[`exec:${eid}`]
      if (!needsOriginal(tb) && !(explicit === true && readOnOpen(tb))) return
      if (explicit === true) {
        explicitExpandedExecIds.push(eid)
      } else if (blockPrefs.tools === 'full' && explicit !== false) {
        fullModeVisibleExecIds.push(eid)
      }
    }

    for (const item of displayItems) {
      if (item.kind === 'tool_group') {
        if (item.toolBlocks.length === 1) {
          const singleEntry = item.entries[0]!
          collectHydrationTarget(singleEntry.blocks.toolBlocks[0]!, 0, singleEntry.msg.id, true)
        } else {
          const groupOpen = toolGroupOpen(item.id, item.toolBlocks)
          for (const entry of item.entries) {
            entry.blocks.toolBlocks.forEach((tb, tbIdx) => {
              collectHydrationTarget(tb, tbIdx, entry.msg.id, groupOpen)
            })
          }
        }
      } else {
        const { msg, blocks } = item.entry
        if (blocks.toolBlocks.length === 1) {
          collectHydrationTarget(blocks.toolBlocks[0]!, 0, msg.id, true)
        } else if (blocks.toolBlocks.length > 1) {
          const turnGroupKey = `turn-tools:${msg.id}`
          const hasInFlight = blocks.toolBlocks.some(
            (tb) => tb.status === 'running' || tb.status === 'awaiting_result' || tb.status === 'awaiting_approval',
          )
          if (hasInFlight) autoOpenedGroupsRef.current.add(turnGroupKey)
          const groupOpen = toolGroupOpen(turnGroupKey, blocks.toolBlocks)
          blocks.toolBlocks.forEach((tb, tbIdx) => {
            collectHydrationTarget(tb, tbIdx, msg.id, groupOpen)
          })
        }
      }
    }
  }
  const boundedFullExecIds = fullModeVisibleExecIds.slice(-MAX_AUTO_HYDRATE_TOOL_RESULTS)
  const autoHydrateTargets = Array.from(new Set([...explicitExpandedExecIds, ...boundedFullExecIds]))
  const autoHydrateKey = autoHydrateTargets.join('\0')

  useEffect(() => {
    if (!canReadPrivateContent || !autoHydrateKey) return
    const targets = autoHydrateKey.split('\0').filter(Boolean)
    for (const eid of targets) {
      if (!toolResultCacheRef.current[eid] && !requestedExecIdsRef.current.has(eid)) {
        void requestToolResult(eid)
      }
    }
  }, [canReadPrivateContent, autoHydrateKey, keeper.name, blockPrefs.tools, requestToolResult])

  const matchedPreview = previewForObservedTurn(turnPreviews, activeTurn, snapshot?.updatedAt, snapshot?.retiredOwners)
  const effectivePreview = matchedPreview?.preview ?? activeTurn?.preview ?? null
  const openWork = effectivePreview?.open_activities ?? null
  const hasTurnObservation = activeTurn !== null || effectivePreview !== null
  const browserRequestQueued = sending && scopedMessages.some((entry) => entry.role === 'assistant'
    && entry.operationId === sendingOperationRef.current?.operationId && entry.deliveryState === 'Queued')
  const hasActiveObserverStream = scopedMessages.some((entry) => entry.role === 'assistant'
    && entry.id.startsWith('obs-asst-') && entry.deliveryState === 'Streaming')
  const liveTurnActivity = formatTurnActivityLabel(effectivePreview?.activity)
  // The one line the open-work rows expand: a preparation step, the open work, or the activity's word.
  const liveTurnDoing = effectivePreview ? turnDoing(effectivePreview) : null
  const liveTurnTone = liveTurnDoing?.tone ?? liveTurnActivity.tone
  const liveTurnLaneLabel = activeTurn ? formatTurnLaneLabel(activeTurn.lane) : 'Keeper 턴'
  const snapshotLive = activeTurn !== null && row?.status === 'ok' && turnRead?.kind === 'value'
    && !turnRead.stale && turnRead.data !== invalidatedTurnData
  // A superseded read can publish a new map marked stale. Its matching owner
  // can carry the display only while the last confirmed turn still stands.
  const confirmedData = snapshot?.currentData
  const presentingRetainedTurn = activeTurn !== null && turnRead?.kind === 'value' && turnRead.stale
    && confirmedData !== undefined && confirmedData !== invalidatedTurnData
    && (turnRead.data === confirmedData
      || (activeTurn.owner_key != null && row?.active?.owner_key === activeTurn.owner_key))
  const turnLive = observerConnected.value
    && (snapshotLive || presentingRetainedTurn || matchedPreview?.live === true)
  const turnAnimating = turnLive && liveTurnTone !== 'bad'
  const progressLabel = turnLive
    ? (turnAnimating ? COMMON_COPY.working.ko : liveTurnDoing?.phrase ?? liveTurnActivity.label)
    : '마지막 확인'
  const snapshotAt = snapshot?.updatedAt
  const turnObservedAt = snapshotAt === undefined
    ? undefined : Math.max(snapshotAt, matchedPreview?.receivedAt ?? snapshotAt)
  const turnStartedAt = activeTurn && snapshotAt !== undefined
    ? (activeTurn.started_at_unix > 0 ? activeTurn.started_at_unix * 1000 : null)
    : null
  const activeTool = effectivePreview?.activity === 'tool' ? effectivePreview.last_tool : null
  const liveToolName = activeTool ?? effectivePreview?.last_tool ?? null
  const isLiveToolInFlight = turnAnimating && activeTool !== null
    && (snapshotLive || matchedPreview?.preview.activity === 'tool')
  // The last tool the turn observed is a call the model started, a call that
  // runs, or one that returned. With the list of open work its rows say which
  // call runs and where each stands, so the pill names only a tool no row
  // names: the one that returned. A server from before the list has the pill alone.
  const lastToolPill = liveToolName === null
    ? null
    : openWork === null
      ? `${isLiveToolInFlight ? TURN_ACTIVITY_COPY.tool.ko : '최근 도구'} · ${liveToolName}`
      : hasOpenToolCall(openWork, liveToolName) ? null : `최근 도구 · ${liveToolName}`
  // Once the list of open work is read, the card says the turn in the
  // dashboard's words: a line for what no row names, the rows, and why an
  // attempt failed. The server's sentence says the same in English; it is
  // drawn only for a preview whose list was not sent or could not be read.
  const attemptFailed = effectivePreview?.activity === 'failed'
  const lastFailure = effectivePreview?.last_failure ?? null
  // The failure of the attempt in view is the line itself, in the tone of a
  // turn that stopped short. One a later attempt has left behind is not what
  // happens now: its cause is the provider's, shown with the provider, and
  // the card names the model the attempt in view calls instead.
  const failureLine = attemptFailed && lastFailure !== null
    ? `${liveTurnActivity.label} · ${lastFailure}`
    : null
  const liveTurnRuntime = effectivePreview?.runtime_id ?? null
  const cardDoing = effectivePreview && openWork !== null && !(attemptFailed && failureLine !== null)
    ? turnDoingBesideRows(effectivePreview)
    : null
  const hasLiveCardContent = Boolean(effectivePreview?.text_tail)
    || (openWork !== null && openWork.length > 0)
    || failureLine !== null
  const showLiveTurnCard = (!sending || browserRequestQueued)
    && !hasActiveObserverStream
    && hasTurnObservation
    && hasLiveCardContent

  const renderToolPreSection = (
    section: 'args' | 'result',
    label: string,
    text: string,
    preKey: string,
    opts?: {
      readonly cachedRes?: ToolResultState
      readonly executionId?: string
      readonly reference?: string
    },
  ) => {
    const cachedRes = opts?.cachedRes
    const executionId = opts?.executionId
    // A whole section says its size once, in the size badge. Only one still
    // missing pages adds how much of its stored original has come; a recorded
    // reference's marker has no size of what it names, so it shows only that.
    const progressText = cachedRes?.eof === false ? formatToolResultProgress(cachedRes) : null
    const isExpandedPre = expandedPreKeys[preKey] === true
    const isLong = isLongToolOutput(text)
    const isPaginatedCachedResult = cachedRes?.status === 'loaded'
    // A phone has no inner scroll for a section, so a long one starts folded
    // even after its pages load.
    const defaultFolded = (mobile || !isPaginatedCachedResult) && shouldDefaultCollapse(text)
    const isFolded = foldedPreKeys[preKey] ?? defaultFolded
    const trimmedText = text.trim()
    const canTreeView =
      (trimmedText.startsWith('{') && trimmedText.endsWith('}'))
      || (trimmedText.startsWith('[') && trimmedText.endsWith(']'))
    const isTreeView = !mobile && canTreeView && treePreKeys[preKey] === true
    const lineCount = text === '' ? 0 : text.split('\n').length
    const byteCount = TOOL_UTF8_ENCODER.encode(text).length
    const sizeBadge = `${formatByteSize(byteCount)} · ${lineCount.toLocaleString()}줄`
    const markdown = opts && (cachedRes?.status !== 'loaded' || (cachedRes.eof && !cachedRes.isBinary))
      ? toolResultMarkdownPreview(text) : null
    const raw = html`<pre className=${isExpandedPre ? 'kp-block-pre kp-block-pre--expanded' : 'kp-block-pre'}>${text}</pre>`
    // A payload carrying a file's text (a Read result, a Write or Edit input)
    // shows that text as code in the file's language, after its other fields.
    const sourcePayload = !isFolded && !isTreeView && markdown === null ? decodeSourcePayload(text) : null
    const sourceView = sourcePayload !== null && rawSourcePreKeys[preKey] !== true ? sourcePayload : null
    const showPager = Boolean(
      canReadPrivateContent
      && executionId
      && cachedRes?.status === 'loaded'
      && !cachedRes.eof
      && !cachedRes.isBinary,
    )
    // One box per section: a bar that sticks while its section is read stays in
    // that section, and never sits on the bar of the section before it.
    return html`
      <div className="kp-tool-section">
      <div className="kp-block-subbar" data-testid="tool-section-bar" data-folded=${isFolded ? 'true' : 'false'}>
        <div className="kp-pill-row">
          <span className="kp-block-sublabel">
            ${opts?.reference ?? label}${cachedRes?.status === 'loaded' && cachedRes.eof === false ? ' · 일부 표시' : ''}
          </span>
          ${!opts?.reference && html`<span className="kp-pill tnum" data-testid="tool-section-meta">
            ${sizeBadge}
          </span>`}
          ${progressText && html`
            <span className="kp-pill" data-tone=${cachedRes?.eof === false ? 'warn' : 'default'}>
              ${progressText}
            </span>
          `}
          ${cachedRes?.status === 'loaded' && cachedRes.isBinary && html`
            <span className="kp-pill">바이너리 · ${formatByteSize(cachedRes.totalBytes ?? cachedRes.recordedBytes ?? 0)}</span>
          `}
        </div>
        <div className="kp-block-subactions">
          ${sourcePayload !== null && html`
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              data-testid="tool-section-source-toggle"
              aria-pressed=${sourceView !== null ? 'true' : 'false'}
              onClick=${() => setRawSourcePreKeys((prev) => ({ ...prev, [preKey]: sourceView !== null }))}
            >
              ${sourceView !== null ? '원문' : '코드'}
            </button>
          `}
          ${!mobile && canTreeView && markdown === null && !isFolded && html`
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              data-testid="tool-section-tree-toggle"
              aria-pressed=${isTreeView ? 'true' : 'false'}
              onClick=${() => setTreePreKeys((prev) => ({ ...prev, [preKey]: !isTreeView }))}
            >
              ${isTreeView ? '원문' : '트리'}
            </button>
          `}
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            onClick=${() => void handleCopyPre(preKey, text)}
          >
            ${copiedPreKey === preKey ? '복사됨' : '복사'}
          </button>
          ${!mobile && !isFolded && !isTreeView && sourceView === null && isLong && html`
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              onClick=${() => setExpandedPreKeys((prev) => ({ ...prev, [preKey]: !prev[preKey] }))}
            >
              ${isExpandedPre ? '축소' : '전체 높이'}
            </button>
          `}
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            data-testid="tool-section-fold-toggle"
            aria-expanded=${!isFolded ? 'true' : 'false'}
            onClick=${() => setFoldedPreKeys((prev) => ({ ...prev, [preKey]: !isFolded }))}
          >
            ${isFolded ? '펼치기' : '접기'}
          </button>
        </div>
      </div>
      ${isFolded
        ? html`
            <button
              type="button"
              className="spv-collapsed-preview mono"
              data-testid="tool-section-preview"
              onClick=${() => setFoldedPreKeys((prev) => ({ ...prev, [preKey]: false }))}
              title="클릭하여 전체 내용 펼치기"
            >
              <span className="spv-preview-text">${summarizePayloadLine(text, 120)}</span>
              <span className="spv-preview-hint" aria-hidden="true">▾</span>
            </button>
          `
        : markdown !== null
          ? html`
              <${MarkdownContent} text=${markdown} />
              <details open=${isExpandedPre || undefined}>
                <summary>저장 참조</summary>
                ${raw}
              </details>
            `
          : isTreeView
            ? html`
                <${StructuredPayloadView}
                  value=${text}
                  defaultCollapsed=${false}
                  defaultMode="tree"
                  testId="tool-section-tree"
                />
              `
            : sourceView !== null
              ? html`<${KeeperSourcePayload}
                  keeper=${keeper.name}
                  payload=${sourceView}
                  offerOutline=${section === 'result'}
                />`
              : raw}
      ${showPager && html`
        <div className="kp-tool-result-pager" data-testid="tool-result-pager">
          <span className="kp-pill" data-tone="warn">
            ${cachedRes?.loadingMore
              ? `불러오는 중… (${progressText ?? ''})`
              : progressText ?? '일부 표시'}
          </span>
          <div className="kp-block-subactions">
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              disabled=${cachedRes?.loadingMore === true}
              onClick=${() => void loadMoreToolResult(executionId!, 1)}
            >
              더 불러오기 (+16KB)
            </button>
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              disabled=${cachedRes?.loadingMore === true}
              onClick=${() => void loadMoreToolResult(executionId!, TOOL_RESULT_MAX_PAGES_PER_BURST)}
            >
              끝까지 불러오기
            </button>
          </div>
        </div>
      `}
      ${canReadPrivateContent && executionId && cachedRes?.status === 'loaded' && cachedRes.loadMoreError && html`
        <div className="kp-tool-result-error" role="alert" data-testid="tool-result-load-more-error">
          <span>${cachedRes.loadMoreError}</span>
          <div className="kp-block-subactions">
            ${cachedRes.loadMoreConflict
              ? html`
                  <button
                    type="button"
                    className="btn-ghost kp-toggle-btn"
                    onClick=${() => void requestToolResult(executionId, 'explicit')}
                  >
                    처음부터 다시 불러오기
                  </button>
                `
              : html`
                  <button
                    type="button"
                    className="btn-ghost kp-toggle-btn"
                    onClick=${() => void loadMoreToolResult(executionId, 1)}
                  >
                    다시 시도
                  </button>
                  <button
                    type="button"
                    className="btn-ghost kp-toggle-btn"
                    onClick=${() => void requestToolResult(executionId, 'explicit')}
                  >
                    처음부터 다시 불러오기
                  </button>
                `}
          </div>
        </div>
      `}
      </div>
    `
  }

  const renderToolResultStatus = (
    tb: ChatToolBlock,
    cachedRes: ToolResultState | undefined,
    displayArgs: string | undefined,
    displayResult: string | undefined,
    effectiveStatus: string | undefined,
    loadingLabel: string,
    hasInlineSummary: boolean,
  ) => html`
    ${!displayResult && cachedRes?.status === 'loaded' && html`
      <div className="kp-block-status">(빈 출력 · 0 B)</div>
    `}
    ${!displayResult && cachedRes?.status === 'loading' && html`
      <div className="kp-block-status">${loadingLabel}</div>
    `}
    ${!displayResult && cachedRes?.status === 'pending' && html`
      <div className="kp-block-status">
        도구 실행 중 — 결과 준비 대기 중…
        ${canReadPrivateContent && tb.executionId && html`
          ${' '}
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            onClick=${() => void requestToolResult(tb.executionId!, 'explicit')}
          >
            다시 확인
          </button>
        `}
      </div>
    `}
    ${!displayResult && cachedRes?.status === 'unavailable' && html`
      <div className="kp-block-status">${cachedRes.detail}</div>
    `}
    ${!displayResult && cachedRes?.status === 'error' && html`
      <div className="kp-block-status">
        결과 조회 실패 (${cachedRes.detail ?? 'error'})
        ${canReadPrivateContent && tb.executionId && html`
          ${' '}
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            onClick=${() => void requestToolResult(tb.executionId!, 'explicit')}
          >
            ${cachedRes.sourceChanged ? '처음부터 다시 불러오기' : '다시 시도'}
          </button>
        `}
      </div>
    `}
    ${cachedRes?.status === 'loaded' && cachedRes.storedError && html`
      <div className="kp-block-status" role="alert">
        ${cachedRes.storedError}
        ${canReadPrivateContent && tb.executionId && !cachedRes.storedFinal && html`
          ${' '}
          <button
            type="button"
            className="btn-ghost kp-toggle-btn"
            data-testid="tool-result-stored-retry"
            onClick=${() => void requestToolResult(tb.executionId!, 'explicit')}
          >
            다시 시도
          </button>
        `}
      </div>
    `}
    ${!displayResult && !cachedRes && tb.executionId && (canReadPrivateContent
      ? html`
          <div className="kp-block-status">
            <button
              type="button"
              className="btn-ghost kp-toggle-btn"
              onClick=${() => void requestToolResult(tb.executionId!, 'explicit')}
            >
              실행 결과 불러오기
            </button>
          </div>
        `
      : html`
          <div className="kp-block-status" data-testid="chat-tool-result-admin-locked" role="status">
            도구 실행 상세 결과 조회는 관리자 전용입니다.
          </div>
        `)}
    ${!hasInlineSummary && !displayArgs && !displayResult && !cachedRes && !tb.executionId && html`
      <div className="kp-block-status">
        ${tb.progressLabel
          ?? (effectiveStatus === 'running'
            ? '도구 실행 중…'
            : effectiveStatus === 'awaiting_result'
              ? '도구 호출 완료 — 결과 대기 중…'
              : effectiveStatus === 'awaiting_approval'
                ? '운영자 승인 대기 중…'
                : '기록된 입력·결과가 없습니다.')}
      </div>
    `}
  `

  const renderToolCard = (tb: ChatToolBlock, idx: number, keyPrefix: string, parentOpen = true) => {
    const cachedRes = tb.executionId ? toolResultCache[tb.executionId] : undefined
    const cardKey = `${keyPrefix}:tool:${tb.streamKey ?? idx}`
    const isExpanded =
      expandedCardKeys[cardKey]
      ?? (tb.executionId ? expandedCardKeys[`exec:${tb.executionId}`] : undefined)
      ?? (blockPrefs.tools === 'full' || hasConnectorResult(tb))
    renderedOpenRef.current.set(cardKey, isExpanded)
    const displayArgs = tb.args ? (isExpanded ? prettyFormatPayload(tb.args) : tb.args) : undefined
    const displayResult = cachedRes?.status === 'loaded' ? cachedRes.displayContent : tb.result
    const effectiveStatus =
      cachedRes?.status === 'loaded'
        ? (cachedRes.isError ? 'error' : 'completed')
        : tb.status
    const statusMeta = toolStatusMeta(effectiveStatus)
    const delegateInfo = extractDelegateCardInfo({
      ...tb,
      args: tb.args,
      result: displayResult ?? tb.result,
    })

    const handleToggle = (e: SyntheticEvent) => {
      const el = e.currentTarget as HTMLDetailsElement
      // Ignore programmatic `open` attribute sync events (sync in happy-dom / async in browsers)
      // so switching `Tools: summary -> full` never triggers an unbounded fetch storm.
      if (el.open === renderedOpenRef.current.get(cardKey)) return
      renderedOpenRef.current.set(cardKey, el.open)
      setCardExpanded(cardKey, el.open, tb.executionId)
      if (
        el.open
        && canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())
        && tb.executionId
        && (needsOriginal(tb) || readOnOpen(tb))
        && (!cachedRes || cachedRes.status === 'pending' || cachedRes.status === 'error')
      ) {
        void requestToolResult(tb.executionId, 'explicit')
      }
    }

    if (delegateInfo) {
      const actionTitle =
        delegateInfo.kind === 'delegate'
          ? '위임'
          : delegateInfo.kind === 'delegate_status'
            ? '위임 조회'
            : '위임 취소'
      const targetSuffix =
        delegateInfo.targetKeepers.length > 1
          ? ` → @${delegateInfo.targetKeepers[0]} 외 ${delegateInfo.targetKeepers.length - 1}명`
          : delegateInfo.targetKeeper
            ? ` → @${delegateInfo.targetKeeper}`
            : ''
      const delStatus = delegateInfo.delegateState ?? tb.progressLabel ?? statusMeta.label
      const rawDelegatePreview =
        delegateInfo.prompt
        ?? (delegateInfo.operationCount > 1 ? `대상 ${delegateInfo.operationCount}건` : null)
        ?? delegateInfo.operationId
        ?? delStatus
      const preview = summarizeCompact(
        typeof rawDelegatePreview === 'string' && rawDelegatePreview.length > 512
          ? rawDelegatePreview.slice(0, 512)
          : rawDelegatePreview,
        90,
      )
      const hasInlineSummary = Boolean(delegateInfo.prompt || delegateInfo.operationId || delegateInfo.operationCount > 0)
      const rawKey = `${cardKey}:raw`
      const isRawExpanded = expandedCardKeys[rawKey] === true
      renderedOpenRef.current.set(rawKey, isRawExpanded)
      return html`
        <div
          key=${cardKey}
          className="kp-collapsible-shell kp-block-card kp-block-card--delegate"
          data-testid="chat-delegate-card"
        >
          <details
            className="kp-collapsible-details"
            open=${isExpanded}
            onToggle=${handleToggle}
          >
            <summary className="kp-block-summary">
              <span className="kp-pill" data-tone="brass">
                ${actionTitle}${targetSuffix}
              </span>
              <span className="kp-pill" data-tone=${statusMeta.tone}>
                ${delStatus}${tb.duration ? ` · ${tb.duration}` : ''}
              </span>
              <span className="kp-block-preview">${preview}</span>
            </summary>
            <div className="kp-block-content">
              ${delegateInfo.prompt && html`
                <div className="kp-block-sublabel">위임 요청 내용</div>
                <div className="kp-delegate-prompt">${delegateInfo.prompt}</div>
              `}
              <div className="kp-pill-row">
                ${delegateInfo.operationCount > 1 && html`
                  <span className="kp-pill">조회 대상 ${delegateInfo.operationCount}건</span>
                `}
                ${delegateInfo.operationId && html`
                  <span className="kp-pill">op: ${delegateInfo.operationId}</span>
                `}
                ${delegateInfo.artifactCount > 0 && html`
                  <span className="kp-pill">아티팩트 ${delegateInfo.artifactCount}개</span>
                `}
                ${delegateInfo.targetTurnAgeSec !== null && html`
                  <span className="kp-pill" data-tone="warn">상대 턴 경과 ${formatElapsedCompact(delegateInfo.targetTurnAgeSec)}</span>
                `}
              </div>
              ${(displayArgs || displayResult) && html`
                <details
                  key=${rawKey}
                  className="kp-sub-details"
                  open=${isRawExpanded}
                  onToggle=${(e: SyntheticEvent) => {
                    const nextOpen = (e.currentTarget as HTMLDetailsElement).open
                    if (nextOpen === renderedOpenRef.current.get(rawKey)) return
                    renderedOpenRef.current.set(rawKey, nextOpen)
                    setCardExpanded(rawKey, nextOpen)
                  }}
                >
                  <summary className="kp-sub-summary">원본 입출력 (JSON)</summary>
                  <div className="kp-block-content">
                    ${displayArgs && renderToolPreSection('args', '입력 (Args)', displayArgs, `${cardKey}:args`)}
                    ${displayResult && renderToolPreSection('result', '결과 (Result)', displayResult, `${cardKey}:result`, {
                      cachedRes,
                      executionId: tb.executionId,
                    })}
                  </div>
                </details>
              `}
              ${renderToolResultStatus(
                tb,
                cachedRes,
                displayArgs,
                displayResult,
                effectiveStatus,
                '위임 응답 불러오는 중…',
                hasInlineSummary,
              )}
            </div>
          </details>
          ${delegateInfo.targetKeepers.length > 0 && props.onSelectKeeper && html`
            <div className="kp-collapsible-actions">
              ${delegateInfo.targetKeepers.map((target) => html`
                <button
                  key=${target}
                  type="button"
                  className="btn-ghost kp-toggle-btn kp-delegate-jump"
                  aria-label=${`${target} Keeper 대화로 이동`}
                  onClick=${() => props.onSelectKeeper?.(target)}
                >
                  @${target} ↗
                </button>
              `)}
            </div>
          `}
        </div>
      `
    }

    const template = templateFor(tb)
    const preview = !!tb.executionId && (needsOriginal(tb) || (isExpanded && readOnOpen(tb)))
      && cachedRes?.status !== 'loaded'
    const cards = connectorCards.get(tb)
    // Pages of a stored original keep the label of the reference they resolve.
    const reference = cachedRes?.status === 'loaded' && cachedRes.original === 'artifact'
      ? cachedRes.storedLabel
      : cachedRes?.status === 'loaded' && !cachedRes.eof ? undefined : storedResultLabel(displayResult)
    const original = html`
      ${displayArgs && renderToolPreSection('args', '입력 (Args)', displayArgs, `${cardKey}:args`)}
      ${displayResult && renderToolPreSection('result', preview ? '결과 미리보기' : '결과 (Result)', displayResult, `${cardKey}:result`, {
        cachedRes, reference,
        executionId: tb.executionId,
      })}
    `
    const previewText = summarizePayloadLine(displayArgs ?? displayResult ?? tb.progressLabel ?? statusMeta.label, 90)
    return html`
      <details
        key=${cardKey}
        className="kp-block-card kp-block-card--tool"
        data-testid="chat-tool-card"
        open=${isExpanded}
        onToggle=${handleToggle}
      >
        <summary className="kp-block-summary">
          ${template
            ? html`<${ConnectorLabel} service=${template.service} operation=${template.operation} />`
            : html`<span className="kp-pill" data-tone=${statusMeta.tone}><span className="kp-tool-kind">도구 · </span>${tb.name}</span>`}
          <span className="kp-pill" data-tone=${statusMeta.tone}>
            ${tb.progressLabel ?? statusMeta.label}${tb.duration ? ` · ${tb.duration}` : ''}
          </span>
          <span className="kp-block-preview">${template ? tb.name : previewText}</span>
        </summary>
        <div className="kp-block-content">
          ${parentOpen && cards && isExpanded
            ? html`<${ConnectorOutput} ...${cards} inChat=${true} originalLabel=${reference} attachments=${tb.attachments}>${original}<//>`
            : original}
          ${parentOpen && !(cards?.result?.kind === 'attachments' && isExpanded) && tb.attachments && tb.attachments.length > 0 && html`
            <${AttachmentGallery}
              attachments=${tb.attachments}
              workspaceEpoch=${currentSessionEpoch()}
              compact=${true}
            />
          `}
          ${renderToolResultStatus(
            tb,
            cachedRes,
            displayArgs,
            preview ? undefined : displayResult,
            effectiveStatus,
            '결과 불러오는 중…',
            false,
          )}
        </div>
      </details>
    `
  }

  const lastVisible = visibleEntries[visibleEntries.length - 1]?.msg
  const liveSig = showLiveTurnCard
    ? `live:${effectivePreview?.revision ?? 0}:${effectivePreview?.text_tail.length ?? 0}:${liveToolName ?? ''}`
    : ''
  const mediaSig = [
    ...(lastVisible?.retainedImages?.map((image) => image.path) ?? []),
    ...(lastVisible?.attachments?.map((att) => att.attachment_id || att.url) ?? []),
  ].join(',')
  const tailSig = lastVisible
    ? `${visibleEntries.length}:${lastVisible.id}:${lastVisible.content.length}:${lastVisible.thinking?.length ?? 0}:${lastVisible.toolCalls?.length ?? 0}:${lastVisible.deliveryState ?? ''}:${lastVisible.errorDetail ?? ''}:${mediaSig}:${liveSig}`
    : `${visibleEntries.length}:empty:${liveSig}`

  useLayoutEffect(() => {
    const el = chatListRef.current
    if (!el) return

    // Preserve exact viewport anchor when older history pages are prepended
    const anchor = pendingPrependAnchorRef.current
    if (anchor) {
      pendingPrependAnchorRef.current = null
      const delta = el.scrollHeight - anchor.prevScrollHeight
      el.scrollTop = anchor.prevScrollTop + Math.max(0, delta)
      prevTailSigRef.current = tailSig
      return
    }

    const tailChanged = tailSig !== prevTailSigRef.current
    prevTailSigRef.current = tailSig

    if (forceScrollBottomRef.current) {
      if (visibleEntries.length > 0 || !(loadingHistory || isSwitchingKeeper)) {
        forceScrollBottomRef.current = false
        scrollToBottom('auto')
      }
      return
    }

    if (!tailChanged) return

    if (stickToBottomRef.current) {
      scrollToBottom('auto')
    } else if (visibleEntries.length > 0) {
      setUnseenBelowCount((c) => c + 1)
    }
  }, [tailSig, loadingHistory, isSwitchingKeeper, visibleEntries.length, scrollToBottom])

  // On a phone the toolbar is the first row of the history, so the messages
  // keep the screen and the earlier ones load from where they would appear.
  const chatToolbar = html`
        <div className="kp-chat-toolbar">
          <div className="kp-pill-row">
            <${PopoverMenu}
              triggerLabel=${`표시 ▾`}
              triggerClassName="btn-ghost kp-toggle-btn"
              triggerTestId="chat-display-menu"
              popoverTestId="chat-display-popover"
              ariaLabel="채팅 블록 표시 설정"
              triggerTitle=${`추론: ${thinkingModeLabel(blockPrefs.thinking)} · 도구: ${toolsModeLabel(blockPrefs.tools)} · 메모리·내부: ${internalModeLabel(blockPrefs.internal)} · 캐시 적중률: ${internalModeLabel(blockPrefs.cacheHit)} · 방송: ${internalModeLabel(blockPrefs.broadcast)}`}
              closeOnSelect=${false}
              items=${[
                {
                  id: 'thinking',
                  testId: 'chat-toggle-thinking',
                  label: `추론: ${thinkingModeLabel(blockPrefs.thinking)}`,
                  shortcut: 'Alt+T',
                  onSelect: () => updateBlockPrefs((cur) => ({ ...cur, thinking: nextThinkingMode(cur.thinking) })),
                },
                {
                  id: 'tools',
                  testId: 'chat-toggle-tools',
                  label: `도구: ${toolsModeLabel(blockPrefs.tools)}`,
                  onSelect: () => updateBlockPrefs((cur) => ({ ...cur, tools: nextToolsMode(cur.tools) })),
                },
                {
                  id: 'internal',
                  testId: 'chat-toggle-internal',
                  label: `메모리·내부: ${internalModeLabel(blockPrefs.internal)}${hiddenInternalCount > 0 ? ` (${hiddenInternalCount})` : ''}`,
                  onSelect: () => updateBlockPrefs((cur) => ({ ...cur, internal: nextInternalMode(cur.internal) })),
                },
                {
                  id: 'cacheHit',
                  testId: 'chat-toggle-cache-hit',
                  label: `캐시 적중률: ${internalModeLabel(blockPrefs.cacheHit)}`,
                  onSelect: () => updateBlockPrefs((cur) => ({ ...cur, cacheHit: nextInternalMode(cur.cacheHit) })),
                },
                {
                  id: 'broadcast',
                  testId: 'chat-toggle-broadcast',
                  label: `방송: ${internalModeLabel(blockPrefs.broadcast)}${broadcastHiddenTotal > 0 ? ` (${broadcastHiddenTotal})` : ''}`,
                  onSelect: toggleBroadcasts,
                },
              ]}
            />
            ${hasMore && html`
              <button type="button" className="btn-ghost" disabled=${loadingHistory} onClick=${() => void handleLoadEarlier()}>
                이전 대화 불러오기
              </button>
            `}
          </div>
          ${!mobile && html`
            <div className="kp-pill-row">
              <button
                type="button"
                className="btn-ghost"
                aria-pressed=${btwOpen ? 'true' : 'false'}
                onClick=${() => setBtwOpen((v) => !v)}
              >
                /btw 사이드 질의
              </button>
              <button
                type="button"
                className="btn-ghost"
                aria-pressed=${companionOpen ? 'true' : 'false'}
                onClick=${toggleCompanion}
              >
                ${companionOpen ? 'Debug 닫기 (⌘.)' : 'Debug 열기 (⌘.)'}
              </button>
            </div>
          `}
        </div>
  `

  return html`
    <div
      ref=${chatShellRef}
      className="kp-chat-shell"
      data-companion-open=${sidePanelOpen ? 'true' : 'false'}
      data-reply-evidence-open=${activeReplyEvidence !== null ? 'true' : undefined}
      data-companion-resizable="true"
      style=${sidePanelOpen ? { '--kp-companion-w': `${companionWidth}px` } : undefined}
    >
      <div className="kp-chat-main">
        ${!mobile && chatToolbar}

        ${historyError && html`<div className="ap-error" role="alert">${historyError}</div>`}
        ${autonomous?.error && html`<div className="ap-error" role="alert">자율 턴 기록을 읽지 못했습니다: ${autonomous.error}</div>`}

        <div className="kp-chat-stage">
          <div
            ref=${chatListRef}
            className="kp-chat-list"
            role="log"
            aria-label="Keeper 대화 기록"
            onScroll=${handleChatScroll}
          >
            ${mobile && chatToolbar}
            <div className="kp-chat-feed" ref=${chatFeedRef}>
            ${(loadingHistory || isSwitchingKeeper) && scopedMessages.length === 0
              ? html`<div className="kp-empty">대화 기록 불러오는 중…</div>`
              : displayItems.length === 0 && !showLiveTurnCard
                ? html`<div className="kp-empty">${scopedMessages.length > 0 ? '현재 블록 필터에 표시할 메시지가 없습니다.' : `${keeper.name}과(와) 대화를 시작하세요.`}</div>`
                : displayItems.map((item) => {
                    if (item.kind === 'tool_group') {
                      if (item.toolBlocks.length === 1) {
                        const singleEntry = item.entries[0]!
                        return html`
                          <div key=${item.id} className="kp-activity-single" data-testid="chat-tool-single">
                            ${renderToolCard(singleEntry.blocks.toolBlocks[0]!, 0, singleEntry.msg.id)}
                          </div>
                        `
                      }
                      const isGroupExpanded = toolGroupOpen(item.id, item.toolBlocks)
                      renderedOpenRef.current.set(item.id, isGroupExpanded)
                      return html`
                        <div
                          key=${item.id}
                          className="kp-collapsible-shell kp-activity-group"
                          data-testid="chat-tool-group"
                        >
                          <details
                            className="kp-collapsible-details"
                            open=${isGroupExpanded}
                            onToggle=${(e: SyntheticEvent) => {
                              const nextOpen = (e.currentTarget as HTMLDetailsElement).open
                              if (nextOpen === renderedOpenRef.current.get(item.id)) return
                              renderedOpenRef.current.set(item.id, nextOpen)
                              setCardExpanded(item.id, nextOpen)
                            }}
                          >
                            <summary className="kp-activity-group-summary">
                              <span className="kp-pill" data-tone="info">도구 활동 · ${item.toolBlocks.length}건</span>
                              <span className="kp-block-preview">${item.toolSummary}</span>
                            </summary>
                            <div className="kp-hierarchy-rail">
                              ${item.entries.flatMap((entry) =>
                                entry.blocks.toolBlocks.map((tb, tbIdx) => renderToolCard(tb, tbIdx, entry.msg.id, isGroupExpanded)),
                              )}
                            </div>
                          </details>
                          ${item.delegateTargets.length > 0 && props.onSelectKeeper && html`
                            <div className="kp-collapsible-actions">
                              ${item.delegateTargets.map((target) => html`
                                <button
                                  key=${target}
                                  type="button"
                                  className="btn-ghost kp-toggle-btn kp-delegate-jump"
                                  aria-label=${`${target} Keeper 대화로 이동`}
                                  onClick=${() => props.onSelectKeeper?.(target)}
                                >
                                  @${target} ↗
                                </button>
                              `)}
                            </div>
                          `}
                        </div>
                      `
                    }

                    const { msg, blocks } = item.entry
                    const timeLabel = formatChatTime(msg.ts)
                    const surfaceLabel = msg.surface ? formatChatSurfaceLabel(msg.surface) : null
                    const turnCacheHit = msg.role === 'assistant' && msg.turnRef ? (turnCacheHits.get(msg.turnRef) ?? null) : null
                    // An operator's reply ran no turn, so it has no evidence to open.
                    const canOpenReplyEvidence = canReadPrivateContent && msg.role === 'assistant' && blocks.bodyText.trim().length > 0
                      && msg.deliveryProvenance?.delivery_key.kind !== 'operator_reply'
                      && (msg.kind === undefined || msg.kind === 'chat' || msg.kind === 'autonomous')
                      && (msg.deliveryState === undefined || msg.deliveryState === 'Delivered' || msg.deliveryState === 'Cut_recovered')
                      && !msg.errorDetail
                    const isEvidenceOpen = evidenceMessageId === msg.id
                    const showThinking = Boolean(blocks.thinkingText && blockPrefs.thinking !== 'hidden')
                    const showTools = blocks.toolBlocks.length > 0 && blockPrefs.tools !== 'hidden'
                    const showMemory = blocks.memoryItems.length > 0 && blockPrefs.internal === 'shown'
                    const showAutonomous = blocks.autonomousSummary !== null && blockPrefs.internal === 'shown'
                    const hasTraceRail = showThinking || showTools || showMemory || showAutonomous
                    const hasInFlightTool = blocks.toolBlocks.some(
                      (tb) => tb.status === 'running' || tb.status === 'awaiting_result' || tb.status === 'awaiting_approval',
                    )
                    const thinkingKey = `${msg.id}:thinking`
                    const isThinkingOpen = expandedThinkingKeys[thinkingKey] ?? (blockPrefs.thinking === 'expanded')
                    renderedOpenRef.current.set(thinkingKey, isThinkingOpen)
                    const turnGroupKey = `turn-tools:${msg.id}`
                    if (hasInFlightTool) autoOpenedGroupsRef.current.add(turnGroupKey)
                    const isTurnGroupOpen = toolGroupOpen(turnGroupKey, blocks.toolBlocks)
                    renderedOpenRef.current.set(turnGroupKey, isTurnGroupOpen)

                    const deliveryLabel = deliveryBadgeLabel(msg.deliveryState)
                    return html`
                      <article key=${msg.id} className="kp-msg" data-role=${msg.role} data-delivery-state=${msg.deliveryState}>
                        <div className="kp-msg-head">
                          <span>
                            ${formatChatSpeakerLabel(
                              msg,
                              keeper.name,
                              blocks.autonomousSummary,
                              blocks.memoryItems.length > 0 && blocks.bodyText.length === 0,
                            )}
                          </span>
                          <div className="kp-pill-row">
                            ${timeLabel && html`<time className="kp-msg-time tnum">${timeLabel}</time>`}
                            ${blockPrefs.cacheHit === 'shown' && turnCacheHit && html`
                              <button
                                type="button"
                                className="kp-turn-cache-trigger"
                                data-testid="chat-turn-cache-hit"
                                title=${formatTurnCacheHitTooltip(turnCacheHit)}
                                aria-label=${`${formatTurnCacheHitTooltip(turnCacheHit)} — 클릭하여 Debug Context에서 이 턴의 캐시 상세 보기`}
                                onClick=${() => {
                                  if (msg.turnRef) openCompanionForTurn(msg.turnRef)
                                  else setCompanionOpen(true)
                                }}
                              >
                                <span className="kp-pill" data-tone=${turnCacheHitPillTone(turnCacheHit.hitPct)}>
                                  ${formatTurnCacheHitChipLabel(turnCacheHit)}
                                </span>
                              </button>
                            `}
                            ${surfaceLabel && html`
                              <span className="kp-pill" data-tone="info">${surfaceLabel}</span>
                            `}
                            ${msg.runtimeAttempt && runtimeAttemptLabel(msg.runtimeAttempt, names) && html`
                              <span className="kp-pill" data-tone="info" data-testid="chat-runtime-attempt">
                                ${runtimeAttemptLabel(msg.runtimeAttempt, names)}
                              </span>
                            `}
                            ${deliveryLabel && html`
                              <span className="kp-pill" data-tone=${deliveryBadgeTone(msg.deliveryState)}>
                                ${deliveryLabel}
                              </span>
                            `}
                            ${canOpenReplyEvidence && html`
                              <button
                                type="button"
                                className="kp-reply-evidence-trigger"
                                data-testid="chat-reply-evidence"
                                ref=${isEvidenceOpen ? replyEvidenceTrigger : undefined}
                                aria-expanded=${isEvidenceOpen}
                                aria-controls=${isEvidenceOpen ? replyEvidenceId : undefined}
                                onClick=${() => {
                                  if (isEvidenceOpen) {
                                    closeReplyEvidence()
                                    return
                                  }
                                  const turnRef = msg.turnRef ?? null
                                  const operationId = msg.replyOperationId ?? msg.operationId
                                  let target: ReplyEvidenceTarget = { kind: 'turn', turnRef }
                                  if (msg.deliveryProvenance?.transcript_slot.kind === 'terminal_result') {
                                    target = { kind: 'reply', replyId: msg.id, turnRef }
                                  } else if (msg.deliveryProvenance === undefined && operationId !== undefined) {
                                    target = { kind: 'pending', operationId, turnRef }
                                  }
                                  closeCompanion()
                                  setReplyEvidence({
                                    keeperName: keeper.name,
                                    epoch: discordEpoch,
                                    messageId: msg.id,
                                    target,
                                    preview: summarizeCompact(blocks.bodyText, 200),
                                    time: chatInstant(msg.ts),
                                  })
                                }}
                              >
                                답변의 근거
                              </button>
                            `}
                            ${discordOperator && msg.discordReplyOrigin && html`
                              <button type="button" className="btn-ghost"
                                aria-expanded=${discordReplyId === msg.id ? 'true' : 'false'}
                                onClick=${(event: ReactMouseEvent) => {
                                  discordReplyTrigger.current = event.currentTarget as HTMLButtonElement
                                  setDiscordReplyId(id => id === msg.id ? null : msg.id)
                                }}>
                                Discord 답장
                              </button>
                            `}
                            ${canReadPrivateContent && msg.cutStream && msg.operationId && html`
                              <button
                                type="button"
                                className="btn-ghost"
                                onClick=${() => void handleRecoverCut(msg.id, msg.operationId!)}
                              >
                                ${pendingStreamSubmissions.has(msg.operationId) ? '전송 상태 확인' : '저널 복구'}
                              </button>
                            `}
                          </div>
                        </div>

                        ${hasTraceRail && html`
                          <div className="kp-turn-trace" data-testid="chat-turn-trace">
                            ${showThinking && html`
                              <details
                                key=${thinkingKey}
                                className="kp-block-card kp-msg-thinking"
                                data-testid="chat-thinking-card"
                                open=${isThinkingOpen}
                                onToggle=${(e: SyntheticEvent) => {
                                  const nextOpen = (e.currentTarget as HTMLDetailsElement).open
                                  if (nextOpen === renderedOpenRef.current.get(thinkingKey)) return
                                  renderedOpenRef.current.set(thinkingKey, nextOpen)
                                  setExpandedThinkingKeys((prev) =>
                                    prev[thinkingKey] === nextOpen ? prev : { ...prev, [thinkingKey]: nextOpen },
                                  )
                                }}
                              >
                                <summary className="kp-block-summary">
                                  <span>추론 (Thinking)</span>
                                  <span className="kp-block-preview">${summarizeCompact(blocks.thinkingText, 80)}</span>
                                </summary>
                                <${MarkdownContent} class="kp-block-content" text=${blocks.thinkingText} streaming=${msg.deliveryState === 'Streaming'} />
                              </details>
                            `}

                            ${showTools && (blocks.toolBlocks.length === 1
                              ? html`
                                  <div className="kp-block-stack">
                                    ${renderToolCard(blocks.toolBlocks[0]!, 0, msg.id)}
                                  </div>
                                `
                              : html`
                                  <details
                                    key=${turnGroupKey}
                                    className="kp-tool-subgroup"
                                    data-testid="chat-turn-tool-group"
                                    open=${isTurnGroupOpen}
                                    onToggle=${(e: SyntheticEvent) => {
                                      const nextOpen = (e.currentTarget as HTMLDetailsElement).open
                                      if (nextOpen === renderedOpenRef.current.get(turnGroupKey)) return
                                      renderedOpenRef.current.set(turnGroupKey, nextOpen)
                                      setCardExpanded(turnGroupKey, nextOpen)
                                    }}
                                  >
                                    <summary className="kp-block-summary">
                                      <span className="kp-pill" data-tone=${hasInFlightTool ? 'brass' : 'info'}>
                                        도구 실행 · ${blocks.toolBlocks.length}건
                                      </span>
                                      ${hasInFlightTool && html`
                                        <span className="kp-pill" data-tone="brass">진행 중</span>
                                      `}
                                      <span className="kp-block-preview">${summarizeToolHistogram(blocks.toolBlocks)}</span>
                                    </summary>
                                    <div className="kp-hierarchy-rail">
                                      ${blocks.toolBlocks.map((tb, idx) => renderToolCard(tb, idx, msg.id, isTurnGroupOpen))}
                                    </div>
                                  </details>
                                `)}

                            ${showMemory && html`
                              <details key=${`${msg.id}:memory`} className="kp-block-card kp-block-card--memory" data-testid="chat-memory-card">
                                <summary className="kp-block-summary">
                                  <span className="kp-pill" data-tone="brass">메모리 회상 (${blocks.memoryItems.length})</span>
                                  <span className="kp-block-preview">${summarizeCompact(blocks.memoryItems[0], 90)}</span>
                                </summary>
                                <ul className="kp-block-list">
                                  ${blocks.memoryItems.map((item, idx) => html`<li key=${idx}><${MarkdownContent} text=${item} /></li>`)}
                                </ul>
                              </details>
                            `}

                            ${showAutonomous && html`
                              <details key=${`${msg.id}:autonomous`} className="kp-block-card kp-block-card--auto" data-testid="chat-autonomous-card">
                                <summary className="kp-block-summary">
                                  <span className="kp-pill" data-tone="warn">자율 턴 (Autonomous)</span>
                                  <span className="kp-block-preview">${blocks.autonomousSummary}</span>
                                </summary>
                                ${blocks.autonomousDetails && html`
                                  <${StructuredPayloadView}
                                    value=${blocks.autonomousDetails}
                                    label="자율 턴 상세"
                                    testId="chat-autonomous-details"
                                  />
                                `}
                              </details>
                            `}
                          </div>
                        `}

                        ${(blocks.bodyText || msg.deliveryState === 'Streaming' || msg.deliveryState === 'Pending_processing') && html`
                          ${blocks.bodyText
                            ? html`<${MarkdownContent} class="kp-msg-body" text=${blocks.bodyText} streaming=${msg.deliveryState === 'Streaming'} linkPreviews />`
                            : (!showLiveTurnCard && openWork !== null && openWork.length > 0)
                              ? null
                              : html`<div className="kp-msg-body">${msg.deliveryState === 'Pending_processing' ? '요청 처리 준비 중…' : '응답 생성 중…'}</div>`}
                          ${!showLiveTurnCard && (msg.deliveryState === 'Streaming' || msg.deliveryState === 'Pending_processing') && openWork !== null && openWork.length > 0 && html`
                            <${OpenWorkRows} activities=${openWork} live=${turnAnimating} />
                          `}
                        `}
                        ${(() => {
                          const displayAttachments = entryDisplayAttachments(msg)
                          if (displayAttachments.length === 0) return null
                          const attEpoch = msg.retainedImages?.[0]?.workspaceEpoch ?? currentSessionEpoch()
                          return html`
                            <${AttachmentGallery}
                              attachments=${displayAttachments}
                              workspaceEpoch=${attEpoch}
                            />
                          `
                        })()}
                        ${msg.providerRetry && html`
                          <div className="kp-stream-notice" data-kind="retry" role="status">
                            ${providerRetryLabel(msg.providerRetry, names)}
                          </div>
                        `}
                        ${msg.streamNotices?.map((notice, index) => html`
                          <div className="kp-stream-notice" data-kind=${notice.kind} key=${`notice:${index}`}
                            role=${notice.kind === 'protocol_error' ? 'alert' : 'status'}>
                            <strong>${streamNoticePrefix(notice.kind)}</strong> ${notice.text}
                          </div>
                        `)}
                        ${msg.errorDetail && html`<div className="ap-error">${msg.errorDetail}</div>`}
                        ${discordOperator && msg.discordReplyOrigin && discordReplyId === msg.id && html`
                          <${DiscordReplyPanel}
                            key=${JSON.stringify([discordOperator, msg.id])}
                            target=${{ keeperName: keeper.name, chatId: msg.id, origin: msg.discordReplyOrigin }}
                            authority=${discordOperator}
                            originLabel=${surfaceLabel ?? undefined}
                            onClose=${() => {
                              setDiscordReplyId(null)
                              discordReplyTrigger.current?.focus()
                            }} />
                        `}
                      </article>
                    `
                  })}

            ${showLiveTurnCard && html`
              <section className="kp-live-turn-card" data-testid="chat-live-turn-card">
                <div className="kp-msg-head">
                  <div className="kp-pill-row">
                    <span className="kp-pill" data-tone="brass" title=${effectivePreview?.status_text || undefined}>${liveTurnLaneLabel}</span>
                    ${liveTurnRuntime && html`<span className="kp-pill" data-testid="chat-turn-runtime">${callWords(names, liveTurnRuntime)}</span>`}
                  </div>
                </div>
                <div className="kp-hierarchy-rail">
                  ${lastToolPill && html`
                    <div className="kp-pill-row">
                      <span className="kp-pill" data-tone="info">${lastToolPill}</span>
                    </div>
                  `}
                  ${cardDoing && html`
                    <div className="kp-live-turn-status" data-testid="chat-turn-doing" data-tone=${cardDoing.tone}>${cardDoing.phrase}</div>
                  `}
                  ${openWork !== null && openWork.length > 0 && html`
                    <${OpenWorkRows} activities=${openWork} live=${turnAnimating} />
                  `}
                  ${failureLine && html`
                    <div className="kp-live-turn-status" data-testid="chat-turn-failure" data-tone=${attemptFailed ? 'bad' : undefined}>${failureLine}</div>
                  `}
                  ${effectivePreview?.text_tail && html`
                    <div className="kp-live-turn-tail">… ${effectivePreview.text_tail}</div>
                  `}
                </div>
              </section>
            `}
            </div>
          </div>
          ${!isNearBottom && (visibleEntries.length > 0 || showLiveTurnCard) && html`
            <button
              type="button"
              className="kp-scroll-bottom-btn"
              data-testid="chat-scroll-bottom"
              data-has-unseen=${unseenBelowCount > 0 ? 'true' : 'false'}
              onClick=${() => scrollToBottom('smooth')}
            >
              ${unseenBelowCount > 0 ? '↓ 새 응답 보기' : '↓ 맨 아래로'}
            </button>
          `}
        </div>

        ${showWaitingStrip && waitingInventory && html`
          <${KeeperWaitingStrip} inventory=${waitingInventory} nowUnix=${Date.now() / 1000} />
        `}

        ${(queuedOps.length > 0 || queue?.kind === 'error') && html`
          <${KeeperChatQueueStrip}
            key=${`${discordEpoch}:${keeper.name}`}
            keeperName=${keeper.name}
            queuedOps=${queuedOps}
            queueState=${!queue ? 'loading' : queue.kind}
            refreshing=${(queue?.kind === 'ready' && queue.refreshing === true) || (queue?.kind === 'error' && queue.retrying === true)}
            mutating=${queueMutating}
            errorMessage=${queue?.kind === 'error' ? queue.message : undefined}
            mutationError=${queueMutationError}
            canAdminLocalChat=${canRunQueuedNext}
            onRefresh=${() => {
              setQueueMutationError(null)
              retryQueueRef.current()
            }}
            onRunNext=${(id: string) => void updateQueueOperation(id, runQueuedChatOperationNext)}
            onMoveToEnd=${(id: string) => void updateQueueOperation(id, moveQueuedChatOperationToEndApi)}
            onCancel=${(id: string) => void updateQueueOperation(id, cancelQueuedChatOperation)}
          />
        `}

        ${btwOpen && html`
          <section className="kp-btw-box" aria-label="/btw 사이드 질의">
            <div className="kp-card-head">
              <h3>/btw Ephemeral Side-Query</h3>
              <button type="button" className="btn-ghost" onClick=${() => setBtwOpen(false)}>닫기</button>
            </div>
            <div className="kp-lifecycle-bar">
              <input
                type="text"
                className="kp-input"
                placeholder="임시 사이드 질문을 입력하세요…"
                value=${btwInput}
                onInput=${(e: SyntheticEvent) => setBtwInput((e.currentTarget as HTMLInputElement).value)}
                onKeyDown=${(e: ReactKeyboardEvent) => {
                  if (isImeComposing(e)) return
                  if (e.key === 'Escape') {
                    e.preventDefault()
                    e.stopPropagation()
                    setBtwOpen(false)
                    return
                  }
                  if (e.key === 'Enter') {
                    e.preventDefault()
                    if (btw.status === 'streaming' || !btwInput.trim()) return
                    const q = btwInput
                    setBtwInput('')
                    void runBtwQuery(q)
                  }
                }}
              />
              <button
                type="button"
                className="btn-primary"
                disabled=${btw.status === 'streaming'}
                onClick=${() => {
                  const q = btwInput
                  setBtwInput('')
                  void runBtwQuery(q)
                }}
              >
                질의
              </button>
            </div>
            ${btw.status !== 'idle' && html`
              <div className="kp-msg-body">
                <strong>Q:</strong>
                <${MarkdownContent} text=${btw.prompt} />
                ${btw.reply
                  ? html`<${MarkdownContent} text=${btw.reply} streaming=${btw.status === 'streaming'} linkPreviews />`
                  : btw.status === 'streaming' && html`<div>응답 수신 중…</div>`}
                ${btw.error && html`<div className="ap-error">${btw.error}</div>`}
              </div>
            `}
          </section>
        `}

        <!-- Hermes-style Composer Footer -->
        <${AttachmentComposer}
          className="kp-composer"
          items=${composerAttachments}
          onChange=${setComposerAttachments}
          disabled=${!canAttach}
          showTrigger=${false}
          pickerRef=${openAttachmentPickerRef}
          onError=${(message: string) => setHistoryError(message)}
        >
          <${KeeperChatApprovals}
            key=${`approvals:${discordEpoch}:${keeper.name}`}
            keeperName=${keeper.name}
            draft=${draft}
            handleRef=${approvalsRef}
          />
          ${hasTurnObservation && html`
            <div className="kp-turn-progress">
              <div className="kp-turn-progress-active" data-tone=${liveTurnTone} data-live=${turnLive ? 'true' : 'false'}>
                ${turnAnimating && html`<span className="kp-live-dot" aria-hidden="true"></span>`}
                <span className="kp-turn-progress-line">
                  <span role="status">
                    <strong>${progressLabel}</strong>
                    ${liveTurnDoing && (!turnLive || turnAnimating) && html`<span> · ${liveTurnDoing.phrase}</span>`}
                  </span>
                  ${liveTurnDoing && liveTurnDoing.sinceUnix !== null && turnAnimating && html`
                    <span> · </span><${OpenWorkSince} sinceUnix=${liveTurnDoing.sinceUnix} />
                  `}
                  <span> · ${liveTurnLaneLabel}</span>
                  ${turnStartedAt !== null && turnObservedAt !== undefined && html`
                    <span> </span><${KeeperTurnElapsed} key=${activeTurn?.owner_key ?? activeTurn?.turn_ref ?? activeTurn?.started_at_unix} startedAt=${turnStartedAt} observedAt=${turnObservedAt} live=${turnAnimating} />
                  `}
                </span>
              </div>
            </div>
          `}

          <textarea
            ref=${composerRef}
            className="kp-textarea"
            rows=${mobile ? 1 : 3}
            placeholder=${mobile ? '메시지' : `${keeper.name}에게 메시지 입력…`}
            aria-label="Keeper 채팅 입력"
            value=${draft}
            onInput=${(e: SyntheticEvent) => setDraft((e.currentTarget as HTMLTextAreaElement).value)}
            onKeyDown=${handleComposerKeyDown}
          />

          <div className="kp-composer-footer">
            <div className="kp-composer-meta">
              <!-- Circular SVG Context Ring % (zero inline HTML style) -->
              <span className="kp-ctx-ring" title=${formatContextDetail(keeper).tooltip}>
                <svg className="kp-ring-svg" viewBox="0 0 22 22" aria-hidden="true">
                  <circle className="kp-ring-track" cx="11" cy="11" r="8.5" />
                  <circle
                    className="kp-ring-fill"
                    data-tone=${ringTone}
                    cx="11"
                    cy="11"
                    r="8.5"
                    strokeDasharray=${RING_CIRCUMFERENCE.toFixed(2)}
                    strokeDashoffset=${ringOffset.toFixed(2)}
                  />
                </svg>
                <span className=${mobile ? 'sr-only' : undefined}>Ctx ${ctxObs.kind === 'value' ? formatContextDetail(keeper).label : formatObserved(ctxObs, (v) => `${v}%`)}</span>
              </span>

              ${canAttach && html`
                <button
                  type="button"
                  className=${mobile ? 'btn-ghost btn-icon' : 'btn-ghost'}
                  aria-label=${mobile ? '첨부' : undefined}
                  onClick=${() => openAttachmentPickerRef.current?.()}
                >
                  ${mobile ? html`<${ShellIcon} name="plus" size=${22} />` : '첨부'}
                </button>
              `}
              ${canTranscribeVoice && composerScope !== null && html`
                <${VoiceInput}
                  key=${composerScope}
                  onTranscript=${(text: string) =>
                    setDraft(current => current.trim() ? `${current.trim()} ${text}` : text)}
                />
              `}
            </div>

            <div className="kp-composer-actions">
              <button
                type="button"
                className=${mobile ? 'btn-primary btn-icon kp-composer-send' : 'btn-ghost'}
                disabled=${composerSubmitDisabled}
                title="턴이 돌고 있으면 끝난 뒤 보냅니다."
                aria-label=${mobile ? '보내기' : undefined}
                aria-keyshortcuts=${composerSubmitDisabled ? undefined : 'Enter'}
                onClick=${() => void submitMessage('queue')}
              >
                ${mobile ? html`<${ShellIcon} name="send" size=${20} />` : '보내기 ↵'}
              </button>
              ${(!mobile || turnLive) && html`
                <button
                  type="button"
                  className=${mobile ? 'btn-ghost' : 'btn-primary'}
                  disabled=${composerSubmitDisabled}
                  title="돌고 있는 턴을 끊어 보고 보냅니다. 끊지 못하면 차례를 기다립니다."
                  aria-keyshortcuts=${composerSubmitDisabled ? undefined : 'Meta+Enter Control+Enter'}
                  onClick=${() => void submitMessage('steer')}
                >
                  ${mobile ? '끼어들기' : '끼어들기 ⌘↵'}
                </button>
              `}
            </div>
          </div>
        <//>
      </div>

      ${sidePanelOpen && html`
        <${SplitHandle}
          id="keeper-debug-companion"
          orientation="vertical"
          reverse=${true}
          value=${companionWidth}
          defaultSize=${380}
          min=${280}
          max=${680}
          cssVar="--kp-companion-w"
          targetRef=${chatShellRef}
          onChange=${setCompanionWidth}
          label="Debug 패널 너비 조절"
          className="kp-companion-split-handle"
          testId="keeper-companion-split-handle"
        />
      `}
      ${activeReplyEvidence !== null && html`
        <${ErrorBoundary} label="답변의 근거" fallback=${() => html`
          <aside className="kp-companion">
            <div className="kp-companion-head">
              <span role="alert">답변의 근거를 불러오지 못했습니다.</span>
              <button type="button" className="btn-ghost" onClick=${closeReplyEvidence}>닫기</button>
            </div>
          </aside>
        `}>
          <${Suspense} fallback=${html`
            <aside className="kp-companion" role="status">
              <div className="kp-companion-head">답변의 근거 불러오는 중…</div>
            </aside>
          `}>
            <${LazyKeeperReplyEvidence}
              key=${activeReplyEvidence.messageId}
              id=${replyEvidenceId}
              keeperName=${activeReplyEvidence.keeperName}
              target=${activeReplyEvidence.target}
              replyPreview=${activeReplyEvidence.preview}
              replyTime=${activeReplyEvidence.time}
              onClose=${closeReplyEvidence}
              onOpenSourceTurn=${canTokenReadChat ? openCompanionForTurn : undefined}
            />
          </${Suspense}>
        </${ErrorBoundary}>
      `}
      ${companionOpen && html`
        <${ErrorBoundary} label="Keeper Debug" fallback=${() => html`
          <aside className="kp-companion" aria-label="Debug Companion (⌘.)">
            <div className="kp-companion-head">
              <span role="alert">Debug 패널을 불러오지 못했습니다.</span>
              <button type="button" className="btn-ghost" onClick=${closeCompanion}>닫기</button>
            </div>
          </aside>
        `}>
          <${Suspense} fallback=${html`
            <aside className="kp-companion" role="status">
              <div className="kp-companion-head">Debug 불러오는 중…</div>
            </aside>
          `}>
            <${LazyKeeperDebugCompanion}
              keeperName=${keeper.name}
              ownership=${keeper.ownership}
              focusTurn=${companionFocusTurn}
              onClose=${closeCompanion}
              onInspect=${props.onInspect}
              onMutated=${props.onMutated}
            />
          </${Suspense}>
        </${ErrorBoundary}>
      `}
    </div>
  `
}
