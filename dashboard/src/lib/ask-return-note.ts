import type { KeeperAskReturnsTo } from '../__generated__/KeeperAsksOpenQuery.graphql'

/**
 * What the operator should know before answering: where the Keeper may go on
 * speaking once it has the answer. Null when the answer returns to the Keeper
 * alone, or to a place this build does not name.
 */
export function askReturnNote(returnsTo: KeeperAskReturnsTo): string | null {
  switch (returnsTo) {
    case 'SLACK_DIRECT_MESSAGE':
      return '답하면 Keeper가 질문이 나온 Slack DM에서 이어 말할 수 있습니다.'
    case 'SLACK_CONVERSATION':
      return '답하면 Keeper가 질문이 나온 Slack 대화에서 이어 말할 수 있습니다. 그 대화에 있는 사람들이 볼 수 있습니다.'
    case 'DISCORD_CONVERSATION':
      return '답하면 Keeper가 질문이 나온 Discord 대화에서 이어 말할 수 있습니다. 그 대화에 있는 사람들이 볼 수 있습니다.'
    case 'KEEPER':
    case 'ELSEWHERE':
      return null
    default: {
      const unnamed: '%future added value' = returnsTo
      void unnamed
      return null
    }
  }
}
