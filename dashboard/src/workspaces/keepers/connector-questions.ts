import { graphql } from 'relay-runtime'
import type { ConnectorQuestionsQuery, ConnectorQuestionsQuery$data } from '../../__generated__/ConnectorQuestionsQuery.graphql'
import { fetchRelaySnapshot } from '../../core/relay-environment'

// Keep the answer state, request time and original question together. The
// published Ask projection identifies answered questions, never answer text.
const query = graphql`
  query ConnectorQuestionsQuery($resolvedWithinMinutes: Int) {
    keeperAsks(includeResolved: true, resolvedWithinMinutes: $resolvedWithinMinutes) {
      __typename
      ... on KeeperAsksList {
        returned
        olderByKeeper { keeperName count }
        asks {
          id
          askId
          keeperName
          viewerCanAnswer
          askedAt
          taskId
          goalId
          context
          returnsTo
          questions {
            questionId
            header
            prompt
            mode
            freeText { allowed hint }
            choices { choiceId label description }
          }
          resolution {
            __typename
            ... on KeeperAskOpen { open }
            ... on KeeperAskAnswered { answeredAt answeredQuestionIds }
            ... on KeeperAskWithdrawn { withdrawnAt reason }
          }
        }
      }
    }
  }
`

export type TimelineAsk = Extract<ConnectorQuestionsQuery$data['keeperAsks'], { __typename: 'KeeperAsksList' }>['asks'][number]

export const questionHistoryHours = 24

export async function readTimelineAsks(signal: AbortSignal, readers: ReadonlySet<string>, recent: boolean, noStore = false) {
  const resolvedWithinMinutes = recent ? questionHistoryHours * 60 : null
  const result = await fetchRelaySnapshot<ConnectorQuestionsQuery>(query, { resolvedWithinMinutes }, { signal, noStore })
  if (!result.ok) throw new Error(result.error.message)
  const data = result.value.keeperAsks
  if (data?.__typename !== 'KeeperAsksList' || !Array.isArray(data.asks) || data.returned !== data.asks.length) {
    throw new Error('질문 목록을 확인할 수 없습니다.')
  }
  if (!Array.isArray(data.olderByKeeper)) throw new Error('이전 질문의 범위를 확인할 수 없습니다.')
  const counted = new Set<string>()
  const earlierByKeeper = new Map<string, number>()
  for (const { keeperName, count } of data.olderByKeeper) {
    if (!recent || !keeperName || !Number.isSafeInteger(count) || count < 1 || counted.has(keeperName)) {
      throw new Error('이전 질문의 건수를 확인할 수 없습니다.')
    }
    counted.add(keeperName)
    if (readers.has(keeperName)) earlierByKeeper.set(keeperName, count)
  }
  return { rows: data.asks.filter(ask => readers.has(ask.keeperName)), earlierByKeeper }
}
