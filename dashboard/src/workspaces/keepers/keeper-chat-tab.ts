/**
 * Entity Tab 1: `Chat` (`/keepers/:name/chat`)
 *
 * - `Origin_bare` live AG-UI SSE transcript (`POST /api/v1/keepers/chat/stream`),
 *   paginated history (`/keepers/:k/chat/history/page`), autonomous turns while
 *   「메모리·내부」 is shown (`/keepers/:k/chat/history`), cut-reply journal recovery
 *   (`/keepers/:k/chat/events`), explicit delivery states
 *   (`Queued | Sending | Pending_processing | Confirming_delivery | Streaming | Delivered | Cut_recovered | Failed`).
 * - The composer groups the context gauge, attachments, return to latest,
 *   `Enter` Queue and `⌘↵` Steer (interrupts the running turn).
 * - Opens the Debug Companion on demand (`⌘.`).
 */

import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type RefObject,
} from 'react'
import { defaultRangeExtractor, type Range } from '@tanstack/virtual-core'
import type { WorkspaceInspectPayload } from '../types'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { useVirtualList } from '../../components/primitives/virtual-list'
import { useVirtualRowPins, VirtualRowPinProvider } from '../../components/primitives/virtual-row-pin'
import { authSession, canAccessAdmin, currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import { html } from '../../lib/html'
import { pictureChoice, userPrefs } from '../../lib/user-prefs'
import { useDisplayedPicture } from '../../lib/workspace-picture'
import { currentRoute, navigate, routeAddress, type ResolvedRoute } from '../../routes/router'
import { isMobileViewport } from '../../shell/shell-state'
import { callNames } from '../runtime/model-names'
import type { AssistantStreamHost } from './chat-assistant-stream'
import { withAutonomousTurns } from './chat-autonomous-turns'
import {
  groupTranscriptEntries,
  isUnaddressedBroadcast,
  nextInternalMode,
  nextThinkingMode,
  parseChatMessageBlocks,
  shouldRenderChatEntry,
  type ChatBlockPrefs,
  type ParsedTranscriptEntry,
  type TranscriptDisplayItem,
} from './chat-blocks'
import type { LiveTurn, TurnSnapshot } from './chat-live-turn'
import { createChatOperations } from './chat-operations'
import { connectorCards, toolResultsToRead } from './chat-tool-reading'
import type { ConnectorPresentation } from './connector-recorded'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
  isPersonKeeper,
} from './keeper-access'
import type { KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import { useAutonomousTurns } from './keeper-chat-autonomous'
import { KeeperChatBtwBox, useBtwQuery } from './keeper-chat-btw'
import { KeeperChatComposer } from './keeper-chat-composer'
import { useDiscordReply } from './keeper-chat-discord-reply'
import { keeperChatDraft, keeperChatDraftScope } from './keeper-chat-draft'
import { useTranscriptExpansion } from './keeper-chat-expansion'
import { useChatHistory, type ChatReadProblem } from './keeper-chat-history'
import { useChatLive, useChatRefresh } from './keeper-chat-live'
import { LiveTurnCard, useLiveTurn } from './keeper-chat-live-turn'
import { KeeperChatMessage } from './keeper-chat-message'
import { delegationAnchors } from './keeper-chat-delegations'
import { useChatMessages } from './keeper-chat-messages'
import { chatLandmark } from './chat-landmarks'
import { useChatLandmark, type ChatMark } from './use-chat-landmark'
import type { ChatPictureChoice } from './keeper-chat-picture'
import { useChatQueue, type ChatQueue } from './keeper-chat-queue'
import { KeeperChatQueueStrip } from './keeper-chat-queue-strip'
import { useChatScope } from './keeper-chat-scope'
import { useFollowTail, useTranscriptScroll, type VirtualTranscriptAdapter } from './keeper-chat-scroll'
import { useChatSend } from './keeper-chat-send'
import { KeeperChatSidePanel, useChatSidePanel, useSidePanelWidth } from './keeper-chat-side-panel'
import { isToolGroupOpen, ToolActivityGroup, type ChatToolCards } from './keeper-chat-tool-card'
import { useOpenToolResults, useToolResults } from './keeper-chat-tool-results'
import { KeeperChatToolbar } from './keeper-chat-toolbar'
import { useTurnCacheHits } from './keeper-chat-turn-cache'
import { keeperStatusSentence } from './keeper-status-sentence'
import { KeeperWaitingStrip } from './keeper-waiting-strip'
import { moveQueuedChatOperationToEndApi, runQueuedChatOperationNext } from './chat-queue-api'
import { isWaitingUnavailable } from './turn-context'
import type {
  ChatToolBlock,
  ChatTranscriptEntry,
  DebugCompanionTab,
  KeeperRosterItem,
  KeeperWaitingInventoryData,
  QueuedChatOperation,
} from './types'

const NO_CARDS: ReadonlyMap<ChatToolBlock, ConnectorPresentation> = new Map()
const CHAT_VIRTUAL_OVERSCAN = 8

function chatItemKey(item: TranscriptDisplayItem): string {
  return `${item.kind}:${item.id}`
}

function estimateChatItemHeight(item: TranscriptDisplayItem | undefined): number {
  if (!item) return 112
  if (item.kind === 'tool_group') {
    return item.toolBlocks.length === 1 ? 76 : 64
  }
  const textLen = item.entry.blocks.bodyText.length
  const toolCount = item.entry.blocks.toolBlocks.length
  const lines = Math.min(18, Math.max(1, Math.ceil(textLen / 72)))
  return 56 + lines * 22 + toolCount * 40
}

/** Distance from the top of `listRef`'s scrollable content to `feedRef` (top padding + mobile toolbar). */
function useChatFeedScrollMargin(
  listRef: RefObject<HTMLDivElement | null>,
  feedRef: RefObject<HTMLDivElement | null>,
  enabled: boolean,
): number {
  const [margin, setMargin] = useState(0)
  useLayoutEffect(() => {
    const list = listRef.current
    const feed = feedRef.current
    if (!enabled || !list || !feed) return
    const measure = () => {
      const raw = Math.round(
        feed.getBoundingClientRect().top - list.getBoundingClientRect().top - list.clientTop + list.scrollTop,
      )
      setMargin(Math.max(0, raw))
    }
    measure()
    if (typeof ResizeObserver === 'undefined' || typeof MutationObserver === 'undefined') return
    const sizes = new ResizeObserver(measure)
    const watchSiblings = () => {
      sizes.disconnect()
      for (const child of list.children) if (child !== feed) sizes.observe(child)
    }
    const siblings = new MutationObserver(() => {
      watchSiblings()
      measure()
    })
    watchSiblings()
    siblings.observe(list, { childList: true })
    return () => {
      siblings.disconnect()
      sizes.disconnect()
    }
  }, [enabled, listRef, feedRef])
  return enabled ? margin : 0
}

const UNREAD: Readonly<Record<ChatReadProblem['read'], { readonly name: string; readonly says: string }>> = {
  latest: { name: '대화 기록', says: '대화 기록을 읽지 못했습니다' },
  earlier: { name: '이전 대화', says: '이전 대화를 읽지 못했습니다' },
}

export interface KeeperChatTabProps {
  readonly picture?: ChatPictureChoice
  readonly keeper: KeeperRosterItem
  readonly visibleKeepers?: ReadonlySet<string>
  readonly turnSnapshot?: TurnSnapshot
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onSelectKeeper?: (name: string) => void
  readonly onOpenKeeperTurn?: (keeper: string, turnRef: string) => void
  readonly onMutated: () => void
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
                : '작업 공간 구성원(Admin/Worker)만 Keeper 대화에 접근할 수 있습니다.'}
          </p>
        </div>
      </div>
    `
  }
  // Nobody owns the conversation of a Keeper that never started: the server
  // refuses its queue reads and every message to it. Say what starts it instead.
  if (props.keeper.declaration) {
    const status = keeperStatusSentence({
      keeper: props.keeper,
      turnStatus: undefined,
      restartButton: canAdminOperatorKeeper(props.keeper.ownership, session) ? 'boot' : 'none',
    })
    return html`
      <div className="kp-scroll-pane" data-keeper-tab="chat">
        <div className="kp-empty" role="status">${status.says}${status.next !== null && ` ${status.next}`}</div>
      </div>
    `
  }
  return html`<${KeeperChatView} ...${props} />`
}

/** The rows the reader's display choices leave, and how many they hide. */
function shownTranscript(entries: readonly ParsedTranscriptEntry[], prefs: ChatBlockPrefs) {
  let hiddenInternal = 0
  let hiddenBroadcasts = 0
  const visible: ParsedTranscriptEntry[] = []
  for (const entry of entries) {
    if (isUnaddressedBroadcast(entry.msg) && prefs.broadcast === 'hidden') {
      hiddenBroadcasts += 1
    } else if (entry.blocks.isInternalOnly && prefs.internal === 'hidden') {
      hiddenInternal += 1
    }
    if (shouldRenderChatEntry(entry.msg, entry.blocks, prefs)) visible.push(entry)
  }
  return { hiddenInternal, hiddenBroadcasts, visible, items: groupTranscriptEntries(visible) }
}

/** Changes whenever something at the end of the conversation changes. */
function tailSignature(rowCount: number, last: ChatTranscriptEntry | undefined, cardTurn: LiveTurn | null): string {
  const card = cardTurn
    ? `live:${cardTurn.preview?.revision ?? 0}:${cardTurn.preview?.text_tail.length ?? 0}:${cardTurn.toolName ?? ''}`
    : ''
  if (!last) return `${rowCount}:empty:${card}`
  const media = [
    ...(last.retainedImages?.map((image) => image.path) ?? []),
    ...(last.attachments?.map((att) => att.attachment_id || att.url) ?? []),
  ].join(',')
  return [
    rowCount, last.id, last.content.length, last.thinking?.length ?? 0, last.toolCalls?.length ?? 0,
    last.deliveryState ?? '', last.errorDetail ?? '', media, card,
  ].join(':')
}

/**
 * On a phone the status chip above the conversation counts the waiting rows
 * and its menu names the first of each kind, so the strip under the
 * conversation is left out, unless it says what the chip cannot: why a row
 * is blocked (only the strip reads `detail`), or anything at all when the
 * turns read brought no summary. Half the Keepers wait on a schedule all
 * day, and the strip would repeat 예약 1건 over the composer in each.
 */
function needsWaitingStrip(
  waiting: KeeperWaitingInventoryData | null,
  summary: KeeperRosterItem['waiting_summary'],
  mobile: boolean,
): boolean {
  if (waiting === null || waiting.rows.length === 0) return false
  const chipSaysIt = summary != null && !isWaitingUnavailable(summary)
    && waiting.rows.every((row) => row.detail_lines.length === 0)
  return !(mobile && chipSaysIt)
}

function QueuedMessages({ queue, keeperName, canAdmin, onRetry, mark }: {
  readonly mark?: ChatMark
  readonly queue: ChatQueue
  readonly keeperName: string
  readonly canAdmin: boolean
  readonly onRetry: () => void
}) {
  const { read } = queue
  if (read === null || (read.operations.length === 0 && read.kind !== 'error' && !queue.changeError)) return null
  return html`
    <${KeeperChatQueueStrip}
      mark=${mark}
      key=${`${read.epoch}:${keeperName}`}
      keeperName=${keeperName}
      queuedOps=${read.operations}
      queueState=${read.kind}
      refreshing=${(read.kind === 'ready' && read.refreshing === true) || (read.kind === 'error' && read.retrying === true)}
      mutating=${queue.isChanging}
      errorMessage=${read.kind === 'error' ? read.message : undefined}
      mutationError=${queue.changeError}
      canAdminLocalChat=${canAdmin}
      onRefresh=${() => {
        queue.clearChangeError()
        onRetry()
      }}
      onRunNext=${(id: string) => void queue.change(id, runQueuedChatOperationNext)}
      onMoveToEnd=${(id: string) => void queue.change(id, moveQueuedChatOperationToEndApi)}
      onCancel=${(operation: QueuedChatOperation) => void queue.cancel(operation)}
    />
  `
}

function KeeperChatView(props: KeeperChatTabProps) {
  const { keeper, onMutated } = props
  const keeperName = keeper.name
  const names = callNames.value
  const session = authSession.value
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const canReadPrivate = canAccessKeeperPrivateContent(keeper.ownership, session)
  const canReadChat = canAccessKeeperChat(keeper.ownership, session)
  const canAdminKeeper = canAdminOperatorKeeper(keeper.ownership, session)
  const isAdmin = canAccessAdmin(session)
  const reader = useMemo(() => ({ canReadPrivate, isAdmin }), [canReadPrivate, isAdmin])

  const shellRef = useRef<HTMLDivElement>(null)
  const scroll = useTranscriptScroll()
  const { composerRef } = scroll
  const approvalsRef = useRef<KeeperChatApprovalsHandle>(null)
  const [controlToken, setControlToken] = useState<string | null>(keeper.chat_control_token)
  const [operations] = useState(createChatOperations)
  const [viewportHeight, setViewportHeight] = useState(0)
  const [focusedItemKey, setFocusedItemKey] = useState<string | null>(null)
  const rowPins = useVirtualRowPins()

  const scope = useChatScope(keeperName)
  const messages = useChatMessages(keeperName)
  const { entries } = messages
  const draftScope = keeperChatDraftScope(keeper, session, epoch)
  const draft = useMemo(() => keeperChatDraft(draftScope), [draftScope])
  const isSideOpen = draft.isSideOpen.value
  const reads = useChatRefresh()
  const btw = useBtwQuery(keeper, { scope, operations, draft })
  const queue = useChatQueue(keeperName, epoch, { scope, messages, draft, btw, composerRef, refresh: reads.refresh })
  const discord = useDiscordReply(epoch, canAdminKeeper && 'accountId' in session, entries)
  const panel = useChatSidePanel({ keeperName, epoch, canReadPrivate, entries, composerRef })
  const panelWidth = useSidePanelWidth()
  const expansion = useTranscriptExpansion(scope)
  const { prefs, updatePrefs } = expansion
  const readCacheHit = useTurnCacheHits(keeperName, epoch, canReadChat && prefs.cacheHit === 'shown', entries)
  const autonomous = useAutonomousTurns(keeperName, epoch, prefs.internal === 'shown' && canReadChat)
  const liveTurn = useLiveTurn(keeper, props.turnSnapshot)
  const { turn } = liveTurn
  const toolResults = useToolResults(keeper, scope, canReadPrivate)
  const streamHost = useMemo<AssistantStreamHost>(() => ({
    ownership: keeper.ownership,
    updateEntry: messages.updateEntry,
    setControlToken,
    expansion,
    toolResults,
  }), [messages.updateEntry, expansion.setCard, toolResults.request])
  const history = useChatHistory(keeperName, {
    scope, messages, operations, scroll, streamHost, currentPrefs: expansion.currentPrefs,
  })
  const send = useChatSend(keeper, {
    scope, messages, operations, streamHost, draft, draftScope, controlToken, btw, approvalsRef, composerRef,
    forceBottom: scroll.forceBottom, refresh: reads.refresh, followCut: reads.followCut, onMutated,
  })

  useEffect(() => {
    setControlToken(keeper.chat_control_token)
  }, [keeper.chat_control_token])

  const { reset: resetScroll } = scroll
  const { reset: resetHistory, forgetEarlier } = history
  const { reset: resetToolResults } = toolResults
  const { reset: resetExpansion } = expansion
  const { reset: resetTurn } = liveTurn
  const { reset: resetQueue } = queue
  const { reset: resetRowPins } = rowPins
  const { write: writeMessages } = messages
  const { abortStream } = send
  const { abort: abortBtw } = btw
  useEffect(() => {
    const isAnotherKeeper = !scope.shows(keeperName)
    scope.show(keeperName)
    resetScroll()
    resetHistory()
    resetToolResults()
    resetExpansion()
    resetTurn()
    resetRowPins()
    setFocusedItemKey(null)
    if (isAnotherKeeper) {
      writeMessages(keeperName, () => [])
      resetQueue()
    }
  }, [keeperName, scope, resetScroll, resetHistory, resetToolResults, resetExpansion, resetTurn, resetRowPins, writeMessages, resetQueue])
  useEffect(() => {
    let lastEpoch = currentSessionEpoch()
    return sessionEpoch.subscribe((next) => {
      if (next === lastEpoch) return
      lastEpoch = next
      forgetEarlier()
      abortStream('session_epoch_changed')
      abortBtw('session_epoch_changed')
      resetToolResults()
      resetExpansion()
      resetRowPins()
    })
  }, [forgetEarlier, abortStream, abortBtw, resetToolResults, resetExpansion, resetRowPins])

  const waiting = useChatLive(keeperName, keeper.ownership, {
    scope, messages, history, queue, liveTurn, operations, streamHost, send, btw,
    follow: reads.follow, rereadAutonomous: autonomous.reread,
  })

  const isStripShown = needsWaitingStrip(waiting.inventory, keeper.waiting_summary, mobile)

  // Global shortcuts: ⌘. / Ctrl+. (Debug Companion) and Alt+T (Thinking block visibility)
  const { toggleCompanion, openCompanionForTurn } = panel
  const toggleDebug = useCallback(() => toggleCompanion('debug'), [toggleCompanion])
  const companionViewRef = useRef(panel.companionView)
  companionViewRef.current = panel.companionView
  useEffect(() => {
    const parseDebugTab = (raw: string | undefined): DebugCompanionTab | undefined => {
      switch (raw) {
        case 'trace':
        case 'context':
        case 'causal':
        case 'memory':
        case 'config-diff':
          return raw
        default:
          return undefined
      }
    }
    const consumeDebugPanelQuery = (route: ResolvedRoute) => {
      if (route.workspace !== 'keepers' || route.query.panel !== 'debug') return
      if (route.entityId !== undefined && route.entityId !== keeperName) return
      const requestedTab = parseDebugTab(route.query.debugTab)
      const requestedTurnRef = route.query.turnRef?.trim() || null
      if (requestedTurnRef !== null || requestedTab !== undefined) {
        openCompanionForTurn(requestedTurnRef, requestedTab ?? (requestedTurnRef !== null ? 'context' : 'trace'))
      } else if (companionViewRef.current !== 'debug') {
        toggleDebug()
      }
      const nextQuery = { ...route.query }
      delete nextQuery.panel
      delete nextQuery.debugTab
      delete nextQuery.turnRef
      navigate(routeAddress({ path: route.path, query: nextQuery }), { replace: true })
    }
    consumeDebugPanelQuery(currentRoute.peek())
    return currentRoute.subscribe(consumeDebugPanelQuery)
  }, [keeperName, toggleDebug, openCompanionForTurn])

  useShortcutHandler(
    'workspace',
    (e) => {
      if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key === '.') {
        e.preventDefault()
        toggleDebug()
        return true
      }
      if (e.altKey && !e.metaKey && !e.ctrlKey && !e.shiftKey && (e.code === 'KeyT' || e.key.toLowerCase() === 't')) {
        e.preventDefault()
        updatePrefs((cur) => ({ ...cur, thinking: nextThinkingMode(cur.thinking) }))
        return true
      }
      return false
    },
    { id: 'keepers:chat-tab', allowInEditable: true },
  )

  // The render window counts direct rows only. Autonomous turns join inside
  // its span, so up to 200 retained turns never push the conversation off screen.
  const { renderWindow, hasMore, problem } = history
  const autonomousEntries = autonomous.turns?.entries
  const transcript = useMemo(() => {
    const direct = entries.slice(-renderWindow)
    return autonomousEntries
      ? withAutonomousTurns(direct, autonomousEntries, hasMore || direct.length < entries.length)
      : direct
  }, [entries, autonomousEntries, hasMore, renderWindow])
  const parsed = useMemo(
    () => transcript.map((msg) => ({ msg, blocks: parseChatMessageBlocks(msg) })),
    [transcript],
  )
  const shown = useMemo(() => shownTranscript(parsed, prefs), [parsed, prefs])
  const delegations = useMemo(() => delegationAnchors(entries, shown.visible, canReadPrivate),
    [entries, shown.visible, canReadPrivate])

  const connectors = useMemo(
    () => (prefs.tools === 'hidden'
      ? NO_CARDS
      : connectorCards(shown.visible, toolResults.byExecution, reader, keeperName, epoch)),
    [prefs.tools, shown.visible, toolResults.byExecution, reader, keeperName, epoch],
  )
  const cards: ChatToolCards = {
    keeper, mode: prefs.tools, reader, expansion, results: toolResults, connectors, onSelectKeeper: props.onSelectKeeper,
  }
  useOpenToolResults(toolResults, toolResultsToRead(shown.items, {
    mode: prefs.tools,
    cards: expansion.cards,
    reader,
    isGroupOpen: (key, tools) => isToolGroupOpen(cards, key, tools),
    openGroup: expansion.openGroup,
  }), { keeperName, canReadPrivate, mode: prefs.tools })

  // The running turn gets a card of its own while no row shows it: neither a
  // reply this tab streams, unless that one waits in the queue, nor one it
  // follows through the observer.
  const isOwnReplyQueued = send.isStreaming && entries.some((entry) => entry.role === 'assistant'
    && entry.operationId === operations.streaming()?.operationId && entry.deliveryState === 'Queued')
  const isFollowingReply = entries.some((entry) => entry.isFollowed && entry.deliveryState === 'Streaming')
  const isTurnCardShown = (!send.isStreaming || isOwnReplyQueued)
    && !isFollowingReply
    && turn.isObserved
    && turn.hasCardContent

  const picture = pictureChoice(props.picture?.requested)
  useDisplayedPicture(picture.artwork)
  const scrollToLandmarkRef = useRef<(() => void) | null>(null)
  const landmark = useChatLandmark(
    picture.selected,
    id => chatLandmark(id, {
      items: shown.items, prefs, canReadPrivate,
      activeTurn: !turn.isObserved || !turn.isWorking ? null : isTurnCardShown ? 'live-card' : 'progress',
      failedCard: isTurnCardShown && Boolean(turn.failure),
      hasQueue: queue.read?.kind === 'ready' && queue.read.operations.length > 0,
    }),
    scroll.onScroll,
    { beforeScroll: () => scrollToLandmarkRef.current?.() },
  )

  useLayoutEffect(() => {
    const list = scroll.listRef.current
    if (!list) return
    const syncHeight = () => {
      const next = list.clientHeight
      // Ignore 0-height reports (e.g. ancestor `display: none`) so an already
      // virtualized feed stays windowed instead of remounting all rows raw.
      if (next > 0) setViewportHeight((prev) => (prev === next ? prev : next))
    }
    syncHeight()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(syncHeight)
    observer.observe(list)
    return () => observer.disconnect()
  }, [scroll.listRef])

  // JSDOM / zero-height fallback: only window rows once the scroll viewport has a real layout box.
  const liveViewportHeight = scroll.listRef.current?.clientHeight ?? 0
  const effectiveViewportHeight = liveViewportHeight > 0 ? liveViewportHeight : viewportHeight
  const isVirtualized = effectiveViewportHeight > 0 && shown.items.length > 0
  const wasVirtualizedRef = useRef(false)
  const pendingAttachRestoreRef = useRef<{ readonly kind: 'bottom' } | { readonly kind: 'offset'; readonly top: number } | null>(null)

  const { isFollowing, toBottom, listRef } = scroll
  // Capture attach intent at commit time right before `useVirtualList` attaches its scroll element
  // (concurrent-pure: never read live DOM or mutate refs during render).
  useLayoutEffect(() => {
    if (isVirtualized && !wasVirtualizedRef.current) {
      if (isFollowing()) {
        pendingAttachRestoreRef.current = { kind: 'bottom' }
      } else {
        const top = listRef.current?.scrollTop ?? 0
        if (top > 0) pendingAttachRestoreRef.current = { kind: 'offset', top }
      }
    }
    wasVirtualizedRef.current = isVirtualized
  }, [isVirtualized, isFollowing, listRef])

  const scrollMargin = useChatFeedScrollMargin(scroll.listRef, scroll.feedRef, isVirtualized)
  const shownItemsRef = useRef(shown.items)
  shownItemsRef.current = shown.items

  const landmarkIndex = landmark.target !== undefined && typeof landmark.target === 'object'
    ? shown.items.indexOf(landmark.target)
    : -1
  const focusedIndex = focusedItemKey !== null
    ? shown.items.findIndex((item) => chatItemKey(item) === focusedItemKey)
    : -1
  const evidenceIndex = panel.evidenceMessageId !== null
    ? shown.items.findIndex((item) => item.kind === 'message' && item.entry.msg.id === panel.evidenceMessageId)
    : -1
  const discordIndex = discord.openEntryId !== null
    ? shown.items.findIndex((item) => item.kind === 'message' && item.entry.msg.id === discord.openEntryId)
    : -1
  const heldAnchorKey = scroll.getHeldAnchorKey()
  const heldAnchorIndex = heldAnchorKey !== null
    ? shown.items.findIndex((item) => chatItemKey(item) === heldAnchorKey)
    : -1
  // Pin rows hosting active media playback (audio/video/MIDI) or open attachment lightboxes/modals.
  const activePinnedIndices = useMemo(() => {
    if (rowPins.pinnedKeys.size === 0) return []
    const indices: number[] = []
    for (let i = 0; i < shown.items.length; i++) {
      if (rowPins.pinnedKeys.has(chatItemKey(shown.items[i]!))) indices.push(i)
    }
    return indices
  }, [rowPins.pinnedKeys, shown.items])
  // While following the tail, pin the last row so it is connected immediately on load/append before scroll events fire.
  const followingTailIndex = scroll.latest === null && shown.items.length > 0 ? shown.items.length - 1 : -1

  // Capture raw HTML media playback events (e.g. inline markdown <audio>/<video>
  // outside useWorkspacePlayback) so their enclosing row stays pinned while playing.
  useEffect(() => {
    const list = listRef.current
    if (!list) return
    const activePins = new Map<EventTarget, () => void>()
    const releaseTarget = (target: EventTarget | null) => {
      if (!target) return
      const release = activePins.get(target)
      if (!release) return
      activePins.delete(target)
      release()
    }
    const onPlay = (event: Event) => {
      const target = event.target
      if (!(target instanceof HTMLMediaElement) || activePins.has(target)) return
      const rowKey = target.closest<HTMLElement>('[data-chat-item-key]')?.dataset.chatItemKey
      if (!rowKey) return
      activePins.set(target, rowPins.registry.pin(rowKey))
    }
    const onStop = (event: Event) => releaseTarget(event.target)
    list.addEventListener('play', onPlay, true)
    list.addEventListener('playing', onPlay, true)
    list.addEventListener('pause', onStop, true)
    list.addEventListener('ended', onStop, true)
    list.addEventListener('emptied', onStop, true)
    return () => {
      list.removeEventListener('play', onPlay, true)
      list.removeEventListener('playing', onPlay, true)
      list.removeEventListener('pause', onStop, true)
      list.removeEventListener('ended', onStop, true)
      list.removeEventListener('emptied', onStop, true)
      for (const release of activePins.values()) release()
      activePins.clear()
    }
  }, [keeperName, epoch, listRef, rowPins.registry])

  const getScrollElement = useCallback(
    () => (isVirtualized ? scroll.listRef.current : null),
    [isVirtualized, scroll.listRef],
  )
  const estimateSize = useCallback(
    (index: number) => estimateChatItemHeight(shownItemsRef.current[index]),
    [],
  )
  const getItemKey = useCallback(
    (index: number) => {
      const item = shown.items[index]
      return item ? chatItemKey(item) : index
    },
    [shown.items],
  )
  const rangeExtractor = useCallback((range: Range) => {
    const indices = defaultRangeExtractor(range)
    const pinned = [
      landmarkIndex,
      focusedIndex,
      evidenceIndex,
      discordIndex,
      heldAnchorIndex,
      followingTailIndex,
      ...activePinnedIndices,
    ].filter((idx) => idx >= 0 && idx < range.count && !indices.includes(idx))
    return pinned.length === 0 ? indices : [...new Set([...indices, ...pinned])].sort((a, b) => a - b)
  }, [landmarkIndex, focusedIndex, evidenceIndex, discordIndex, heldAnchorIndex, followingTailIndex, activePinnedIndices])

  const virtual = useVirtualList({
    count: isVirtualized ? shown.items.length : 0,
    getScrollElement,
    estimateSize,
    overscan: CHAT_VIRTUAL_OVERSCAN,
    initialHeight: effectiveViewportHeight || 480,
    getItemKey,
    rangeExtractor,
    scrollMargin,
  })

  useLayoutEffect(() => {
    const restore = pendingAttachRestoreRef.current
    if (restore === null) return
    pendingAttachRestoreRef.current = null
    if (restore.kind === 'bottom') {
      toBottom()
    } else {
      virtual.scrollToOffset(restore.top)
      if (listRef.current) listRef.current.scrollTop = restore.top
    }
  }, [isVirtualized, toBottom, listRef, virtual.scrollToOffset])

  scrollToLandmarkRef.current = () => {
    if (!isVirtualized || landmarkIndex < 0) return
    virtual.scrollToIndex(landmarkIndex, { align: 'auto' })
    const list = scroll.listRef.current
    const targetItem = virtual.virtualItems.find((v) => v.index === landmarkIndex)
    if (list && targetItem && (list.scrollTop > targetItem.start || list.scrollTop + list.clientHeight < targetItem.end)) {
      list.scrollTop = Math.max(0, targetItem.start)
    }
  }

  const virtualAdapter: VirtualTranscriptAdapter = {
    isActive: isVirtualized,
    count: shown.items.length,
    captureAnchor: () => {
      const list = scroll.listRef.current
      if (!list || virtual.virtualItems.length === 0) return null
      const top = list.scrollTop
      const first = virtual.virtualItems.find((v) => v.end > top) ?? virtual.virtualItems[0]!
      const item = shown.items[first.index]
      if (!item) return null
      return { anchorKey: chatItemKey(item), offsetTop: first.start - top, start: first.start }
    },
    locateAnchor: (anchorKey: string) => {
      const index = shown.items.findIndex((item) => chatItemKey(item) === anchorKey)
      if (index < 0) return null
      const mounted = virtual.virtualItems.find((v) => v.index === index)
      if (mounted) return { index, start: mounted.start }
      let start = scrollMargin
      for (let i = 0; i < index; i++) start += estimateChatItemHeight(shown.items[i])
      return { index, start }
    },
    scrollToIndex: (index, options) => virtual.scrollToIndex(index, options),
    scrollToOffset: (offset) => virtual.scrollToOffset(offset),
  }
  scroll.syncVirtualizer(virtualAdapter)

  const { settlePlacedAnchor } = scroll
  useLayoutEffect(() => {
    if (isVirtualized) settlePlacedAnchor()
  }, [isVirtualized, virtual.totalSize, settlePlacedAnchor])

  const isLoading = history.isLoading || messages.isSwitching
  const rowCount = shown.visible.length
  useFollowTail(scroll, {
    signature: tailSignature(rowCount, shown.visible[rowCount - 1]?.msg, isTurnCardShown ? turn : null),
    rowCount,
    isLoading,
  })

  // The broadcast setting changes which rows a page carries, so the loaded
  // pages and their cursor stop matching. The newest page is read again in the new mode.
  const toggleBroadcasts = () => {
    updatePrefs((cur) => ({ ...cur, broadcast: nextInternalMode(cur.broadcast) }))
    history.startOver()
    reads.refresh('history')
  }
  const toolbar = html`
    <${KeeperChatToolbar}
      picture=${props.picture}
      shortcuts=${landmark.shortcuts}
      prefs=${prefs}
      updatePrefs=${updatePrefs}
      onToggleBroadcasts=${toggleBroadcasts}
      hiddenInternalCount=${shown.hiddenInternal}
      hiddenBroadcastCount=${shown.hiddenBroadcasts + (prefs.broadcast === 'hidden' ? history.omittedBroadcasts : 0)}
      hasEarlier=${hasMore}
      isLoading=${history.isLoading}
      onLoadEarlier=${() => void history.loadEarlier()}
      mobile=${mobile}
      isBtwOpen=${isSideOpen}
      onToggleBtw=${() => {
        if (isSideOpen) draft.isSideOpen.value = false
        else btw.open()
      }}
      companionView=${panel.companionView}
      onToggleCompanion=${toggleCompanion}
    />
  `
  const rowGap = userPrefs.value.chatLayout === 'compact' ? 'var(--sp-1)' : 'var(--sp-3)'
  const renderChatItem = (item: TranscriptDisplayItem) => {
    if (item.kind === 'tool_group') return html`<${ToolActivityGroup} key=${item.id} item=${item} cards=${cards} mark=${landmark.mark(item)} />`
    const { msg } = item.entry
    return html`
      <${KeeperChatMessage}
        key=${msg.id}
        entry=${item.entry}
        mark=${landmark.mark(item)}
        keeperName=${keeperName}
        prefs=${prefs}
        names=${names}
        cards=${cards}
        cacheHit=${readCacheHit(msg)}
        delegation=${msg.turnRef && delegations.has(msg.id)
          ? { keeper: keeperName, turn: msg.turnRef, epoch, openTurn: panel.openCompanionForTurn,
              followApproval: delegations.get(msg.id) === 'waiting', expansion }
          : undefined}
        panel=${panel}
        discord=${discord}
        turn=${turn}
        isTurnCardShown=${isTurnCardShown}
        onCheckDelivery=${() => reads.refresh('delivery')}
      />
    `
  }
  const rows = () => {
    if (isLoading && entries.length === 0) return html`<div className="kp-empty">대화 기록 불러오는 중…</div>`
    if (shown.items.length === 0 && !isTurnCardShown) {
      if (entries.length === 0 && problem !== null) return null
      return html`
        <div className="kp-empty">
          ${entries.length > 0 ? '현재 블록 필터에 표시할 메시지가 없습니다.'
            : hasMore ? '최근 메시지는 모두 숨긴 방송입니다.'
            : `${keeperName}과(와) 대화를 시작하세요.`}
        </div>
      `
    }
    if (!isVirtualized) {
      return shown.items.map((item) => renderChatItem(item))
    }
    return html`
      <div
        className="vlist-inner"
        data-testid="keeper-chat-virtual-inner"
        style=${{ height: `${virtual.totalSize}px` }}
      >
        ${virtual.virtualItems.map((vItem) => {
          const item = shown.items[vItem.index]
          if (!item) return null
          const itemKey = chatItemKey(item)
          return html`
            <div
              key=${String(vItem.key)}
              ref=${virtual.measureElement}
              className="vlist-row"
              data-index=${vItem.index}
              data-chat-item-key=${itemKey}
              style=${{
                transform: `translateY(${vItem.start - scrollMargin}px)`,
                display: 'flex',
                flexDirection: 'column',
                paddingBottom: vItem.index < shown.items.length - 1 ? rowGap : undefined,
              }}
            >
              <${VirtualRowPinProvider} rowKey=${itemKey} registry=${rowPins.registry}>
                ${renderChatItem(item)}
              <//>
            </div>
          `
        })}
      </div>
    `
  }

  return html`
    <div
      ref=${shellRef}
      className="kp-chat-shell"
      data-companion-open=${panel.isOpen ? 'true' : 'false'}
      data-reply-evidence-open=${panel.evidence !== null ? 'true' : undefined}
      data-companion-resizable="true"
      style=${panel.isOpen ? { '--kp-companion-w': `${panelWidth.size}px` } : undefined}
    >
      <div className="kp-chat-main" data-illustration=${picture.artwork ?? undefined}>
        ${!mobile && toolbar}

        ${problem && html`
          <div className="read-state read-state--err">
            <div className="read-state-words" role="alert"><p>${UNREAD[problem.read].says}: ${problem.message}</p></div>
            <${RefreshButton}
              label="다시 읽기"
              targetLabel=${UNREAD[problem.read].name}
              reading=${history.isLoading}
              onRefresh=${async () => {
                if (problem.read === 'earlier') return history.loadEarlier()
                history.markLoading()
                reads.restart('history')
              }}
            />
          </div>
        `}
        ${autonomous.turns?.error && html`<div className="ap-error" role="alert">자율 턴 기록을 읽지 못했습니다: ${autonomous.turns.error}</div>`}

        <div className="kp-chat-stage">
          <div
            ref=${scroll.listRef}
            className="kp-chat-list"
            role="log"
            tabIndex=${0}
            aria-label="Keeper 대화 기록"
            onScroll=${() => {
              const list = scroll.listRef.current
              if (list && list.clientHeight > 0 && list.clientHeight !== viewportHeight) {
                setViewportHeight(list.clientHeight)
              }
              scroll.onScroll()
            }}
            onFocus=${(e: ReactFocusEvent) => {
              const target = e.target instanceof Element ? e.target : null
              const key = target?.closest<HTMLElement>('[data-chat-item-key]')?.dataset.chatItemKey ?? null
              setFocusedItemKey((prev) => (prev === key ? prev : key))
            }}
            onBlur=${(e: ReactFocusEvent) => {
              const next = e.relatedTarget instanceof Node ? e.relatedTarget : null
              if (next && e.currentTarget.contains(next)) return
              setFocusedItemKey(null)
            }}
          >
            <!-- On a phone the toolbar is the first row of the history, so the messages
                 keep the screen and the earlier ones load from where they would appear. -->
            ${mobile && toolbar}
            <div className="kp-chat-feed" ref=${scroll.feedRef}>
              ${rows()}
              ${isTurnCardShown && html`<${LiveTurnCard} turn=${turn} names=${names} mark=${landmark.mark('live-card')} />`}
            </div>
          </div>
        </div>

        ${waiting.problem !== null && html`
          <div className="ap-error" role="alert">
            <span data-testid="chat-waiting-problem">기다리는 일을 읽지 못했습니다: ${waiting.problem}${isStripShown ? ' 아래는 그 전에 읽은 목록입니다.' : ''}</span>
            <button type="button" className="btn-ghost" disabled=${waiting.refreshing}
              onClick=${() => reads.restart('waiting')}>대기 목록 다시 읽기</button>
          </div>
        `}
        ${isStripShown && html`
          <${KeeperWaitingStrip}
            key=${JSON.stringify([epoch, keeperName])}
            inventory=${waiting.inventory}
            cancel=${canAdminKeeper && waiting.problem === null
              ? { keeperName, isTurnRunning: turn.isWorking, refreshing: waiting.refreshing,
                  // Discard even a pending observer read started before the write finished.
                  onDone: () => reads.restart('waiting') }
              : undefined}
          />
        `}
        <${QueuedMessages}
          mark=${landmark.mark('queue')}
          queue=${queue}
          keeperName=${keeperName}
          canAdmin=${canAdminKeeper}
          onRetry=${() => reads.restart('queue')}
        />

        <!-- Hermes-style Composer Footer -->
        <${KeeperChatComposer}
          progressMark=${landmark.mark('progress')}
          latest=${rowCount > 0 || isTurnCardShown ? scroll.latest : null}
          keeper=${keeper}
          draft=${draft}
          draftScope=${draftScope}
          turn=${turn}
          isQueueing=${send.isQueueing}
          inputRef=${composerRef}
          approvalsRef=${approvalsRef}
          onSubmit=${send.submit}
          onToggleDebug=${toggleDebug}
          onOpenBtw=${btw.open}
          onMutated=${onMutated}
        >
          ${isSideOpen && html`<${KeeperChatBtwBox} btw=${btw} draft=${draft} />`}
        <//>
      </div>

      <${KeeperChatSidePanel}
        panel=${panel}
        keeper=${keeper}
        visibleKeepers=${props.visibleKeepers}
        canOpenSourceTurn=${canReadChat}
        shellRef=${shellRef}
        width=${panelWidth.size}
        onWidth=${panelWidth.setSize}
        onInspect=${props.onInspect}
        onMutated=${onMutated}
        onOpenKeeperTurn=${props.onOpenKeeperTurn}
      />
    </div>
  `
}
