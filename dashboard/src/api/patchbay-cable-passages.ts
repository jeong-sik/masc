import { graphql } from 'relay-runtime'
import type { PatchbayCablePassagesQuery } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { fetchRelayQuery } from '../core/relay-environment'
import { getPatchbayEnvironment } from './patchbay-environment'

const patchbayCablePassagesQuery = graphql`
  query PatchbayCablePassagesQuery(
    $patchId: String!
    $cableId: String!
    $fromJack: String!
    $toJack: String!
    $limit: Int!
    $historyForEvent: String
  ) {
    patchbayCablePassages(
      patchId: $patchId
      cableId: $cableId
      fromJack: $fromJack
      toJack: $toJack
      limit: $limit
      historyForEvent: $historyForEvent
    ) {
      __typename
      ... on PatchbayCablePassageLines {
        total
        newest {
          at
          subjectKey
          verificationId
          channelId
          keeperName
          outcome
          undelivered
          refusalDetail
          inQueue
          eventRef
          turnHistory {
            runningSince
            runningRef
            boundary
            attempts {
              turnRef
              openedAt
              closedAt
              callsUntil
              outcome
            }
          }
        }
        waiting {
          rowCount
          oldestAt
        }
        unreadQueues
      }
      ... on PatchbayCablePassageLinesUnreadable {
        detail
      }
    }
  }
`

export function fetchCablePassages(variables: PatchbayCablePassagesQuery['variables'], signal: AbortSignal) {
  return fetchRelayQuery<PatchbayCablePassagesQuery>(patchbayCablePassagesQuery, variables, {
    signal, environment: getPatchbayEnvironment(),
  })
}
