import { graphql } from 'relay-runtime'
import type { ConnectorQuestionsQuery, ConnectorQuestionsQuery$data } from '../../__generated__/ConnectorQuestionsQuery.graphql'
import { fetchRelaySnapshot } from '../../core/relay-environment'

// Keep the answer state, request time and original question together. The
// published Ask projection identifies answered questions, never answer text.
const query = graphql`
  query ConnectorQuestionsQuery {
    keeperAsks(includeResolved: true) {
      __typename
      ... on KeeperAsksList {
        returned
        asks {
          id
          askId
          keeperName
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

export async function readTimelineAsks(signal: AbortSignal): Promise<readonly TimelineAsk[]> {
  const result = await fetchRelaySnapshot<ConnectorQuestionsQuery>(query, {}, { signal })
  if (!result.ok) throw new Error(result.error.message)
  const data = result.value.keeperAsks
  if (data?.__typename !== 'KeeperAsksList' || !Array.isArray(data.asks) || data.returned !== data.asks.length) {
    throw new Error('질문 목록을 확인할 수 없습니다.')
  }
  return data.asks
}
