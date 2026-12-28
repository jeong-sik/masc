/**
 * A query a person starts with a button, for a list the screen does not read
 * by itself.
 */

import { useState } from 'react'
import { useQueryLoader, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import type { GraphQLTaggedNode, OperationType } from 'relay-runtime'
import { fetchRelayQuery, type FetchRelayQueryOptions } from '../../core/relay-environment'

/** Where the read stands. A reread, also one that fails, keeps the answer of the read before it. */
type AskedRead =
  | { readonly kind: 'not_asked' }
  | { readonly kind: 'reading'; readonly answered: boolean }
  | { readonly kind: 'answered' }
  | { readonly kind: 'failed'; readonly answered: boolean; readonly message: string }

function hasAnswer(read: AskedRead): boolean {
  switch (read.kind) {
    case 'not_asked':
      return false
    case 'answered':
      return true
    case 'reading':
    case 'failed':
      return read.answered
  }
}

interface AskedQuery<TQuery extends OperationType> {
  /** The answer to draw, once the store holds one. */
  readonly answer: PreloadedQuery<TQuery> | null
  readonly reading: boolean
  /** Why the last read failed. */
  readonly failure: string | null
  readonly ask: () => void
}

export function useAskedQuery<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  refusal?: FetchRelayQueryOptions<TQuery['response']>['refusal'],
): AskedQuery<TQuery> {
  const environment = useRelayEnvironment()
  const [queryRef, loadQuery] = useQueryLoader<TQuery>(query)
  const [read, setRead] = useState<AskedRead>({ kind: 'not_asked' })
  const answered = hasAnswer(read)
  const ask = () => {
    // `store-only`: the reference retains the query before the read writes
    // the store. The network read is `fetchRelayQuery`, so the answer is
    // drawn only after the store holds it.
    if (queryRef == null) loadQuery(variables, { fetchPolicy: 'store-only' })
    setRead({ kind: 'reading', answered })
    void fetchRelayQuery<TQuery>(query, variables, { environment, refusal }).then((res) => {
      setRead(res.ok ? { kind: 'answered' } : { kind: 'failed', answered, message: res.error.message })
    })
  }
  return {
    answer: answered ? queryRef ?? null : null,
    reading: read.kind === 'reading',
    failure: read.kind === 'failed' ? read.message : null,
    ask,
  }
}
