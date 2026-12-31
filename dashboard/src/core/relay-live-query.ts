/**
 * A list query whose question changes while its screen is open: the order of the rows, the post that is picked.
 *
 * `fetchRelayQuery` puts each answer in the Relay store, and the screen draws the store through `queryRef`, a
 * `store-only` reference. Rows stay through a pending read or a temporary failure. A missing or denied read
 * withdraws the answer and marks its cached copy stale. One read is out at a time, whether it brings
 * the first answer to a question, the same rows again or the next page. It has a deadline
 * and ends with the screen, and a screen that is gone reads nothing more.
 *
 * - `ask` goes in the event that changes the question. What the store already holds is drawn at once and read
 *   again behind it.
 * - `askBeside` asks for the same rows with something more, and `reread` asks the same question again.
 * - `readPage` reads the rows after the last one.
 *
 * A question that stays the same has `relay-store-read.ts`, which also keeps its answer between visits.
 */

import { useCallback, useEffect, useMemo, useRef, useState, type RefObject } from 'react'
import { useRelayEnvironment, type PreloadedQuery } from 'react-relay'
import { createOperationDescriptor, getRequest, type Environment, type GraphQLTaggedNode, type OperationType } from 'relay-runtime'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import type { Result } from '../lib/result'
import { markViewSynced } from './observer'
import { fetchRelayQuery, type FetchRelayQueryOptions } from './relay-environment'
import { useStoreOnlyQuery } from './relay-store-only-query'
import { observedFailed, observedLoading, type Observed } from './resource-cache'
import { accessLost, type ApiError } from './transport'

interface ListQuery extends OperationType {
  readonly variables: { readonly count: number }
}

/** An uncertain write needs an answer from a read started after that write. */
export type RereadCause = 'notice' | 'press' | 'uncertain-write'

type ReadPage = (count: number, options: FetchRelayQueryOptions) => Promise<Result<unknown, ApiError>>

/** The server has no such answer for this reader, including on a later page. */
function answerWithdrawn(failure: ApiError): boolean {
  return accessLost(failure) || failure.kind === 'not_found'
}

export interface LiveQuery<Q extends ListQuery> {
  /**
   * What is drawn: the answer to the question asked last and, while that is read for the first time, the answer
   * before it. `null` until a question has an answer, and again once one could not be read.
   */
  readonly queryRef: PreloadedQuery<Q> | null
  /** Root fields as received for this question, before a different query can change the same record. */
  readonly confirmed: Q['response'] | null
  /** Epoch-ms timestamp when the network read that produced `confirmed` started, or `null` when unconfirmed. */
  readonly confirmedReadStartedAt: number | null
  /** The last answer there was, whatever became of the question after it. */
  readonly lastRef: PreloadedQuery<Q> | null
  /** The question asked last is being read and has no answer yet. */
  readonly waiting: boolean
  /** Why the last read has no answer. */
  readonly failure: ApiError | null
  /** The same for `ReadState`, and whether the answer that is drawn is being read again. */
  readonly observation: Observed<null>
  /** How many rows a reread asks for. The list writes it when it is drawn (`rowsToRead`), so no row that was loaded goes. */
  readonly rows: RefObject<number>
  readonly ask: (variables: Q['variables']) => void
  readonly askBeside: (variables: Q['variables']) => void
  readonly reread: (cause: RereadCause) => Promise<void>
  /** Gives why the page did not come. */
  readonly readPage: (count: number, read: ReadPage) => Promise<ApiError | null>
}

interface Asked<Q extends ListQuery> {
  readonly variables: Q['variables']
  /** An answer to it is what is drawn. */
  answered: boolean
}

interface Reading {
  readonly abort: AbortController
  /** How many rows the list has once this read has answered. */
  readonly rows: number
  /** Something changed while this read was out, so its answer may be older than the change. */
  again: boolean
}

interface Standing {
  /** The read of the question asked last that is out: its first one, or another one behind its answer. */
  readonly out: 'first' | 'again' | null
  readonly failure: ApiError | null
  /** When the answer that is drawn came. A question that could not be read has none, until there is another answer. */
  readonly drawnSince: number | null
}

function observedStanding({ out, failure, drawnSince }: Standing): Observed<null> {
  if (out === 'first') return observedLoading()
  if (drawnSince === null) return failure === null ? observedLoading() : observedFailed(failure)
  return { kind: 'value', data: null, stale: out === 'again', updatedAt: drawnSince, refreshError: failure ?? undefined }
}

export function useLiveQuery<Q extends ListQuery>(query: GraphQLTaggedNode, { mostRows, refusal, onMissing, onDenied }: {
  /** The longest list the server gives in one answer. */
  readonly mostRows: number
  /** The owning view drops every answer that requires the same permission. */
  readonly onDenied: () => void
  /** Forget the view's cached answer and any preview of the missing question. */
  readonly onMissing: (environment: Environment, variables: Q['variables']) => void
  readonly refusal?: FetchRelayQueryOptions<Q['response']>['refusal']
}): LiveQuery<Q> {
  const environment = useRelayEnvironment()
  const [queryRef, show] = useStoreOnlyQuery<Q>(query)
  const [standing, setStanding] = useState<Standing & {
    readonly confirmed: Q['response'] | null
    readonly confirmedReadStartedAt: number | null
  }>({
    out: null, failure: null, drawnSince: null, confirmed: null, confirmedReadStartedAt: null,
  })
  const rows = useRef(0)
  const asked = useRef<Asked<Q> | null>(null)
  const reading = useRef<Reading | null>(null)
  /** The question whose stored answer is to be drawn and then read again. */
  const readBehind = useRef<Q['variables'] | null>(null)

  const stopReading = useCallback(() => {
    reading.current?.abort.abort()
    reading.current = null
  }, [])
  // The answer to something the screen sent can come after it is gone, and ask for the list again.
  const gone = useRef(false)
  useEffect(() => {
    gone.current = false
    return () => {
      gone.current = true
      stopReading()
    }
  }, [stopReading])

  const withdraw = useCallback((failure: ApiError) => {
    const question = asked.current
    reading.current = null
    readBehind.current = null
    rows.current = 0
    if (question !== null) question.answered = false
    show(null)
    setStanding({ out: null, failure, drawnSince: null, confirmed: null, confirmedReadStartedAt: null })
    if (accessLost(failure)) onDenied()
    else if (question !== null) onMissing(environment, question.variables)
  }, [environment, onDenied, onMissing, show])

  /** Reads the question asked last in place of the read that is out. */
  const read = useCallback(async (leastRows: number): Promise<void> => {
    stopReading()
    const question = asked.current
    if (question === null || gone.current) return
    // Until this question has an answer, `rows` is of the list before it.
    const drawn = question.answered ? rows.current : 0
    const count = Math.min(mostRows, Math.max(question.variables.count, drawn, leastRows))
    const mine: Reading = { abort: new AbortController(), rows: count, again: false }
    reading.current = mine
    do {
      mine.again = false
      setStanding((now) => ({ ...now, out: question.answered ? 'again' : 'first' }))
      const readStartedAt = Date.now()
      const answer = await fetchRelayQuery<Q>(query, { ...question.variables, count }, {
        environment,
        signal: mine.abort.signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
        refusal,
      })
      if (reading.current !== mine) return
      if (answer.ok) {
        markViewSynced()
        question.answered = true
        show(question.variables)
      } else if (answerWithdrawn(answer.error)) {
        withdraw(answer.error)
        return
      }
      setStanding((now) => answer.ok
        ? { out: null, failure: null, drawnSince: Date.now(), confirmed: answer.value, confirmedReadStartedAt: readStartedAt }
        : {
            out: null, failure: answer.error,
            drawnSince: question.answered ? now.drawnSince : null,
            confirmed: question.answered ? now.confirmed : null,
            confirmedReadStartedAt: question.answered ? now.confirmedReadStartedAt : null,
          })
    } while (mine.again)
    reading.current = null
  }, [environment, mostRows, query, refusal, show, stopReading, withdraw])

  const reread = useCallback(async (cause: RereadCause): Promise<void> => {
    if (cause === 'notice' && reading.current !== null) {
      reading.current.again = true
      return
    }
    if (cause === 'uncertain-write') {
      // Keep the drawn rows and drafts. A failed read cannot restore the
      // previous confirmation. Only a successful full read can replace it.
      setStanding(now => ({ ...now, confirmed: null, confirmedReadStartedAt: null }))
    }
    // An explicit read starts over. If the superseded read was a page, its rows come with this one.
    await read(reading.current?.rows ?? 0)
  }, [read])

  const ask = useCallback((variables: Q['variables']) => {
    if (gone.current) return
    stopReading()
    const held = environment.check(createOperationDescriptor(getRequest(query), variables))
    const answered = held.status === 'available'
    asked.current = { variables, answered }
    rows.current = 0
    setStanding((now) => answered
      ? { out: null, failure: null, drawnSince: held.fetchTime ?? Date.now(), confirmed: null, confirmedReadStartedAt: null }
      : { out: 'first', failure: null, drawnSince: now.drawnSince, confirmed: null, confirmedReadStartedAt: null })
    readBehind.current = answered ? variables : null
    if (answered) show(variables)
    else void read(0)
  }, [environment, query, read, show, stopReading])

  // What the store held is read again after it is drawn, when `rows` says how much of it there is. The effects of
  // the draw before can still be on their way when a question is asked, and their `rows` are of another list.
  useEffect(() => {
    if (!queryRef || queryRef.variables !== readBehind.current) return
    readBehind.current = null
    void reread('notice')
  }, [queryRef, reread])

  const askBeside = useCallback((variables: Q['variables']) => {
    asked.current = { variables, answered: asked.current?.answered ?? false }
    void reread('press')
  }, [reread])

  const readPage = useCallback(async (count: number, readRows: ReadPage) => {
    // The page goes first and a reread waits for it. Relay adds a page only to the row it was asked after, and a
    // reread can move that row.
    const again = reading.current !== null
    stopReading()
    const mine: Reading = { abort: new AbortController(), rows: rows.current + count, again }
    reading.current = mine
    const answer = await readRows(count, {
      environment, signal: mine.abort.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    })
    if (reading.current !== mine) return null
    if (!answer.ok && answerWithdrawn(answer.error)) {
      withdraw(answer.error)
      return null
    }
    reading.current = null
    if (mine.again) void read(answer.ok ? mine.rows : 0)
    return answer.ok ? null : answer.error
  }, [environment, read, stopReading, withdraw])

  const observation = useMemo(() => observedStanding(standing), [standing])
  return {
    queryRef: standing.drawnSince === null ? null : queryRef,
    confirmed: standing.confirmed,
    confirmedReadStartedAt: standing.confirmedReadStartedAt,
    lastRef: queryRef,
    waiting: standing.out === 'first',
    failure: standing.failure,
    observation,
    rows,
    ask,
    askBeside,
    reread,
    readPage,
  }
}

/** In whole pages: the rows that are loaded and, in a list that is loaded to its end, the ones that come next. */
export function rowsToRead(loaded: number, hasNextPage: boolean, page: number): number {
  return Math.ceil((hasNextPage ? loaded : loaded + 1) / page) * page
}

/** The button under a list: how its page is doing, and the press. */
export function useNextPage<Q extends ListQuery>(live: LiveQuery<Q>, count: number, read: ReadPage) {
  const [loading, setLoading] = useState(false)
  const [failure, setFailure] = useState<ApiError | null>(null)
  const load = async () => {
    setLoading(true)
    setFailure(await live.readPage(count, read))
    setLoading(false)
  }
  return { loading, failure, load }
}
