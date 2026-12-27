/** Personal conversations expose pairs of questions and outcomes, plus the
 * current request. No private workspace transcript or inferred activity. */
import type { BilingualCopy } from '../../lib/copy'
import type { PictureId } from '../../lib/picture-names'
import { chatTopics, type ChatTopic } from './chat-topics'
import type { PersonalConversationTurn, PersonalTurnOutcome } from './personal-keepers-wire'

interface Conversation {
  readonly turns: readonly PersonalConversationTurn[]
  readonly ephemeral: boolean
  readonly sending: boolean
}

type Target = PersonalConversationTurn | PersonalTurnOutcome
  | 'ephemeral-input' | 'ephemeral-answer' | 'outgoing' | 'pending'

interface Interest {
  readonly label: BilingualCopy
  readonly find: (chat: Conversation) => Target | undefined
}

function latestOutcome({ turns }: Conversation, matches: (outcome: PersonalTurnOutcome) => boolean): PersonalTurnOutcome | undefined {
  for (let index = turns.length - 1; index >= 0; index--) {
    const { outcome } = turns[index]!
    if (matches(outcome)) return outcome
  }
  return undefined
}

const interests: Readonly<Partial<Record<ChatTopic, Interest>>> = {
  ownerInput: {
    label: { ko: '내 질문', en: 'My question' },
    find: ({ sending, ephemeral, turns }) =>
      sending ? 'outgoing' : ephemeral ? 'ephemeral-input' : turns.at(-1),
  },
  answer: {
    label: { ko: '최근 답변', en: 'Latest reply' },
    find: chat => chat.ephemeral ? 'ephemeral-answer' : latestOutcome(chat, result => result.outcome === 'answered'),
  },
  interruption: {
    label: { ko: '실패·미기록', en: 'Failed or unrecorded' },
    find: chat => latestOutcome(chat, result => result.outcome === 'failed' || result.outcome === 'unrecorded'),
  },
  utterance: {
    label: { ko: '마지막 발화', en: 'Last message' },
    find: ({ sending, ephemeral, turns }) => {
      if (sending) return 'outgoing'
      if (ephemeral) return 'ephemeral-answer'
      const last = turns.at(-1)
      return last?.outcome.outcome === 'answered' ? last.outcome : last
    },
  },
  pending: { label: { ko: '응답 대기', en: 'Awaiting reply' }, find: chat => chat.sending ? 'pending' : undefined },
}

/** An unsupported topic only changes the picture. A pending read has no
 * destination, even while rows from the previous conversation remain. */
export function personalLandmark(picture: PictureId, chat: Conversation | null) {
  const interest = interests[chatTopics[picture]]
  if (!interest) return null
  return { label: interest.label, target: chat ? interest.find(chat) : undefined }
}
