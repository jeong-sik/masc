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
  Observable,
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
import { isRecord } from '../lib/type-guards'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  scheduleForbiddenRoleRecheck,
} from './auth'
import { GRAPHQL_CLIENT_HEADERS } from './graphql-client'
import {
  buildGraphqlGetPath,
  documentSource,
  GRAPHQL_GET_URL_LIMIT,
  graphqlDocument,
  graphqlPostBody,
  type GraphqlDocument,
} from './graphql-request'
import { apiGet, apiMutate, type ApiError } from './transport'
import { isUnknownDocumentAnswer, reloadOnceForUnknownDocument } from './unknown-document'

export class RelayTransportError extends Error {
  readonly apiError: ApiError

  constructor(apiError: ApiError) {
    super(apiError.message)
    this.name = 'RelayTransportError'
    this.apiError = apiError
  }
}

function timeoutFromCacheConfig(cacheConfig: CacheConfig): number | undefined {
  const candidate = cacheConfig.metadata?.timeoutMs
  return typeof candidate === 'number' && Number.isFinite(candidate) ? candidate : undefined
}

function fetchImplFromCacheConfig(cacheConfig: CacheConfig): typeof fetch | undefined {
  const candidate = cacheConfig.metadata?.fetchImpl
  return typeof candidate === 'function' ? (candidate as typeof fetch) : undefined
}

function noStoreFromCacheConfig(cacheConfig: CacheConfig): boolean {
  return cacheConfig.metadata?.noStore === true
}

function firstForbiddenGraphqlErrorMessage(payload: unknown): string | null {
  if (typeof payload !== 'object' || payload === null || Array.isArray(payload)) return null
  const errors = (payload as Record<string, unknown>).errors
  if (!Array.isArray(errors) || errors.length === 0) return null
  for (const entry of errors) {
    if (typeof entry !== 'object' || entry === null || Array.isArray(entry)) continue
    const record = entry as Record<string, unknown>
    const extensions = record.extensions
    if (
      typeof extensions === 'object'
      && extensions !== null
      && !Array.isArray(extensions)
      && (extensions as Record<string, unknown>).code === 'FORBIDDEN'
    ) {
      return typeof record.message === 'string' && record.message.trim().length > 0
        ? record.message.trim()
        : 'GraphQL 요청이 거절되었습니다.'
    }
  }
  return null
}

function firstGraphqlErrorMessage(payload: unknown): string | null {
  if (typeof payload !== 'object' || payload === null || Array.isArray(payload)) return null
  const errors = (payload as Record<string, unknown>).errors
  if (!Array.isArray(errors) || errors.length === 0) return null
  const first = errors[0]
  if (
    typeof first === 'object'
    && first !== null
    && typeof (first as Record<string, unknown>).message === 'string'
  ) {
    return ((first as Record<string, unknown>).message as string).trim() || 'GraphQL 요청이 거절되었습니다.'
  }
  return 'GraphQL 요청이 거절되었습니다.'
}

// A storage failure can leave the last complete roster visible. Input errors,
// partial responses and mixed failures still retire the old result.
function rosterUnavailable(payload: unknown): boolean {
  if (!isRecord(payload) || payload.data !== null || !Array.isArray(payload.errors)
    || payload.errors.length !== 1) return false
  const failure: unknown = payload.errors[0]
  return isRecord(failure) && typeof failure.message === 'string' && Array.isArray(failure.path)
    && failure.path.length === 1 && failure.path[0] === 'keepers'
    && isRecord(failure.extensions) && failure.extensions.code === 'KEEPER_ROSTER_UNAVAILABLE'
}

function validateGraphqlResponseEnvelope(payload: unknown): ApiError | null {
  if (typeof payload !== 'object' || payload === null || Array.isArray(payload)) {
    return {
      kind: 'decode',
      status: 200,
      code: 'invalid_graphql_envelope',
      message: 'GraphQL 응답 형식이 올바르지 않습니다.',
      retryable: false,
      body: payload,
    }
  }
  const forbiddenMsg = firstForbiddenGraphqlErrorMessage(payload)
  if (forbiddenMsg !== null) {
    return {
      kind: 'forbidden',
      status: 403,
      code: 'forbidden',
      message: forbiddenMsg,
      retryable: false,
      body: payload,
    }
  }
  const errMsg = firstGraphqlErrorMessage(payload)
  if (errMsg !== null) {
    return {
      kind: 'server',
      status: 200,
      code: 'graphql_error',
      message: errMsg,
      retryable: rosterUnavailable(payload),
      body: payload,
    }
  }
  const record = payload as Record<string, unknown>
  if (
    !('data' in record)
    || typeof record.data !== 'object'
    || record.data === null
    || Array.isArray(record.data)
  ) {
    return {
      kind: 'decode',
      status: 200,
      code: 'invalid_graphql_envelope',
      message: 'GraphQL 응답에 올바른 data 객체가 없습니다.',
      retryable: false,
      body: payload,
    }
  }
  return null
}

function executeGraphqlOperation(
  params: RequestParameters,
  variables: Variables,
  cacheConfig: CacheConfig,
): Observable<GraphQLResponse> {
  return Observable.create((sink) => {
    // Per-flight AbortController: Relay's fetchQueryDeduped calls this teardown
    // only after every shared subscriber unsubscribes, so one caller aborting
    // never cancels a sibling caller sharing the in-flight request.
    const controller = new AbortController()
    let active = true
    const startEpoch = currentSessionEpoch()
    const timeoutMs = timeoutFromCacheConfig(cacheConfig)
    const fetchImpl = fetchImplFromCacheConfig(cacheConfig)
    const noStore = noStoreFromCacheConfig(cacheConfig)
    const operationName = params.name || undefined
    const isQuery = params.operationKind === 'query'

    const send = (document: GraphqlDocument) => {
      const getPath = isQuery ? buildGraphqlGetPath(document, variables, operationName) : null
      const resolvedGetLength = getPath !== null ? resolveWorkspaceUrl(getPath).length : Number.POSITIVE_INFINITY
      return getPath !== null && resolvedGetLength <= GRAPHQL_GET_URL_LIMIT
        ? apiGet<unknown>(getPath, {
            cache: noStore ? 'no-store' : 'no-cache',
            headers: GRAPHQL_CLIENT_HEADERS,
            signal: controller.signal,
            timeoutMs,
            fetchImpl,
          })
        : apiMutate<unknown>(
            'POST',
            '/graphql',
            graphqlPostBody(document, variables, operationName),
            { headers: GRAPHQL_CLIENT_HEADERS, signal: controller.signal, timeoutMs, fetchImpl },
          )
    }

    // The texts `vite serve` and the tests send load once, so the first
    // request may be torn down before they arrive: it then sends nothing.
    const request = documentSource().then((source) => {
      if (!active) throw controller.signal.reason
      const document = source.ok ? graphqlDocument(params, source.value) : source
      if (document.ok) return send(document.value)
      throw new RelayTransportError({
        kind: 'decode',
        status: null,
        code: 'missing_document',
        message: document.error,
        retryable: false,
      })
    })

    void request.then(
      (result) => {
        if (!active) return
        if (!result.ok) {
          if (result.error.status === 400 && isUnknownDocumentAnswer(result.error.body)) {
            reloadOnceForUnknownDocument()
          }
          const gqlMsg = firstGraphqlErrorMessage(result.error.body)
          const enriched: ApiError =
            gqlMsg !== null && result.error.status === 400
              ? { ...result.error, code: 'graphql_error', message: gqlMsg }
              : result.error
          sink.error(new RelayTransportError(enriched))
          return
        }

        const envelopeError = validateGraphqlResponseEnvelope(result.value)
        if (envelopeError !== null) {
          if (
            envelopeError.kind === 'forbidden'
            && authSession.peek().kind === 'signed_in'
            && isEpochCurrent(startEpoch)
          ) {
            scheduleForbiddenRoleRecheck(fetchImpl)
          }
          sink.error(new RelayTransportError(envelopeError))
          return
        }

        sink.next(result.value as GraphQLResponse)
        sink.complete()
      },
      (error: unknown) => {
        if (!active) return
        sink.error(error instanceof Error ? error : new Error(String(error)))
      },
    )

    return () => {
      active = false
      controller.abort()
    }
  })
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

export interface FetchRelaySnapshotOptions extends FetchRelayQueryOptions {
  /**
   * The answer stays out of the browser's HTTP cache and the transport's ETag
   * cache, so private rows do not outlive the section that showed them. Only a
   * snapshot read takes it: it runs on its own Relay environment, so the store
   * does not keep the answer and no read in flight is joined. Without it a GET
   * revalidates with its ETag (`no-cache`).
   */
  readonly noStore?: boolean
}

function abortedError(startEpoch: number): ApiError {
  if (!isEpochCurrent(startEpoch)) {
    return {
      kind: 'epoch_stale',
      status: null,
      code: 'epoch_stale',
      message: '세션 또는 워크스페이스가 변경되어 요청을 중단했습니다.',
      retryable: false,
    }
  }
  return {
    kind: 'aborted',
    status: null,
    code: 'aborted',
    message: '요청이 취소되었습니다.',
    retryable: false,
  }
}

/**
 * A queue snapshot is consumed directly, never through a Relay store reference.
 * Let apiGet share these reads: it starts a new flight after a successful
 * mutation. Relay would otherwise rejoin the older request while any other
 * view is still listening, even with a network-only fetch policy.
 */
export function fetchRelaySnapshot<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  opts: FetchRelaySnapshotOptions,
): Promise<Result<TQuery['response'], ApiError>> {
  const { noStore = false, ...queryOpts } = opts
  return runRelayQuery<TQuery>(
    query,
    variables,
    { ...queryOpts, environment: queryOpts.environment ?? createRelayEnvironment() },
    noStore,
  )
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
  return runRelayQuery<TQuery>(query, variables, opts, false)
}

function runRelayQuery<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  opts: FetchRelayQueryOptions,
  noStore: boolean,
): Promise<Result<TQuery['response'], ApiError>> {
  const startEpoch = currentSessionEpoch()
  if (opts.signal?.aborted) {
    return Promise.resolve(err(abortedError(startEpoch)))
  }

  const env = opts.environment ?? getRelayEnvironment()
  const metadata: Record<string, unknown> = {}
  if (opts.timeoutMs !== undefined) metadata.timeoutMs = opts.timeoutMs
  if (opts.fetchImpl) metadata.fetchImpl = opts.fetchImpl
  if (noStore) metadata.noStore = true

  return new Promise<Result<TQuery['response'], ApiError>>((resolvePromise) => {
    let settled = false
    let listenerAttached = false
    let subscription: { unsubscribe: () => void } | null = null

    const finish = (outcome: Result<TQuery['response'], ApiError>) => {
      if (settled) return
      settled = true
      if (listenerAttached && opts.signal) {
        opts.signal.removeEventListener('abort', onAbort)
        listenerAttached = false
      }
      resolvePromise(outcome)
    }

    function onAbort() {
      subscription?.unsubscribe()
      finish(err(abortedError(startEpoch)))
    }

    const observable = fetchQuery<TQuery>(env, query, variables, {
      fetchPolicy: 'network-only',
      networkCacheConfig: {
        force: true,
        metadata,
      },
    })

    let lastData: TQuery['response'] | undefined
    subscription = observable.subscribe({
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
        if (!isEpochCurrent(startEpoch)) {
          finish(err(abortedError(startEpoch)))
          return
        }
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

    if (!settled && opts.signal) {
      if (opts.signal.aborted) {
        onAbort()
      } else {
        opts.signal.addEventListener('abort', onAbort, { once: true })
        listenerAttached = true
      }
    }
  })
}
