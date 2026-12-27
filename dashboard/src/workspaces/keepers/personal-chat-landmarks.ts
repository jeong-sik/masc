/** Personal conversations expose pairs of questions and outcomes, plus the
 * current request. No private workspace transcript or inferred activity. */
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
  readonly label: string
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
    label: '내 질문',
    find: ({ sending, ephemeral, turns }) =>
      sending ? 'outgoing' : ephemeral ? 'ephemeral-input' : turns.at(-1),
  },
  answer: {
    label: '최근 답변',
    find: chat => chat.ephemeral ? 'ephemeral-answer' : latestOutcome(chat, result => result.outcome === 'answered'),
  },
  interruption: {
    label: '실패·미기록',
    find: chat => latestOutcome(chat, result => result.outcome === 'failed' || result.outcome === 'unrecorded'),
  },
  utterance: {
    label: '마지막 발화',
    find: ({ sending, ephemeral, turns }) => {
      if (sending) return 'outgoing'
      if (ephemeral) return 'ephemeral-answer'
      const last = turns.at(-1)
      return last?.outcome.outcome === 'answered' ? last.outcome : last
    },
  },
  pending: { label: '응답 대기', find: chat => chat.sending ? 'pending' : undefined },
}

export function personalInterest(id: PictureId) {
  return interests[chatTopics[id]]?.label
}

export function personalLandmark(picture: PictureId | null, chat: Conversation) {
  const interest = picture && interests[chatTopics[picture]]
  if (!interest) return null
  const target = interest.find(chat)
  return target === undefined ? null : { label: interest.label, target }
}
