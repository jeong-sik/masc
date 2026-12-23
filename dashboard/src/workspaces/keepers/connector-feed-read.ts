/**
 * How the connector feed reads its posts: the newest page, and the pages
 * before it (RFC connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useEffect, useRef, useState } from 'react'
import { useQueryLoader, useRelayEnvironment } from 'react-relay'
import { graphql } from 'relay-runtime'
import type { ConnectorFeedReadQuery, ConnectorFeedReadQuery$data } from '../../__generated__/ConnectorFeedReadQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import { accessLost } from '../../core/transport'

/** The most the server gives at once. More posts at once make fuller threads. */
const PAGE_SIZE = 50

/**
 * One page, joined to the list by the fragment's connection. `unread` is asked
 * for beside the fragment: the connection keeps what the last page said, and
 * each page may name other Keepers.
 */
export const feedQuery = graphql`
  query ConnectorFeedReadQuery($first: Int!, $after: String, $keepers: [String!]) {
    ...ConnectorFeed_turns @arguments(first: $first, after: $after, keepers: $keepers)
    connectorTurns(first: $first, after: $after, keepers: $keepers) {
      unread {
        keeperName
        detail
      }
    }
  }
`

/** Keepers whose records a page could not read to the end, and why. */
export type Unread = ConnectorFeedReadQuery$data['connectorTurns']['unread']

/**
 * Where the feed's read stands. One read is out at a time: two together would
 * land in either order, and a page that answers after a reread would put its
 * notices on the new list. `answered` says there are posts to draw: a reread
 * keeps them while it is out and when it fails, and a session that may no
 * longer read them does not.
 */
export type FeedRead =
  | { readonly kind: 'reading_first'; readonly answered: boolean }
  | { readonly kind: 'first_failed'; readonly answered: boolean; readonly message: string }
  | { readonly kind: 'answered' }
  | { readonly kind: 'reading_older' }
  | { readonly kind: 'older_failed'; readonly message: string }

function hasAnswer(read: FeedRead): boolean {
  switch (read.kind) {
    case 'reading_first':
    case 'first_failed':
      return read.answered
    case 'answered':
    case 'reading_older':
    case 'older_failed':
      return true
  }
}

/** Reads the newest page when it mounts. The caller's key changes with `keepers`. */
export function useFeedRead(keepers: readonly string[] | null) {
  const environment = useRelayEnvironment()
  const [queryRef, loadFeedQuery] = useQueryLoader<ConnectorFeedReadQuery>(feedQuery)
  const [read, setRead] = useState<FeedRead>({ kind: 'reading_first', answered: false })
  // What the loaded pages said, one page after the other.
  const [unread, setUnread] = useState<Unread>([])
  const inFlight = useRef<AbortController | null>(null)
  const startRead = (): AbortController => {
    inFlight.current?.abort()
    const controller = new AbortController()
    inFlight.current = controller
    return controller
  }
  /** Whether the read of `controller` is still the current one. A cancelled read's answer is dropped. */
  const endRead = (controller: AbortController): boolean => {
    if (inFlight.current !== controller) return false
    inFlight.current = null
    return true
  }
  const readFirst = () => {
    const variables = { first: PAGE_SIZE, keepers }
    // `store-only`: the reference retains the query before the read writes the
    // store. The network read is `fetchRelayQuery`, so nothing is drawn before
    // the store holds an answer.
    if (queryRef == null) loadFeedQuery(variables, { fetchPolicy: 'store-only' })
    const answered = hasAnswer(read)
    const controller = startRead()
    setRead({ kind: 'reading_first', answered })
    void fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, variables, { environment, signal: controller.signal })
      .then((res) => {
        if (!endRead(controller)) return
        if (res.ok) setUnread(res.value.connectorTurns.unread)
        setRead(res.ok ? { kind: 'answered' }
          : { kind: 'first_failed', answered: answered && !accessLost(res.error), message: res.error.message })
      })
  }
  // Not `usePaginationFragment`: in react-relay 21.0.1 `loadNext` cannot be
  // cancelled, so a late page would reach the list read after it.
  const readOlder = (after: string) => {
    const controller = startRead()
    setRead({ kind: 'reading_older' })
    void fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, { first: PAGE_SIZE, after, keepers }, {
      environment, signal: controller.signal,
    }).then((res) => {
      if (!endRead(controller)) return
      if (res.ok) setUnread(before => [...before, ...res.value.connectorTurns.unread])
      setRead(res.ok ? { kind: 'answered' }
        : accessLost(res.error) ? { kind: 'first_failed', answered: false, message: res.error.message }
        : { kind: 'older_failed', message: res.error.message })
    })
  }
  useEffect(() => {
    readFirst()
    return () => {
      inFlight.current?.abort()
      inFlight.current = null
    }
  }, [])
  return { queryRef: hasAnswer(read) ? queryRef : null, read, unread, readFirst, readOlder }
}
