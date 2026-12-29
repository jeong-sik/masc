import { graphql } from 'relay-runtime'
import type { KeeperChatDelegationReplyQuery } from '../__generated__/KeeperChatDelegationReplyQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { ok } from '../lib/result'

const query = graphql`
  query KeeperChatDelegationReplyQuery(
    $keeper: String!
    $turn: String!
    $peer: String!
    $operation: String!
    $execution: String!
  ) {
    keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {
      replyText(peer: $peer, operationRef: $operation, executionTurnRef: $execution)
    }
  }
`

export type DelegatedReply = KeeperChatDelegationReplyQuery['variables']

/** Never include private chat text in the status query or the shared Relay store. */
export async function fetchDelegatedReply(selection: DelegatedReply, signal: AbortSignal) {
  const result = await fetchRelaySnapshot<KeeperChatDelegationReplyQuery>(query, selection, {
    signal, privateVariables: true,
  })
  if (!result.ok) return result
  const text = result.value.keeperTurnCollaboration?.replyText
  return ok(typeof text === 'string' && text.trim() ? text : null)
}
