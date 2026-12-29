/**
 * How the connector feed reads its posts: the newest page, the pages before
 * it, and the posts that come above it (RFC
 * connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useEffect, useEffectEvent, useRef, useState } from 'react'
import { loadQuery, useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { graphql, type Environment } from 'relay-runtime'
import type { ConnectorFeedReadQuery, ConnectorFeedReadQuery$data } from '../../__generated__/ConnectorFeedReadQuery.graphql'
import { sessionEpoch } from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { fetchRelayQuery } from '../../core/relay-environment'
import { accessLost } from '../../core/transport'

/** The most the server gives at once. More posts at once make fuller threads. */
const PAGE_SIZE = 50

/**
 * From a notice of a finished turn to the read that looks for its post. By then
 * the server has written the turn's calls down, and does not have to bring the
 * post once more. Turns that end together are found by one read.
 */
export const NEWS_DELAY_MS = 2_000

/**
 * One page, joined to the list by the fragment's connection: below its last
 * post with `after`, above its first with `before`. What the list needs of
 * each page is asked for beside the fragment, since the connection keeps only
 * what the last page said, whichever end that was.
 */
export const feedQuery = graphql`
  query ConnectorFeedReadQuery($first: Int, $after: String, $last: Int, $before: String, $keepers: [String!]) {
    ...ConnectorFeed_turns @arguments(first: $first, after: $after, last: $last, before: $before, keepers: $keepers)
    connectorTurns(first: $first, after: $after, last: $last, before: $before, keepers: $keepers) {
      edges {
        node {
          id
        }
      }
      pageInfo {
        startCursor
        hasPreviousPage
      }
      lookedBackTo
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
 * notices on the new list.
 */
export type FeedRead =
  | { readonly kind: 'reading_first' }
  | { readonly kind: 'first_failed'; readonly message: string }
  | { readonly kind: 'answered' }
  | { readonly kind: 'reading_older' }
  | { readonly kind: 'older_failed'; readonly message: string }

/** A card of the list, and how far below the top of its pane it stood. */
export interface Place {
  readonly card: string
  readonly offset: number
}

/** A list the server has answered. The reference keeps its posts in the Relay store. */
export interface HeldFeed {
  readonly environment: Environment
  readonly queryRef: PreloadedQuery<ConnectorFeedReadQuery>
  /** The cursor newer posts come above. `null` when the server had no turn to start from. */
  readonly start: string | null
  /** Newer posts came than one page holds, so the list no longer joins the newest one. */
  readonly parted: boolean
  /** The post the reader's list starts at, `null` when it had none. The ones above it wait. */
  readonly top: string | null
  /** When the oldest turn that was looked at ended. */
  readonly lookedBackTo: number | null
  /** What could not be read, in any of the pages. */
  readonly unread: Unread
  /** Where the reader left the list, `null` for its top. */
  readonly place: { current: Place | null }
}

/**
 * The lists read in this session, by the Keepers they were asked for. A list
 * that is opened again is drawn from here.
 */
const heldFeeds = new Map<string, HeldFeed>()

function letGo() {
  for (const { queryRef } of heldFeeds.values()) queryRef.dispose()
  heldFeeds.clear()
}

// Another session may not see what this one read.
sessionEpoch.subscribe(letGo)

/** A page that is read above the list says the same as the last one, for as long as it is so. */
function joined(unread: Unread, more: Unread): Unread {
  const said = new Set(unread.map(({ keeperName, detail }) => JSON.stringify([keeperName, detail])))
  return [...unread, ...more.filter(({ keeperName, detail }) => !said.has(JSON.stringify([keeperName, detail])))]
}

export function heldFeed(environment: Environment, keepers: readonly string[] | null): HeldFeed | null {
  const held = heldFeeds.get(JSON.stringify(keepers))
  return held?.environment === environment ? held : null
}

/**
 * Reads the newest page when it mounts, behind the list it held if there was
 * one. A reader who left that list below its top finds it as it was, and the
 * server is asked only for what came above it. The caller's key changes with
 * `keepers`.
 */
export function useFeedRead(keepers: readonly string[] | null) {
  const environment = useRelayEnvironment()
  // Drawn while it is read again, also when that fails. A session that may no
  // longer read the posts does not keep them.
  const [held, setHeld] = useState(() => heldFeed(environment, keepers))
  const [read, setRead] = useState<FeedRead>({ kind: held?.place.current ? 'answered' : 'reading_first' })
  /** Why the last look for newer posts did not answer. */
  const [missed, setMissed] = useState<string | null>(null)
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
  /** Changes the list as it is now: a read of each end can be out at once. */
  const change = (update: (now: HeldFeed) => HeldFeed) => {
    const now = heldFeed(environment, keepers)
    if (now) hold(update(now))
  }
  const loseAccess = (message: string) => {
    letGo()
    setHeld(null)
    setMissed(null)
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
          const { edges, pageInfo, lookedBackTo, unread } = res.value.connectorTurns
          hold({
            environment, queryRef, unread, parted: false, place: { current: null },
            start: pageInfo.startCursor ?? null, top: edges[0]?.node.id ?? null, lookedBackTo: lookedBackTo ?? null,
          })
          setMissed(null)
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
    const controller = startRead()
    setRead({ kind: 'reading_older' })
    void fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, { first: PAGE_SIZE, after, keepers }, {
      environment, signal: controller.signal,
    }).then((res) => {
      if (!endRead(controller)) return
      if (res.ok) {
        const { edges, lookedBackTo, unread } = res.value.connectorTurns
        change(now => ({
          ...now,
          // A list that had no post starts at the first one an older page brings.
          top: now.top ?? edges[0]?.node.id ?? null,
          lookedBackTo: lookedBackTo ?? null,
          unread: joined(now.unread, unread),
        }))
        setRead({ kind: 'answered' })
      } else if (accessLost(res.error)) loseAccess(res.error.message)
      else setRead({ kind: 'older_failed', message: res.error.message })
    })
  }
  /** Shows the posts that wait above the list. A list that no longer joins the newest page is read anew. */
  const showNewer = (newest: string | undefined) => {
    if (held?.parted) readFirst()
    else if (newest !== undefined) change(now => ({ ...now, top: newest }))
  }

  const readAbove = useEffectEvent(async (signal: AbortSignal) => {
    if (held === null || held.parted) return
    const { start } = held
    if (start === null) {
      readFirst()
      return
    }
    const res = await fetchRelayQuery<ConnectorFeedReadQuery>(feedQuery, { last: PAGE_SIZE, before: start, keepers }, {
      environment, signal,
    })
    if (signal.aborted) return
    if (res.ok) {
      const { pageInfo, unread } = res.value.connectorTurns
      // A list that was read anew meanwhile starts elsewhere, and Relay left this page out of it.
      change(now => now.start !== start ? now : {
        ...now,
        start: pageInfo.startCursor ?? start,
        parted: pageInfo.hasPreviousPage,
        unread: joined(now.unread, unread),
      })
      setMissed(null)
    } else if (accessLost(res.error)) loseAccess(res.error.message)
    else setMissed(res.error.message)
  })
  const open = useEffectEvent((signal: AbortSignal) => {
    if (read.kind === 'answered') return readAbove(signal)
    readFirst()
    return undefined
  })
  useEffect(() => {
    const stopped = new AbortController()
    let due = false
    let looking = false
    // One look at a time. A turn that ends after the wait began has a look of its own.
    const look = async () => {
      if (looking || !due || document.hidden) return
      looking = true
      while (due && !document.hidden && !stopped.signal.aborted) {
        due = false
        await new Promise<void>(resolve => {
          const onAbort = () => {
            clearTimeout(timer)
            resolve()
          }
          const timer = setTimeout(() => {
            stopped.signal.removeEventListener('abort', onAbort)
            resolve()
          }, NEWS_DELAY_MS)
          stopped.signal.addEventListener('abort', onAbort, { once: true })
        })
        if (!stopped.signal.aborted) await readAbove(stopped.signal)
      }
      looking = false
    }
    const stopFollowing = followReads(['connector_turns'], () => {
      due = true
      void look()
    })
    const onVisible = () => { void look() }
    document.addEventListener('visibilitychange', onVisible)
    void open(stopped.signal)
    return () => {
      stopped.abort()
      stopFollowing()
      document.removeEventListener('visibilitychange', onVisible)
      inFlight.current?.abort()
      inFlight.current = null
    }
  }, [])
  return { held, read, missed, readFirst, readOlder, showNewer }
}
