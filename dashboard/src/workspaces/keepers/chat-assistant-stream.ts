/**
 * Turns the events of one streaming reply into changes to its transcript row.
 * A reply this tab sent and one another window started, followed through the
 * observer, both draw through here.
 */

import { dedupeAttachments } from '../../api/attachments'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { findToolCallIndex, toolStatusMeta } from './chat-blocks'
import {
  nativeToolEnded,
  nativeToolProgressed,
  settleToolAtRunEnd,
  settleToolAtRunError,
  toolAdmitted,
  toolApprovalRequested,
  toolApprovalSettled,
  toolArgsAppended,
  toolArgsReplaced,
  toolAttachmentReceived,
  toolCallSent,
  toolQuarantined,
  toolResultReady,
  toolStarted,
} from './chat-live-tools'
import { acceptedReplyState, appendStreamNotice } from './chat-stream-notices'
import { executionKey, readOnOpen, toolCardKey, turnToolsKey } from './chat-tool-reading'
import { connectorTemplate } from './connector-results'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { TranscriptExpansion } from './keeper-chat-expansion'
import type { ToolResults } from './keeper-chat-tool-results'
import type { StreamKeeperChatCallbacks } from './chat-stream-frames'
import type { ChatDeliveryState, ChatToolBlock, ChatTranscriptEntry, KeeperOwnership } from './types'

export type EntryUpdate = (cur: ChatTranscriptEntry) => ChatTranscriptEntry

/** The parts of the chat a reply writes to besides its own row. */
export interface AssistantStreamHost {
  readonly ownership: KeeperOwnership | undefined
  readonly updateEntry: (entryId: string, update: EntryUpdate) => void
  readonly setControlToken: (token: string) => void
  readonly expansion: Pick<TranscriptExpansion, 'currentPrefs' | 'currentCards' | 'setCard' | 'openGroup'>
  readonly toolResults: Pick<ToolResults, 'current' | 'request'>
}

export interface AssistantStream {
  readonly callbacks: StreamKeeperChatCallbacks
  /** Puts `text` in the place of the words drawn so far. */
  readonly showWords: (text: string) => void
  /** Writes the text still held for the next frame. */
  readonly flush: () => void
  /** Writes the text still held for the next frame, then ignores what follows. */
  readonly flushAndCancel: () => void
  /** Drops the text still held for the next frame and ignores what follows. */
  readonly cancelPending: () => void
}

function joinThinking(blocks: ReadonlyMap<string, string>): string | undefined {
  const ordered = Array.from(blocks.values()).filter((v) => v.length > 0)
  return ordered.length > 0 ? ordered.join('\n\n') : undefined
}

/** A late delta does not reopen a reply that already settled. */
function promoteStreaming(cur: ChatDeliveryState | undefined): ChatDeliveryState {
  return cur === 'Failed' || cur === 'Delivered' || cur === 'Cut_recovered' || cur === 'Confirming_delivery'
    ? cur
    : 'Streaming'
}

export function createAssistantStream(host: AssistantStreamHost, opts: {
  readonly assistantId: string
  readonly userId: string
  readonly initialAcceptedByServer: boolean
  /** `initialDelivery` is the state of a row that this update creates. */
  readonly updateAssistant: (update: EntryUpdate, initialDelivery?: ChatDeliveryState) => void
  readonly updateExistingAssistant: (update: EntryUpdate) => void
  readonly onBatchBound?: (memberId: string, executionId: string) => void
  readonly onServerAccepted?: () => void
  /** The run stopped for an approval. The server has stored what it said and which tools it ran. */
  readonly onWaiting: () => void
}): AssistantStream {
  const { assistantId, userId, updateAssistant, updateExistingAssistant } = opts
  const { expansion, toolResults } = host
  const groupKey = turnToolsKey(assistantId)
  let acceptedByServer = opts.initialAcceptedByServer
  let userMarkedDelivered = false
  const thinkingByBlock = new Map<string, string>()
  let liveTools: readonly ChatToolBlock[] = []
  let pendingTextDelta = ''
  let pendingThinkingDirty = false
  let deltaRafId: number | null = null
  let disposed = false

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
    const combinedThinking = thinkingDirty ? joinThinking(thinkingByBlock) : undefined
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
    host.updateEntry(userId, (m) =>
      m.deliveryState === 'Delivered' ? m : { ...m, deliveryState: 'Delivered' },
    )
  }

  /** Shows the tool calls as they stand. */
  const showTools = () => {
    const toolCalls = liveTools
    updateAssistant((m) => ({ ...m, toolCalls }), 'Streaming')
  }
  /** Shows the tool calls of a reply that goes on. */
  const showRunningTools = () => {
    const toolCalls = liveTools
    updateAssistant((m) => ({ ...m, deliveryState: promoteStreaming(m.deliveryState), toolCalls }), 'Streaming')
  }

  // TOOL_RESULT_READY can precede the enclosing turn record. A continuation
  // checkpoint and RUN_FINISHED both follow it. Only inspect this stream.
  const streamEpoch = currentSessionEpoch()
  const loadCompletedConnectors = () => {
    const mode = expansion.currentPrefs().tools
    if (disposed || !isEpochCurrent(streamEpoch) || mode === 'hidden') return
    const expanded = expansion.currentCards()
    if (expanded[groupKey] === false) return
    liveTools.forEach((tool, index) => {
      const id = tool.executionId
      if (!id || toolStatusMeta(tool.status).tone === 'bad') return
      const explicit = expanded[toolCardKey(assistantId, tool, index)] ?? expanded[executionKey(id)]
      if (explicit === false) return
      const prior = toolResults.current()[id]
      if (prior && prior.status !== 'pending' && prior.status !== 'loading') return
      // READY can precede the enclosing turn and carries no image hint.
      // Finish only reads already requested for an open, unknown tool.
      const opened = explicit ?? (mode === 'full')
      const requested = (explicit === true || (opened && !!prior)) && readOnOpen(tool)
      if (requested || connectorTemplate(tool.name)) {
        void toolResults.request(id, 'settled')
      }
    })
  }

  /** Writes the last text and settles the tools still open. Answers the tool calls the row ends with. */
  const settle = (settleTool: (tool: ChatToolBlock) => ChatToolBlock) => {
    flushPendingDeltas()
    const settled = liveTools.map(settleTool)
    liveTools = settled
    return (m: ChatTranscriptEntry) => (settled.length > 0 ? settled : m.toolCalls?.map(settleTool))
  }

  const callbacks: StreamKeeperChatCallbacks = {
    onBatchBound: opts.onBatchBound,
    onAccepted: (info) => {
      acceptedByServer = true
      userMarkedDelivered = info.state !== 'Queued'
      opts.onServerAccepted?.()
      if (info.controlToken) host.setControlToken(info.controlToken)
      const accepted = acceptedReplyState(info.state)
      const interruptProblem = info.interruptProblem
      host.updateEntry(userId, (m) => ({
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
      cancelDeltaRaf()
      pendingTextDelta = ''
      pendingThinkingDirty = false
      thinkingByBlock.clear()
      liveTools = []
      updateAssistant((m) => ({
        ...m,
        content: '',
        // The turn that an earlier run named does not own what this one writes.
        turnRef: undefined,
        thinking: undefined,
        toolCalls: undefined,
        attachments: undefined,
        retainedImages: undefined,
        providerRetry: undefined,
        runtimeAttempt: attempt ?? m.runtimeAttempt,
        deliveryState: 'Streaming',
      }), 'Streaming')
    },
    onProviderRetry: (providerRetry) => {
      updateAssistant((m) => (m.content === ''
        ? { ...m, providerRetry, deliveryState: promoteStreaming(m.deliveryState) }
        : m), 'Streaming')
    },
    onStreamProtocolError: ({ message, quarantinedStreamKey }) => {
      if (quarantinedStreamKey !== undefined) liveTools = toolQuarantined(liveTools, quarantinedStreamKey)
      const toolCalls = liveTools
      updateAssistant((m) => ({
        ...m,
        toolCalls: quarantinedStreamKey === undefined ? m.toolCalls : toolCalls,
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
    onThinkingDelta: (delta, blockKey) => {
      markUserDelivered()
      thinkingByBlock.set(blockKey, (thinkingByBlock.get(blockKey) ?? '') + delta)
      pendingThinkingDirty = true
      scheduleDeltaFlush()
    },
    onThinkingSnapshot: (snapshot, blockKey) => {
      markUserDelivered()
      thinkingByBlock.set(blockKey, snapshot)
      pendingThinkingDirty = false
      flushPendingDeltas()
      const combined = joinThinking(thinkingByBlock)
      updateAssistant((m) => ({
        ...m,
        thinking: combined,
        deliveryState: promoteStreaming(m.deliveryState),
      }), 'Streaming')
    },
    onAttachment: (event) => {
      markUserDelivered()
      if (event.role === 'user') {
        host.updateEntry(userId, (m) => ({
          ...m,
          attachments: dedupeAttachments([...(m.attachments ?? []), event.attachment]),
        }))
        return
      }
      if (event.toolCallId) liveTools = toolAttachmentReceived(liveTools, event.toolCallId, event.attachment)
      const toolCalls = liveTools
      updateAssistant((m) => ({
        ...m,
        attachments: dedupeAttachments([...(m.attachments ?? []), event.attachment]),
        toolCalls: event.toolCallId && toolCalls.length > 0 ? toolCalls : m.toolCalls,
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
    onToolStart: (toolName, toolCallId, streamKey) => {
      liveTools = toolStarted(liveTools, toolName, toolCallId, streamKey)
      if (liveTools.length > 1) expansion.openGroup(groupKey)
      showRunningTools()
    },
    onToolAdmitted: (toolName, toolCallId, streamKey) => {
      const index = findToolCallIndex(liveTools, { toolCallId, streamKey })
      const before = liveTools[index]
      liveTools = toolAdmitted(liveTools, toolName, toolCallId, streamKey)
      // The card was drawn under its position; from here on it has the stream's key.
      if (before && !before.streamKey) {
        const wasOpen = expansion.currentCards()[toolCardKey(assistantId, before, index)]
        if (wasOpen !== undefined) expansion.setCard(toolCardKey(assistantId, { streamKey }, index), wasOpen)
      }
      showTools()
    },
    onToolArgsDelta: (toolCallId, delta, streamKey) => {
      liveTools = toolArgsAppended(liveTools, toolCallId, delta, streamKey)
      showRunningTools()
    },
    onToolArgsSnapshot: (toolCallId, snapshot, streamKey) => {
      liveTools = toolArgsReplaced(liveTools, toolCallId, snapshot, streamKey)
      showRunningTools()
    },
    onToolEnd: (toolCallId, streamKey) => {
      liveTools = toolCallSent(liveTools, toolCallId, streamKey)
      showTools()
    },
    onToolResultReady: (info) => {
      const { executionId, toolCallId, streamKey } = info
      liveTools = toolResultReady(liveTools, info)
      const index = findToolCallIndex(liveTools, { toolCallId, streamKey })
      const cardKey = toolCardKey(assistantId, liveTools[index], index)
      const explicitOpen = expansion.currentCards()[cardKey]
      const isCardOpen = explicitOpen ?? expansion.currentPrefs().tools === 'full'
      if (explicitOpen !== undefined) expansion.setCard(cardKey, explicitOpen, executionId)
      showTools()
      if (
        canAccessKeeperPrivateContent(host.ownership, authSession.peek())
        && expansion.currentPrefs().tools !== 'hidden'
        && expansion.currentCards()[groupKey] !== false
        && isCardOpen
      ) {
        void toolResults.request(executionId)
      }
    },
    onNativeToolProgress: (info) => {
      liveTools = nativeToolProgressed(liveTools, info)
      showRunningTools()
    },
    onNativeToolEnd: (info) => {
      liveTools = nativeToolEnded(liveTools, info)
      showTools()
    },
    onToolApprovalRequested: (info) => {
      liveTools = toolApprovalRequested(liveTools, info)
      showRunningTools()
    },
    onToolApprovalSettled: (info) => {
      liveTools = toolApprovalSettled(liveTools, info)
      const toolCalls = liveTools
      updateAssistant((m) => ({
        ...m,
        toolCalls: toolCalls.length > 0 ? toolCalls : m.toolCalls,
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
        turnRef,
      }), 'Streaming')
      if (turnOutcome === 'external_effect_pending') opts.onWaiting()
    },
    onError: (msg) => {
      const toolCallsOf = settle(settleToolAtRunError)
      host.updateEntry(userId, (m) => ({
        ...m,
        deliveryState: acceptedByServer ? 'Delivered' : 'Failed',
      }))
      updateAssistant((m) => ({
        ...m,
        deliveryState: 'Failed',
        errorDetail: msg,
        toolCalls: toolCallsOf(m),
      }), 'Failed')
    },
    onStopped: () => {
      markUserDelivered()
      const toolCallsOf = settle(settleToolAtRunEnd)
      updateAssistant((m) => ({
        ...m,
        deliveryState: 'Delivered',
        providerRetry: undefined,
        // The stop cut the model's stream, which was reported as broken.
        streamNotices: m.streamNotices?.filter(({ kind }) => kind !== 'protocol_error'),
        stoppedTurn: true,
        toolCalls: toolCallsOf(m),
      }), 'Delivered')
    },
    onCancelled: () => {
      // Cancelled while queued: before any turn, or a continuation put back
      // in the queue after its turns ran. Those turns' tools settle as at
      // a finished run's end. The row reads the same as a response that
      // opened on a Cancelled operation.
      markUserDelivered()
      const toolCallsOf = settle(settleToolAtRunEnd)
      const cancelled = acceptedReplyState('Cancelled')
      updateAssistant((m) => ({
        ...m,
        deliveryState: cancelled.delivery,
        errorDetail: cancelled.detail ?? m.errorDetail,
        toolCalls: toolCallsOf(m),
      }), cancelled.delivery)
    },
    onFinished: () => {
      markUserDelivered()
      const toolCallsOf = settle(settleToolAtRunEnd)
      loadCompletedConnectors()
      updateExistingAssistant((m) => ({
        ...m,
        deliveryState: m.deliveryState === 'Failed' ? 'Failed' : 'Delivered',
        toolCalls: toolCallsOf(m),
      }))
    },
  }

  return {
    callbacks,
    showWords: (text) => {
      pendingTextDelta = ''
      if (text === '') {
        updateExistingAssistant((m) => (m.content === '' ? m : { ...m, content: '' }))
        return
      }
      markUserDelivered()
      updateAssistant((m) => ({
        ...m,
        content: text,
        providerRetry: undefined,
        deliveryState: promoteStreaming(m.deliveryState),
      }), 'Streaming')
    },
    flush: flushPendingDeltas,
    flushAndCancel: () => {
      flushPendingDeltas()
      disposed = true
    },
    cancelPending: () => {
      disposed = true
      cancelDeltaRaf()
      pendingTextDelta = ''
      pendingThinkingDirty = false
    },
  }
}
