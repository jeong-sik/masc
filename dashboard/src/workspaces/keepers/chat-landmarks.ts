/** A shortcut into the visible conversation. No new read, expansion or preference change. */
import type { BilingualCopy } from '../../lib/copy'
import type { PictureId } from '../../lib/picture-names'
import type { ChatBlockPrefs, ParsedTranscriptEntry, TranscriptDisplayItem } from './chat-blocks'
import { entryDisplayAttachments } from './chat-message-labels'
import { canShowEvidence, completedReply, isAwaitingReply, visibleTrace } from './chat-message-visibility'
import { chatTopics, type ChatTopic } from './chat-topics'
import type { ChatTranscriptEntry } from './types'

export interface VisibleChat {
  readonly items: readonly TranscriptDisplayItem[]
  readonly prefs: ChatBlockPrefs
  readonly canReadPrivate: boolean
  readonly activeTurn: 'live-card' | 'progress' | null
  readonly failedCard: boolean
  readonly hasQueue: boolean
}

export type ChatTarget = TranscriptDisplayItem | 'live-card' | 'progress' | 'queue'

/** A tool-shaped JSON example in prose can have a legacy display block.
 * Only recorded tool rows and calls identify a tool destination. */
function recordedTool(entry: ParsedTranscriptEntry, prefs: ChatBlockPrefs): boolean {
  const { msg } = entry
  return visibleTrace(entry, prefs).showsTools && (msg.role === 'tool'
    || msg.kind === 'tool_call' || msg.kind === 'tool_result'
    || msg.toolCalls?.some(call => !call.inferredName) === true)
}

function hasInterruption(msg: ChatTranscriptEntry, privateRead: boolean): boolean {
  return msg.role === 'request_failure' || Boolean(msg.errorDetail) || msg.deliveryState === 'Failed'
    || msg.deliveryState === 'Cut_recovered' || (privateRead && msg.cutStream === true)
    || msg.providerRetry != null || msg.streamNotices?.some(n => n.kind === 'protocol_error' || n.kind === 'interrupt') === true
}

interface Interest {
  readonly label: BilingualCopy
  readonly find: (chat: VisibleChat) => ChatTarget | undefined
}

function latest(chat: VisibleChat, matches: (item: TranscriptDisplayItem) => boolean) {
  for (let index = chat.items.length - 1; index >= 0; index--) {
    const item = chat.items[index]!
    if (matches(item)) return item
  }
  return undefined
}

function recent(label: BilingualCopy, matches: (entry: ParsedTranscriptEntry, chat: VisibleChat) => boolean): Interest {
  return { label, find: chat => latest(chat, item => item.kind === 'message' && matches(item.entry, chat)) }
}

const interests: Readonly<Record<ChatTopic, Interest>> = {
  ownerInput: recent({ ko: '운영자 입력', en: 'Operator input' }, ({ msg }) => msg.role === 'user' && msg.speakerAuthority === 'owner'),
  runningTurn: {
    label: { ko: '진행 중인 턴', en: 'Active turn' },
    find: chat => chat.activeTurn === 'live-card' ? 'live-card'
      : latest(chat, item => item.kind === 'message'
        && item.entry.msg.role === 'assistant' && item.entry.msg.deliveryState === 'Streaming')
        ?? chat.activeTurn ?? undefined,
  },
  tools: {
    label: { ko: '도구 실행', en: 'Tool use' },
    find: chat => latest(chat, item => item.kind === 'message'
      ? recordedTool(item.entry, chat.prefs)
      : item.entries.some(entry => recordedTool(entry, chat.prefs))),
  },
  queue: { label: { ko: '대화 대기열', en: 'Queued messages' }, find: chat => chat.hasQueue ? 'queue' : undefined },
  answer: recent({ ko: '최근 답변', en: 'Latest reply' }, completedReply),
  broadcast: recent({ ko: '방송', en: 'Broadcast' }, ({ msg }) => msg.surface?.kind === 'broadcast'),
  external: recent({ ko: '외부 채널', en: 'External channel' }, ({ msg }) => {
    const source = msg.surface?.kind
    return source === 'discord' || source === 'slack' || source === 'telegram' || source === 'webhook' || source === 'gate'
  }),
  attachment: recent({ ko: '첨부 파일', en: 'Attachment' }, ({ msg }) => entryDisplayAttachments(msg).length > 0),
  memory: recent({ ko: '메모리 회상', en: 'Recalled memory' }, (entry, chat) => visibleTrace(entry, chat.prefs).showsMemory
    && (entry.msg.kind === 'memory_recall' || Boolean(entry.msg.memoryItems?.length))),
  autonomous: recent({ ko: '자율 턴', en: 'Autonomous turn' }, (entry, chat) => visibleTrace(entry, chat.prefs).showsAutonomous
    && (entry.msg.kind === 'autonomous' || entry.msg.autonomousTurn === true)),
  evidence: recent({ ko: '답변 근거', en: 'Reply evidence' }, (entry, chat) => canShowEvidence(entry, chat.canReadPrivate)),
  interruption: {
    label: { ko: '오류와 재시도', en: 'Errors and retries' },
    find: chat => chat.failedCard ? 'live-card' : latest(chat, item =>
      item.kind === 'message' && hasInterruption(item.entry.msg, chat.canReadPrivate)),
  },
  utterance: recent({ ko: '마지막 발화', en: 'Last message' }, ({ msg, blocks }) =>
    (msg.role === 'user' || msg.role === 'assistant') && Boolean(blocks.bodyText)),
  pending: recent({ ko: '응답 대기·수신', en: 'Pending or streaming reply' }, ({ msg }) => msg.role === 'assistant' && isAwaitingReply(msg)),
}

/** Inspect only what the chat is already showing, in the order it is shown.
 * Keep the row itself, since an id from a tool group may also name a message.
 * The picker can still explain a topic when the row isn't available. */
export function chatLandmark(picture: PictureId, chat: VisibleChat) {
  const interest = interests[chatTopics[picture]]
  return { label: interest.label, target: interest.find(chat) }
}
