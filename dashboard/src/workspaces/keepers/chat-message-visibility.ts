/** Decisions shared by the rendered message and links to the same message. */
import type { ChatBlockPrefs, ParsedTranscriptEntry } from './chat-blocks'
import type { ChatTranscriptEntry } from './types'

export function isAwaitingReply(msg: ChatTranscriptEntry): boolean {
  return msg.deliveryState === 'Streaming' || msg.deliveryState === 'Pending_processing'
}

export function completedReply({ msg, blocks }: ParsedTranscriptEntry): boolean {
  return msg.role === 'assistant' && blocks.bodyText.trim().length > 0
    && (msg.kind === undefined || msg.kind === 'chat' || msg.kind === 'autonomous')
    && (msg.deliveryState === undefined || msg.deliveryState === 'Delivered' || msg.deliveryState === 'Cut_recovered')
    && !msg.errorDetail && !msg.stoppedTurn
}

/** Operator replies have no turn evidence. The message uses the same gate. */
export function canShowEvidence(entry: ParsedTranscriptEntry, canReadPrivate: boolean): boolean {
  return canReadPrivate && completedReply(entry) && entry.msg.deliveryProvenance?.delivery_key.kind !== 'operator_reply'
}

export function visibleTrace({ blocks }: ParsedTranscriptEntry, prefs: ChatBlockPrefs) {
  return {
    showsThinking: Boolean(blocks.thinkingText && prefs.thinking !== 'hidden'),
    showsTools: blocks.toolBlocks.length > 0 && prefs.tools !== 'hidden',
    showsMemory: blocks.memoryItems.length > 0 && prefs.internal === 'shown',
    showsAutonomous: blocks.autonomousSummary !== null && prefs.internal === 'shown',
  }
}
