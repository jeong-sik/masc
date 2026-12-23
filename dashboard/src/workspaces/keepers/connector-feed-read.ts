/**
 * How the connector feed reads its posts: the newest page, the pages before
 * it, and whether newer ones came (RFC
 * connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useEffect, useEffectEvent, useRef, useState } from 'react'
import { loadQuery, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { graphql, type Environment } from 'relay-runtime'
import type { ConnectorFeedNewsQuery } from '../../__generated__/ConnectorFeedNewsQuery.graphql'
import type { ConnectorFeedReadQuery, ConnectorFeedReadQuery$data } from '../../__generated__/ConnectorFeedReadQuery.graphql'
import { sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { fetchRelayQuery, fetchRelaySnapshot } from '../../core/relay-environment'
import { accessLost } from '../../core/transport'

/** The most the server gives at once. More posts at once make fuller threads. */
const PAGE_SIZE = 50

/**
 * From the first notice of a finished turn to the read that looks for its post.
 * The server writes a turn's calls down within half a second of its end, and
 * the turns that end meanwhile are found by the same read.
 */
export const NEWS_DELAY_MS = 2_000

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

/** Which posts the newest page has now. It is read beside the list, which stays as it is. */
const newsQuery = graphql`
  query ConnectorFeedNewsQuery($first: Int!, $keepers: [String!]) {
    connectorTurns(first: $first, keepers: $keepers) {
      edges {
        node {
          id
        }
      }
    }
  }
`

/** Keepers whose records a page could not read to the end, and why. */
export type Unread = ConnectorFeedReadQuery$data['connectorTurns']['unread']

/**
 * Where the feed's read stands. One read is out at a time: two together would
 * land in either order, and a page that answers after a reread would put its
 * notices on the new list.
 */
export type FeedRead =
  | { readonly kind: 'reading_first' }
  | { readonly kind: 'first_failed'; readonly message: string }
  | { readonly kind: 'answered' }
  | { readonly kind: 'reading_older' }
  | { readonly kind: 'older_failed'; readonly message: string }

/** What the last look for newer posts found: the posts of the newest page, the newest first. */
export type News =
  | { readonly kind: 'newest'; readonly ids: readonly string[] }
  | { readonly kind: 'failed'; readonly message: string }

/**
 * How many posts the server has that the list does not. A post can also come
 * between two loaded ones, when its turn's last call was written down late.
 * What follows the last loaded post is on a page that is not loaded. `more`
 * says that no loaded post was reached, so there can be others.
 */
export function waitingPosts(ids: readonly string[], loaded: ReadonlySet<string>): { readonly count: number; readonly more: boolean } {
  let reached = ids.length - 1
  while (reached >= 0 && !loaded.has(ids[reached]!)) reached -= 1
  const ahead = reached === -1 ? ids : ids.slice(0, reached)
  return { count: ahead.filter(id => !loaded.has(id)).length, more: reached === -1 && ids.length === PAGE_SIZE }
}

/** A list the server has answered. The reference keeps its posts in the Relay store. */
export interface HeldFeed {
  readonly environment: Environment
  readonly queryRef: PreloadedQuery<ConnectorFeedReadQuery>
  /** What the loaded pages said, one page after the other. */
  readonly unread: Unread
}

/**
 * The lists read in this session, by the Keepers they were asked for. A list
 * that is opened again is drawn from here while it is read again.
 */
const heldFeeds = new Map<string, HeldFeed>()

function letGo() {
  for (const { queryRef } of heldFeeds.values()) queryRef.dispose()
  heldFeeds.clear()
}

// Another session may not see what this one read.
sessionEpoch.subscribe(letGo)

export function heldFeed(environment: Environment, keepers: readonly string[] | null): HeldFeed | null {
  const held = heldFeeds.get(JSON.stringify(keepers))
  return held?.environment === environment ? held : null
}

/** Reads the newest page when it mounts. The caller's key changes with `keepers`. */
export function useFeedRead(keepers: readonly string[] | null) {
  const environment = useRelayEnvironment()
  // Drawn while it is read again, also when that fails. A session that may no
  // longer read the posts does not keep them.
  const [held, setHeld] = useState(() => heldFeed(environment, keepers))
  const [read, setRead] = useState<FeedRead>({ kind: 'reading_first' })
  const [news, setNews] = useState<News | null>(null)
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
  const hold = (next: HeldFeed) => {
    heldFeeds.set(JSON.stringify(keepers), next)
    setHeld(next)
  }
  const loseAccess = (message: string) => {
    letGo()
    setHeld(null)
    setNews(null)
    setRead({ kind: 'first_failed', message })
  }
  const readFirst = () => {
    const variables = { first: PAGE_SIZE, keepers }
    // `store-only`: the reference retains the query before the read writes the
    // store. The network read is `fetchRelayQuery`, so nothing is drawn before
    // the store holds an answer.
    const queryRef = held?.queryRef
      ?? loadQuery<ConnectorFeedReadQuery>(environment, feedQuery, variables, { fetchPolicy: 'store-only' })
    const controller = startRead()
    setRead({ kind: 'reading_first' })
    void fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, variables, { environment, signal: controller.signal })
      .then((res) => {
        const current = endRead(controller)
        if (current && res.ok) {
          hold({ environment, queryRef, unread: res.value.connectorTurns.unread })
          setNews(found => found?.kind === 'newest' ? found : null)
          setRead({ kind: 'answered' })
          return
        }
        if (held === null) queryRef.dispose()
        if (!current || res.ok) return
        if (accessLost(res.error)) loseAccess(res.error.message)
        else setRead({ kind: 'first_failed', message: res.error.message })
      })
  }
  // Not `usePaginationFragment`: in react-relay 21.0.1 `loadNext` cannot be
  // cancelled, so a late page would reach the list read after it.
  const readOlder = (after: string) => {
    if (held === null) return
    const controller = startRead()
    setRead({ kind: 'reading_older' })
    void fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, { first: PAGE_SIZE, after, keepers }, {
      environment, signal: controller.signal,
    }).then((res) => {
      if (!endRead(controller)) return
      if (res.ok) {
        hold({ ...held, unread: [...held.unread, ...res.value.connectorTurns.unread] })
        setRead({ kind: 'answered' })
      } else if (accessLost(res.error)) loseAccess(res.error.message)
      else setRead({ kind: 'older_failed', message: res.error.message })
    })
  }
  useEffect(() => {
    readFirst()
    return () => {
      inFlight.current?.abort()
      inFlight.current = null
    }
  }, [])

  const lookForNews = useEffectEvent(async (signal: AbortSignal) => {
    if (held === null) return
    const res = await fetchRelaySnapshot<ConnectorFeedNewsQuery>(newsQuery, { first: PAGE_SIZE, keepers }, {
      signal, noStore: true,
    })
    if (signal.aborted) return
    if (res.ok) setNews({ kind: 'newest', ids: res.value.connectorTurns.edges.map(({ node }) => node.id) })
    else if (accessLost(res.error)) loseAccess(res.error.message)
    else setNews({ kind: 'failed', message: res.error.message })
  })
  useEffect(() => {
    const stopped = new AbortController()
    let due = false
    let looking = false
    // One look at a time. A turn that ends while one is out is looked for after it.
    const look = async () => {
      if (looking || !due || document.hidden) return
      looking = true
      while (due && !document.hidden && !stopped.signal.aborted) {
        await new Promise(resolve => { setTimeout(resolve, NEWS_DELAY_MS) })
        due = false
        if (!stopped.signal.aborted) await lookForNews(stopped.signal)
      }
      looking = false
    }
    const stopFollowing = followReads(['connector_turns'], () => {
      due = true
      void look()
    })
    const onVisible = () => { void look() }
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      stopped.abort()
      stopFollowing()
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [])
  return { held, read, news, readFirst, readOlder }
}
