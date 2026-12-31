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

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { WorkspaceInspectPayload } from '../types'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, canAccessAdmin, currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { pictureChoice } from '../../lib/user-prefs'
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
import { useFollowTail, useTranscriptScroll } from './keeper-chat-scroll'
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
  KeeperRosterItem,
  KeeperWaitingInventoryData,
  QueuedChatOperation,
} from './types'

const NO_CARDS: ReadonlyMap<ChatToolBlock, ConnectorPresentation> = new Map()

const UNREAD: Readonly<Record<ChatReadProblem['read'], { readonly name: string; readonly says: string }>> = {
  latest: { name: '대화 기록', says: '대화 기록을 읽지 못했습니다' },
  earlier: { name: '이전 대화', says: '이전 대화를 읽지 못했습니다' },
}

export interface KeeperChatTabProps {
  readonly picture?: ChatPictureChoice
  readonly keeper: KeeperRosterItem
  readonly turnSnapshot?: TurnSnapshot
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onSelectKeeper?: (name: string) => void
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

  const scope = useChatScope(keeperName)
  const messages = useChatMessages(keeperName)
  const { entries } = messages
  const draftScope = keeperChatDraftScope(keeper, session, epoch)
  const draft = useMemo(() => keeperChatDraft(draftScope), [draftScope])
  const isSideOpen = draft.isSideOpen.value
  const reads = useChatRefresh()
  const btw = useBtwQuery(keeper, { scope, operations, draft })
  const queue = useChatQueue(keeperName, epoch, { scope, messages, draft, btw, composerRef, refresh: reads.refresh })
  const cacheHits = useTurnCacheHits(keeperName, epoch, canReadChat, entries)
  const discord = useDiscordReply(epoch, canAdminKeeper && 'accountId' in session, entries)
  const panel = useChatSidePanel({ keeperName, epoch, canReadPrivate, entries, composerRef })
  const panelWidth = useSidePanelWidth()
  const expansion = useTranscriptExpansion(scope)
  const { prefs, updatePrefs } = expansion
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
    if (isAnotherKeeper) {
      writeMessages(keeperName, () => [])
      resetQueue()
    }
  }, [keeperName, scope, resetScroll, resetHistory, resetToolResults, resetExpansion, resetTurn, writeMessages, resetQueue])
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
    })
  }, [forgetEarlier, abortStream, abortBtw, resetToolResults, resetExpansion])

  const waiting = useChatLive(keeperName, keeper.ownership, {
    scope, messages, history, queue, liveTurn, operations, streamHost, send, btw,
    follow: reads.follow, rereadAutonomous: autonomous.reread,
  })

  const isStripShown = needsWaitingStrip(waiting.inventory, keeper.waiting_summary, mobile)

  // Global shortcuts: ⌘. / Ctrl+. (Debug Companion) and Alt+T (Thinking block visibility)
  const { toggleCompanion } = panel
  const toggleDebug = useCallback(() => toggleCompanion('debug'), [toggleCompanion])
  const companionViewRef = useRef(panel.companionView)
  companionViewRef.current = panel.companionView
  useEffect(() => {
    const consumeDebugPanelQuery = (route: ResolvedRoute) => {
      if (route.workspace !== 'keepers' || route.query.panel !== 'debug') return
      if (route.entityId !== undefined && route.entityId !== keeperName) return
      if (companionViewRef.current !== 'debug') toggleDebug()
      const nextQuery = { ...route.query }
      delete nextQuery.panel
      navigate(routeAddress({ path: route.path, query: nextQuery }), { replace: true })
    }
    consumeDebugPanelQuery(currentRoute.peek())
    return currentRoute.subscribe(consumeDebugPanelQuery)
  }, [keeperName, toggleDebug])

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing || e.keyCode === 229) return
      if (hasOpenModalDialog()) return
      if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key === '.') {
        e.preventDefault()
        toggleDebug()
        return
      }
      if (e.altKey && !e.metaKey && !e.ctrlKey && !e.shiftKey && (e.code === 'KeyT' || e.key.toLowerCase() === 't')) {
        e.preventDefault()
        updatePrefs((cur) => ({ ...cur, thinking: nextThinkingMode(cur.thinking) }))
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [toggleDebug, updatePrefs])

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
  const landmark = useChatLandmark(picture.selected, id => chatLandmark(id, {
    items: shown.items, prefs, canReadPrivate,
    activeTurn: !turn.isObserved || !turn.isWorking ? null : isTurnCardShown ? 'live-card' : 'progress',
    failedCard: isTurnCardShown && Boolean(turn.failure),
    hasQueue: queue.read?.kind === 'ready' && queue.read.operations.length > 0,
  }), scroll.onScroll)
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
    return shown.items.map((item) => {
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
          cacheHit=${msg.role === 'assistant' && msg.turnRef ? cacheHits.get(msg.turnRef) ?? null : null}
          delegation=${msg.turnRef && delegations.has(msg.id)
            ? { keeper: keeperName, turn: msg.turnRef, epoch, openTurn: panel.openCompanionForTurn,
                followApproval: delegations.get(msg.id) === 'waiting' }
            : undefined}
          panel=${panel}
          discord=${discord}
          turn=${turn}
          isTurnCardShown=${isTurnCardShown}
          onCheckDelivery=${() => reads.refresh('delivery')}
        />
      `
    })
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
            onScroll=${scroll.onScroll}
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
          <div className="ap-error" role="alert" data-testid="chat-waiting-problem">
            기다리는 일을 읽지 못했습니다: ${waiting.problem}${isStripShown ? ' 아래는 그 전에 읽은 목록입니다.' : ''}
          </div>
        `}
        ${isStripShown && html`
          <${KeeperWaitingStrip}
            inventory=${waiting.inventory}
            cancel=${canAdminKeeper
              ? { keeperName, isTurnRunning: turn.isWorking, onDone: () => reads.refresh('waiting') }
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
        canOpenSourceTurn=${canReadChat}
        shellRef=${shellRef}
        width=${panelWidth.size}
        onWidth=${panelWidth.setSize}
        onInspect=${props.onInspect}
        onMutated=${onMutated}
      />
    </div>
  `
}
