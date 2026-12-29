import { graphql } from 'relay-runtime'
import type { KeeperChatDelegationReplyQuery } from '../__generated__/KeeperChatDelegationReplyQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { accessLost, type ApiError } from '../core/transport'
import { ok, type Result } from '../lib/result'

const query = graphql`
  query KeeperChatDelegationReplyQuery(
    $keeper: String!
    $turn: String!
    $peer: String!
    $operation: String!
    $execution: String!
  ) {
    keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {
      reply(peer: $peer, operationRef: $operation, executionTurnRef: $execution) {
        status
        text
      }
    }
  }
`

export type DelegatedReply = KeeperChatDelegationReplyQuery['variables']
type Reading =
  | { readonly status: 'AVAILABLE'; readonly text: string }
  | { readonly status: 'MISSING' | 'AMBIGUOUS' | 'UNREADABLE' | 'UNAVAILABLE' | 'REJECTED' }

/** Never include private chat text in the status query or the shared Relay store. */
export async function fetchDelegatedReply(selection: DelegatedReply, signal: AbortSignal): Promise<Result<Reading, ApiError>> {
  const result = await fetchRelaySnapshot<KeeperChatDelegationReplyQuery>(query, selection, {
    signal, privateVariables: true,
  })
  if (!result.ok) {
    if (accessLost(result.error)) return ok({ status: 'UNAVAILABLE' })
    if (result.error.code === 'graphql_error' || result.error.kind === 'validation') return ok({ status: 'REJECTED' })
    return result
  }
  const reply = result.value.keeperTurnCollaboration?.reply
  if (!reply) return ok({ status: 'UNAVAILABLE' })
  switch (reply.status) {
    case 'AVAILABLE':
      return typeof reply.text === 'string' && reply.text.trim()
        ? ok({ status: 'AVAILABLE', text: reply.text }) : ok({ status: 'UNREADABLE' })
    case 'MISSING':
    case 'AMBIGUOUS':
    case 'UNREADABLE': return ok({ status: reply.status })
    default: return ok({ status: 'REJECTED' })
  }
}
