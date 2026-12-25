/**
 * One read of the wiki: the page list, an open page, the lint report or the log.
 *
 * The answer goes into the Relay store, and the screen draws it from there. `resourceCache` records what the store
 * cannot say: when it was answered, whether a page was saved since, and how the last read ended. So a screen that is
 * opened again draws the last answer at once, and asks anew when a page was saved while it was closed.
 */
import { useCallback, useEffect, useLayoutEffect, useRef, type ReactNode } from 'react'
import { useQueryLoader, type PreloadedQuery } from 'react-relay'
import { createOperationDescriptor, getRequest, type GraphQLTaggedNode, type OperationType } from 'relay-runtime'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { ReadState, type ListRead } from '../../components/common/read-state'
import { sessionEpoch } from '../../core/auth'
import { useLateRead } from '../../core/late-read'
import { apiErrorOf, fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { observedFailed, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'

/** The dataset that the frame of a saved page names (`lib/wiki_page_save.ml`). */
const WIKI = 'wiki'
const WIKI_NOTICES: ReadonlySet<string> = new Set([WIKI])

/** The reads on screen, each with its key. */
const mountedReads = new Map<(reason: FetchReason) => Promise<unknown>, string>()

export interface WikiRead<Q extends OperationType> {
  /** The answer to draw. While other variables are read for the first time, it is still that of the last ones. */
  readonly queryRef: PreloadedQuery<Q> | null
  /** What `ReadState` is told of the read. */
  readonly state: Pick<ListRead, 'observation' | 'late' | 'retained'>
  readonly reread: () => Promise<unknown>
}

function keyOf(query: GraphQLTaggedNode, variables: OperationType['variables']): string {
  return `wiki:${getRequest(query).params.name}:${JSON.stringify(variables)}`
}

/** Whether the store still has the answer: Relay lets go of the ones that no screen has drawn for a while. */
function isInStore(query: GraphQLTaggedNode, variables: OperationType['variables']): boolean {
  const operation = createOperationDescriptor(getRequest(query), variables)
  return getRelayEnvironment().check(operation).status === 'available'
}

function readWiki<Q extends OperationType>(
  query: GraphQLTaggedNode,
  variables: Q['variables'],
  asked: Q['variables'],
  reason: FetchReason,
): Promise<Observed<true>> {
  const environment = getRelayEnvironment()
  const key = keyOf(query, variables)
  if (resourceCache.peek(key)?.kind === 'value' && !isInStore(query, variables)) resourceCache.clearKey(key)
  return resourceCache.fetch<true>(key, async (signal) => {
    const read = await fetchRelayQuery<Q>(query, asked, { signal, environment })
    return read.ok ? ok(true) : read
  }, { topics: [WIKI], reason })
}

/**
 * Reads `query` when the screen opens and whenever the server says that a page changed. `variables` are what the
 * answer is drawn for. A later read asks for `again()` instead: a list whose further pages are open wants them all.
 */
export function useWikiRead<Q extends OperationType>(
  query: GraphQLTaggedNode,
  variables: Q['variables'],
  again: () => Q['variables'] = () => variables,
): WikiRead<Q> {
  const epoch = sessionEpoch.value
  const key = keyOf(query, variables)
  const observation = resourceCache.observeKeepingLastValue<true>(key).value
  const [queryRef, loadQuery, disposeQuery] = useQueryLoader<Q>(query)
  const latest = useRef({ variables, again })
  latest.current = { variables, again }

  // `key` stands for the variables: the same ones in a new object are not read anew.
  const read = useCallback((reason: FetchReason) => {
    const { variables: drawn, again: later } = latest.current
    return readWiki<Q>(query, drawn, reason === 'mount' ? drawn : later(), reason)
  }, [key, query])
  useEffect(() => {
    mountedReads.set(read, key)
    void read('mount')
    return () => {
      mountedReads.delete(read)
      // A first answer that nobody waits for any more must not hold back what is asked for next.
      const awaited = [...mountedReads.values()].includes(key)
      if (!awaited && resourceCache.peek(key)?.kind === 'loading') resourceCache.clearKey(key)
    }
  }, [epoch, key, read])
  useStreamRefresh(WIKI_NOTICES, () => { void read('sse') })

  const answeredAt = observation.kind === 'value' ? observation.updatedAt : null
  const unanswered = observation.kind !== 'value' && observation.kind !== 'loading'
  // Before the screen is painted: an answer that is in the store already must not look like one that is awaited.
  useLayoutEffect(() => {
    if (unanswered) disposeQuery()
    else if (answeredAt !== null && isInStore(query, latest.current.variables)) {
      loadQuery(latest.current.variables, { fetchPolicy: 'store-only' })
    }
  }, [answeredAt, disposeQuery, epoch, key, loadQuery, query, unanswered])

  const late = useLateRead(observation)
  return {
    queryRef: unanswered ? null : queryRef ?? null,
    state: { observation, late, retained: observation.kind === 'loading' && queryRef != null },
    reread: useCallback(() => read('manual'), [read]),
  }
}

/** Draws an answer, and what its read came to. An answer that does not fit the query is told as a read that failed. */
export function WikiAnswer<Q extends OperationType>({ label, read, draw }: {
  readonly label: string
  readonly read: WikiRead<Q>
  readonly draw: (queryRef: PreloadedQuery<Q>) => ReactNode
}) {
  const told = (state: WikiRead<Q>['state']) => html`
    <${ReadState} reads=${[{ label, ...state }]} onReread=${read.reread} />
  `
  return html`
    <${ErrorBoundary}
      resetKey=${read.queryRef}
      label=${label}
      fallback=${(error: Error) => told({ observation: observedFailed(apiErrorOf(error)) })}
    >
      ${read.queryRef && draw(read.queryRef)}
      ${told(read.state)}
    <//>
  `
}

/**
 * A page was saved from here, so what is on screen reads again, as the notice of a page saved elsewhere makes it do.
 * `answered` is the read that the save itself has answered.
 */
export async function rereadWiki(
  answered: { readonly query: GraphQLTaggedNode; readonly variables: OperationType['variables'] } | null,
): Promise<void> {
  resourceCache.invalidateTopic(WIKI)
  if (answered) {
    await resourceCache.fetch<true>(
      keyOf(answered.query, answered.variables), () => Promise.resolve(ok(true)), { topics: [WIKI], reason: 'manual' },
    )
  }
  await Promise.all([...mountedReads.keys()].map((read) => read('sse')))
}
