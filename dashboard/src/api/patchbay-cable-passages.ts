import { graphql } from 'relay-runtime'
import type { PatchbayCablePassagesQuery } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'

const patchbayCablePassagesQuery = graphql`
  query PatchbayCablePassagesQuery(
    $patchId: String!
    $cableId: String!
    $fromJack: String!
    $toJack: String!
    $limit: Int!
    $historyForEvent: String
    $pinnedKeeper: String
    $page: PatchbayPassagePageInput
    $earlier: PatchbayEarlierTurnsInput
  ) {
    patchbayCablePassages(
      patchId: $patchId
      cableId: $cableId
      fromJack: $fromJack
      toJack: $toJack
      limit: $limit
      historyForEvent: $historyForEvent
      page: $page
      earlier: $earlier
    ) {
      __typename
      ... on PatchbayCablePassageLines {
        total
        currentCursor
        nextCursor
        newest {
          at
          subjectKey
          patchRevision
          verificationId
          channelId
          keeperName
          outcome
          undelivered
          refusalDetail
          inQueue
          eventRef
          turnHistory {
            queueSample {
              observedAt
              current { turnRef startedAt wakeSource pendingTools }
            }
            runningSince
            runningRef
            boundary
            waitCoverage
            before
            overlaps {
              activity
              turn { turnRef openedAt closedAt callsUntil outcome }
            }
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
        pinnedKeeperReadable(keeperName: $pinnedKeeper)
        unreadQueues
      }
      ... on PatchbayCablePassageLinesUnreadable {
        detail
      }
    }
  }
`

export function fetchCablePassages(variables: PatchbayCablePassagesQuery['variables'], signal: AbortSignal) {
  return fetchRelaySnapshot<PatchbayCablePassagesQuery>(patchbayCablePassagesQuery, variables, {
    signal, privateVariables: true,
  })
}
