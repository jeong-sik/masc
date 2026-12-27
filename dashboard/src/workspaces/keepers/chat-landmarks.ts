/** A shortcut into the visible conversation. No new read, expansion or preference change. */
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
  readonly label: string
  readonly find: (chat: VisibleChat) => ChatTarget | undefined
}

function latest(chat: VisibleChat, matches: (item: TranscriptDisplayItem) => boolean) {
  for (let index = chat.items.length - 1; index >= 0; index--) {
    const item = chat.items[index]!
    if (matches(item)) return item
  }
  return undefined
}

function recent(label: string, matches: (entry: ParsedTranscriptEntry, chat: VisibleChat) => boolean): Interest {
  return { label, find: chat => latest(chat, item => item.kind === 'message' && matches(item.entry, chat)) }
}

const interests: Readonly<Record<ChatTopic, Interest>> = {
  ownerInput: recent('운영자 입력', ({ msg }) => msg.role === 'user' && msg.speakerAuthority === 'owner'),
  runningTurn: {
    label: '진행 중인 턴',
    find: chat => chat.activeTurn === 'live-card' ? 'live-card'
      : latest(chat, item => item.kind === 'message'
        && item.entry.msg.role === 'assistant' && item.entry.msg.deliveryState === 'Streaming')
        ?? chat.activeTurn ?? undefined,
  },
  tools: {
    label: '도구 실행',
    find: chat => latest(chat, item => item.kind === 'message'
      ? recordedTool(item.entry, chat.prefs)
      : item.entries.some(entry => recordedTool(entry, chat.prefs))),
  },
  queue: { label: '대화 대기열', find: chat => chat.hasQueue ? 'queue' : undefined },
  answer: recent('최근 답변', completedReply),
  broadcast: recent('방송', ({ msg }) => msg.surface?.kind === 'broadcast'),
  external: recent('외부 채널', ({ msg }) => {
    const source = msg.surface?.kind
    return source === 'discord' || source === 'slack' || source === 'telegram' || source === 'webhook' || source === 'gate'
  }),
  attachment: recent('첨부 파일', ({ msg }) => entryDisplayAttachments(msg).length > 0),
  memory: recent('메모리 회상', (entry, chat) => visibleTrace(entry, chat.prefs).showsMemory
    && (entry.msg.kind === 'memory_recall' || Boolean(entry.msg.memoryItems?.length))),
  autonomous: recent('자율 턴', (entry, chat) => visibleTrace(entry, chat.prefs).showsAutonomous
    && (entry.msg.kind === 'autonomous' || entry.msg.autonomousTurn === true)),
  evidence: recent('답변 근거', (entry, chat) => canShowEvidence(entry, chat.canReadPrivate)),
  interruption: {
    label: '오류와 재시도',
    find: chat => chat.failedCard ? 'live-card' : latest(chat, item =>
      item.kind === 'message' && hasInterruption(item.entry.msg, chat.canReadPrivate)),
  },
  utterance: recent('마지막 발화', ({ msg, blocks }) =>
    (msg.role === 'user' || msg.role === 'assistant') && Boolean(blocks.bodyText)),
  pending: recent('응답 대기·수신', ({ msg }) => msg.role === 'assistant' && isAwaitingReply(msg)),
}

export function chatInterest(picture: PictureId): string {
  return interests[chatTopics[picture]].label
}

/** Inspect only what the chat is already showing, in the order it is shown.
 * Keep the row itself, since an id from a tool group may also name a message. */
export function chatLandmark(picture: PictureId | null, chat: VisibleChat) {
  if (picture === null) return null
  const interest = interests[chatTopics[picture]]
  const target = interest.find(chat)
  return target === undefined ? null : { label: interest.label, target }
}
