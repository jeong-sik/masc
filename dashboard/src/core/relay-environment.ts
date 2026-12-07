/**
 * Epoch-scoped Relay Environment backed by `core/transport.ts`.
 *
 * - Read queries travel as `GET /graphql?query=...` (weak ETag / 304
 *   revalidation via `apiGet` + `BROWSER_REVALIDATED_PATHS`), falling back to
 *   `POST /graphql` (`apiMutate`) only when the encoded URL exceeds 7,500 chars.
 * - Pre-boot `503 server_booting` is handled honestly by `core/transport.ts`
 *   (`ServerBootCard` / `ServerBootPill`), never substituted with an empty payload.
 * - A fresh `Environment` (`RecordSource` + `Store`) is created whenever
 *   `sessionEpoch` advances so account, role, or workspace changes cannot leak
 *   normalized GraphQL nodes across epochs.
 */

import {
  Environment,
  Network,
  RecordSource,
  Store,
  fetchQuery,
  type CacheConfig,
  type GraphQLResponse,
  type GraphQLTaggedNode,
  type OperationType,
  type RequestParameters,
  type Variables,
} from 'relay-runtime'
import { err, ok, type Result } from '../lib/result'
import { currentSessionEpoch } from './auth'
import { apiGet, apiMutate, type ApiError } from './transport'

/** Maximum encoded GET `/graphql?...` path length before falling back to POST. */
export const GRAPHQL_GET_URL_LIMIT = 7_500

export class RelayTransportError extends Error {
  readonly apiError: ApiError

  constructor(apiError: ApiError) {
    super(apiError.message)
    this.name = 'RelayTransportError'
    this.apiError = apiError
  }
}

/** Collapses non-semantic whitespace outside quoted GraphQL string literals so
 *  multi-fragment queries stay well within GET URL length limits for ETag 304. */
export function compactGraphqlQuery(query: string): string {
  const tokens: string[] = []
  const re = /"(?:\\.|[^"\\])*"|[^"]+/g
  let match: RegExpExecArray | null
  while ((match = re.exec(query)) !== null) {
    const part = match[0]
    if (part.startsWith('"')) {
      tokens.push(part)
    } else {
      tokens.push(
        part
          .replace(/\s+/g, ' ')
          .replace(/\s*([{}():,])\s*/g, '$1'),
      )
    }
  }
  return tokens.join('').trim()
}

export function buildGraphqlGetPath(
  query: string,
  variables: Variables,
  operationName?: string | null,
): string {
  const params = new URLSearchParams()
  params.set('query', compactGraphqlQuery(query))
  if (Object.keys(variables).length > 0) {
    params.set('variables', JSON.stringify(variables))
  }
  if (operationName && operationName.length > 0) {
    params.set('operationName', operationName)
  }
  return `/graphql?${params.toString()}`
}

function signalFromCacheConfig(cacheConfig: CacheConfig): AbortSignal | undefined {
  const candidate = cacheConfig.metadata?.signal
  return candidate instanceof AbortSignal ? candidate : undefined
}

function timeoutFromCacheConfig(cacheConfig: CacheConfig): number | undefined {
  const candidate = cacheConfig.metadata?.timeoutMs
  return typeof candidate === 'number' && Number.isFinite(candidate) ? candidate : undefined
}

function fetchImplFromCacheConfig(cacheConfig: CacheConfig): typeof fetch | undefined {
  const candidate = cacheConfig.metadata?.fetchImpl
  return typeof candidate === 'function' ? (candidate as typeof fetch) : undefined
}

function extractGraphqlErrors(payload: unknown): string | null {
  if (typeof payload !== 'object' || payload === null || Array.isArray(payload)) {
    return 'GraphQL 응답 형식이 올바르지 않습니다.'
  }
  const record = payload as Record<string, unknown>
  if (Array.isArray(record.errors) && record.errors.length > 0) {
    const first = record.errors[0]
    if (
      typeof first === 'object'
      && first !== null
      && typeof (first as Record<string, unknown>).message === 'string'
    ) {
      return ((first as Record<string, unknown>).message as string).trim() || 'GraphQL 요청이 거절되었습니다.'
    }
    return 'GraphQL 요청이 거절되었습니다.'
  }
  if (!('data' in record) || typeof record.data !== 'object' || record.data === null) {
    return 'GraphQL 응답에 data 필드가 없습니다.'
  }
  return null
}

async function executeGraphqlOperation(
  params: RequestParameters,
  variables: Variables,
  cacheConfig: CacheConfig,
): Promise<GraphQLResponse> {
  const queryText = params.text
  if (!queryText) {
    throw new RelayTransportError({
      kind: 'decode',
      status: null,
      code: 'missing_query_text',
      message: `Relay artifact ${params.name} has no query text.`,
      retryable: false,
    })
  }

  const signal = signalFromCacheConfig(cacheConfig)
  const timeoutMs = timeoutFromCacheConfig(cacheConfig)
  const fetchImpl = fetchImplFromCacheConfig(cacheConfig)
  const operationName = params.name || undefined
  const getPath = buildGraphqlGetPath(queryText, variables, operationName)
  const useGet = params.operationKind === 'query' && getPath.length <= GRAPHQL_GET_URL_LIMIT

  const result = useGet
    ? await apiGet<unknown>(getPath, {
        cache: 'no-cache',
        signal,
        timeoutMs,
        fetchImpl,
      })
    : await apiMutate<unknown>(
        'POST',
        '/graphql',
        {
          query: queryText,
          variables,
          ...(operationName ? { operationName } : {}),
        },
        { signal, timeoutMs, fetchImpl },
      )

  if (!result.ok) {
    throw new RelayTransportError(result.error)
  }

  const graphqlError = extractGraphqlErrors(result.value)
  if (graphqlError !== null) {
    throw new RelayTransportError({
      kind: 'server',
      status: 200,
      code: 'graphql_error',
      message: graphqlError,
      retryable: false,
      body: result.value,
    })
  }

  return result.value as GraphQLResponse
}

function createRelayEnvironment(): Environment {
  return new Environment({
    network: Network.create(executeGraphqlOperation),
    store: new Store(new RecordSource()),
  })
}

let cachedEpoch: number | null = null
let cachedEnvironment: Environment | null = null

/**
 * Returns the active Relay `Environment` for the current `sessionEpoch`.
 * When `sessionEpoch` changes, the old `RecordSource` is discarded.
 */
export function getRelayEnvironment(): Environment {
  const epoch = currentSessionEpoch()
  if (cachedEnvironment !== null && cachedEpoch === epoch) {
    return cachedEnvironment
  }
  cachedEpoch = epoch
  cachedEnvironment = createRelayEnvironment()
  return cachedEnvironment
}

export function resetRelayEnvironmentForTest(): void {
  cachedEpoch = null
  cachedEnvironment = null
}

export interface FetchRelayQueryOptions {
  readonly signal?: AbortSignal
  readonly timeoutMs?: number
  readonly fetchImpl?: typeof fetch
  readonly environment?: Environment
}

/**
 * Executes a Relay query via `fetchQuery` (`fetchPolicy: 'network-only'`) so
 * HTTP ETag 304 revalidation and `resourceCache`'s `Observed<T>` / `STREAM_GAP`
 * contracts stay authoritative while still populating Relay's normalized store.
 */
export function fetchRelayQuery<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  opts: FetchRelayQueryOptions = {},
): Promise<Result<TQuery['response'], ApiError>> {
  if (opts.signal?.aborted) {
    return Promise.resolve(
      err({
        kind: 'aborted',
        status: null,
        code: 'aborted',
        message: '요청이 취소되었습니다.',
        retryable: true,
      }),
    )
  }

  const env = opts.environment ?? getRelayEnvironment()
  const metadata: Record<string, unknown> = {}
  if (opts.signal) metadata.signal = opts.signal
  if (opts.timeoutMs !== undefined) metadata.timeoutMs = opts.timeoutMs
  if (opts.fetchImpl) metadata.fetchImpl = opts.fetchImpl

  return new Promise<Result<TQuery['response'], ApiError>>((resolvePromise) => {
    let settled = false
    const finish = (outcome: Result<TQuery['response'], ApiError>) => {
      if (settled) return
      settled = true
      opts.signal?.removeEventListener('abort', onAbort)
      resolvePromise(outcome)
    }

    const observable = fetchQuery<TQuery>(env, query, variables, {
      fetchPolicy: 'network-only',
      networkCacheConfig: {
        force: true,
        metadata,
      },
    })

    let lastData: TQuery['response'] | undefined
    const subscription = observable.subscribe({
      next(data) {
        lastData = data
      },
      error(error: unknown) {
        if (error instanceof RelayTransportError) {
          finish(err(error.apiError))
          return
        }
        const message = error instanceof Error ? error.message : String(error)
        finish(
          err({
            kind: 'decode',
            status: null,
            code: 'relay_error',
            message,
            retryable: false,
            cause: error,
          }),
        )
      },
      complete() {
        if (lastData !== undefined) {
          finish(ok(lastData))
        } else {
          finish(
            err({
              kind: 'decode',
              status: null,
              code: 'empty_graphql_response',
              message: 'GraphQL 응답이 비어 있습니다.',
              retryable: false,
            }),
          )
        }
      },
    })

    function onAbort() {
      subscription.unsubscribe()
      finish(
        err({
          kind: 'aborted',
          status: null,
          code: 'aborted',
          message: '요청이 취소되었습니다.',
          retryable: true,
        }),
      )
    }

    if (opts.signal) {
      opts.signal.addEventListener('abort', onAbort, { once: true })
    }
  })
}
