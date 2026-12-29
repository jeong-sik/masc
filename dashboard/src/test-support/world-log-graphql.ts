import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { buildSchema, graphqlSync } from 'graphql'
import type { WorldMemoryChronologyModel_diff$data } from '../__generated__/WorldMemoryChronologyModel_diff.graphql'
import { SECONDS_PER_DAY } from '../lib/format-time'
import { graphqlText, parseGraphqlRequest } from './graphql-request'
import { exampleObserverLimits, type WorldMemorySaid } from './world-memory-graphql'

const schema = buildSchema(readFileSync(resolve(import.meta.dirname, '../../../schema.graphql'), 'utf8'))

type Fields = Record<string, unknown>
type LoggedChange = Exclude<WorldMemoryChronologyModel_diff$data['changes'][number], { readonly __typename: '%other' }>
  & { readonly recordedAt: number }
type ClaimChange = Extract<LoggedChange, { readonly __typename: 'WorldMemoryDiffClaimChange' }>
type AddedEdge = Extract<LoggedChange, { readonly __typename: 'WorldMemoryDiffAddedEdge' }>

const unixSeconds = (iso: string) => Date.parse(iso) / 1000

export const claimChange = ({ at, ...change }:
  { readonly at: string } & Partial<ClaimChange> & Pick<ClaimChange, 'seq' | 'claimId' | 'claim'>): ClaimChange => ({
  __typename: 'WorldMemoryDiffClaimChange',
  kind: 'UPDATED',
  previousClaim: null,
  currentRef: null,
  revision: 1,
  actor: 'sangsu',
  summary: 'canonical',
  recordedAt: unixSeconds(at),
  ...change,
})

type Endpoints = NonNullable<AddedEdge['endpoints']>

export const addedEdge = ({ at, endpoints, ...change }:
  { readonly at: string; readonly endpoints?: (Pick<Endpoints, 'toFactId' | 'fromClaim' | 'toClaim'>
    & Partial<Endpoints>) | null }
  & Partial<Omit<AddedEdge, 'endpoints'>> & Pick<AddedEdge, 'seq' | 'fromFactId'>): AddedEdge => ({
  __typename: 'WorldMemoryDiffAddedEdge',
  replacement: null,
  currentRef: null,
  endpoints: endpoints ? { kind: 'REFINES', reason: '', ...endpoints } : null,
  recordedAt: unixSeconds(at),
  ...change,
})

/** Relay sends `null` for a variable that is not given. */
interface AskedRange {
  readonly window?: string | null
  readonly fromRev?: number | null
  readonly toRev?: number | null
}

const PERIOD_DAYS: Readonly<Record<string, number>> = { WINDOW_24H: 1, WINDOW_7D: 7, WINDOW_30D: 30 }

/** Asks for a period, and asks for one change by its number. */
const LOG_QUERIES = new Set(['WorldMemoryDiffReadsQuery', 'WorldMemoryDiffReadsChangeQuery', 'WorldReaderQuery'])

/**
 * A World log in memory, oldest change first. It answers `Query.worldMemoryDiff` for a period or for the changes with
 * the numbers asked for, by executing the request against `schema.graphql`, so a request or an answer that the schema
 * does not allow shows up in `faults`.
 */
export function fakeWorldLog(changes: readonly LoggedChange[] = [], now = '2026-12-02T10:00:00Z') {
  const log = {
    changes,
    /** The time of the read: a period ends here. */
    now,
    /** The log's last change at the time of the read. */
    observedRev: Math.max(0, ...changes.map(({ seq }) => seq)),
    storeState: 'AVAILABLE' as 'AVAILABLE' | 'MISSING',
    observerLimits: exampleObserverLimits,
    myReviews: null as WorldMemorySaid['myReviews'],
    /** The nullable GraphQL field is projected after selecting events by log time or revision. */
    recordedAt: (change: LoggedChange): number | null => change.recordedAt,
    /** A malformed answer can contain a different change or an extra row. */
    returned: (selected: readonly LoggedChange[]): readonly LoggedChange[] => selected,
    endTotal: null as number | null,
    missingEvidence: 0,
    retainedFromSeq: null as number | null,
    retrievalHeat: null as Fields | null,
    /** Why the server cannot read the log. */
    unavailable: null as string | null,
    /** The variables of every request, oldest first. */
    asked: [] as Fields[],
    operations: [] as string[],
    faults: [] as string[],
    asks: (input: RequestInfo | URL, init?: RequestInit) => LOG_QUERIES.has(parseGraphqlRequest(input, init)?.op ?? ''),
    answer: (input: RequestInfo | URL, init?: RequestInit): Response => {
      const variables = parseGraphqlRequest(input, init)?.vars ?? {}
      log.asked.push(variables)
      log.operations.push(parseGraphqlRequest(input, init)?.op ?? '')
      const said = graphqlSync({ schema, source: graphqlText(input, init) ?? '', rootValue: root, variableValues: variables })
      for (const error of said.errors ?? []) log.faults.push(error.message)
      return Response.json(said)
    },
    /** The periods that were asked for, oldest request first. */
    askedPeriods: () => log.asked.flatMap(({ window }) => typeof window === 'string' ? [window] : []),
    /** The numbers of the changes that were asked for one by one. */
    askedChanges: () => log.asked.flatMap(({ seq }) => typeof seq === 'number' ? [seq] : []),
  }
  const root = {
    worldMemoryDiff: ({ window, fromRev, toRev }: AskedRange): Fields => {
      if (log.unavailable !== null) return { __typename: 'MemoryDiffUnavailable', detail: log.unavailable }
      const end = unixSeconds(log.now)
      const start = window == null ? null : end - (PERIOD_DAYS[window] ?? 0) * SECONDS_PER_DAY
      return {
        __typename: 'WorldMemoryDiff',
        observedRev: log.observedRev,
        storeState: log.storeState,
        observerLimits: log.observerLimits,
        myReviews: log.myReviews,
        range: {
          endTotal: log.endTotal, fromRev, toRev: toRev ?? log.observedRev,
          fromUnix: start, toUnix: start === null ? null : end,
        },
        totalClaimsNow: 0,
        retrievalHeat: log.retrievalHeat,
        missingEvidence: log.missingEvidence,
        retainedFromSeq: log.retainedFromSeq,
        changes: log.returned(log.changes.filter(({ seq, recordedAt }) => start === null
          ? seq >= (fromRev ?? 0) && seq <= (toRev ?? log.observedRev)
          : recordedAt >= start && recordedAt <= end))
          .map(change => ({ ...change, recordedAt: log.recordedAt(change) })),
      }
    },
  }
  return log
}
