/**
 * Epoch-scoped Relay Environment backed by `core/transport.ts`.
 *
 * - Read queries travel as `GET /graphql?...` (weak ETag / 304
 *   revalidation via `apiGet`), falling back to
 *   a read-only `POST /graphql` when the encoded URL exceeds GRAPHQL_GET_URL_LIMIT.
 *   A snapshot with private variables always uses a POST body, even for a short query.
 * - A build names the document by id and sends its text when the server
 *   refuses the id (`./graphql-document`).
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
  recheckSession,
  resolveWorkspaceUrl,
} from './auth'
import { GRAPHQL_CLIENT_HEADERS } from './graphql-client'
import { BUNDLE_HASH, documentIdOf, sendDocument, type GraphqlDocument } from './graphql-document'
import { apiGet, apiMutate, apiReadOnce, decodeFailed, requestTimeoutError, type ApiError } from './transport'

/**
 * Maximum encoded GET `/graphql?...` path length before falling back to POST.
 * Over HTTP/1.1 the server reads each request line into `[transport]
 * h1_read_buffer_size` bytes (config/runtime.toml), so this path must fit
 * in it. HTTP/2 does not use that key.
 */
export const GRAPHQL_GET_URL_LIMIT = 7_500

export class RelayTransportError extends Error {
  readonly apiError: ApiError

  constructor(apiError: ApiError) {
    super(apiError.message)
    this.name = 'RelayTransportError'
    this.apiError = apiError
  }
}

/** What went wrong, for an error Relay gave or threw: the transport's, or an answer that did not fit the query. */
export function apiErrorOf(error: unknown): ApiError {
  if (error instanceof RelayTransportError) return error.apiError
  return {
    kind: 'decode',
    status: null,
    code: 'relay_error',
    message: error instanceof Error ? error.message : String(error),
    retryable: false,
    cause: error,
  }
}

/**
 * Strips `#` line comments and collapses non-semantic whitespace outside both
 * `"..."` quoted strings and `"""..."""` GraphQL block strings so multi-fragment
 * queries stay well within GET URL length limits for weak ETag 304.
 */
export function compactGraphqlQuery(query: string): string {
  const out: string[] = []
  let plain = ''
  const flushPlain = () => {
    if (!plain) return
    out.push(
      plain
        .replace(/\s+/g, ' ')
        .replace(/\s*([{}():,])\s*/g, '$1'),
    )
    plain = ''
  }

  let i = 0
  const len = query.length
  while (i < len) {
    const ch = query[i]
    // GraphQL line comment (# ... until CR/LF)
    if (ch === '#') {
      plain += ' '
      i += 1
      while (i < len && query[i] !== '\n' && query[i] !== '\r') i += 1
      continue
    }
    // GraphQL block string literal (""" ... """ with \""" escape)
    if (ch === '"' && query[i + 1] === '"' && query[i + 2] === '"') {
      flushPlain()
      const start = i
      i += 3
      while (i < len) {
        if (query[i] === '\\' && query[i + 1] === '"' && query[i + 2] === '"' && query[i + 3] === '"') {
          i += 4
          continue
        }
        if (query[i] === '"' && query[i + 1] === '"' && query[i + 2] === '"') {
          i += 3
          break
        }
        i += 1
      }
      out.push(query.slice(start, i))
      continue
    }
    // Single-line string literal ("..." with backslash escapes)
    if (ch === '"') {
      flushPlain()
      const start = i
      i += 1
      while (i < len) {
        if (query[i] === '\\' && i + 1 < len) {
          i += 2
          continue
        }
        if (query[i] === '"') {
          i += 1
          break
        }
        i += 1
      }
      out.push(query.slice(start, i))
      continue
    }
    plain += ch
    i += 1
  }
  flushPlain()
  return out.join('').trim()
}

export function buildGraphqlGetPath(
  query: string,
  variables: Variables,
  operationName?: string | null,
): string {
  return graphqlGetPath({ query: compactGraphqlQuery(query) }, variables, operationName)
}

function graphqlGetPath(
  document: { readonly query: string } | { readonly documentId: string },
  variables: Variables,
  operationName?: string | null,
): string {
  const params = new URLSearchParams(document)
  if (Object.keys(variables).length > 0) {
    params.set('variables', JSON.stringify(variables))
  }
  if (operationName && operationName.length > 0) {
    params.set('operationName', operationName)
  }
  return `/graphql?${params.toString()}`
}

function timeoutFromCacheConfig(cacheConfig: CacheConfig): number | undefined {
  const candidate = cacheConfig.metadata?.timeoutMs
  return typeof candidate === 'number' && Number.isFinite(candidate) ? candidate : undefined
}

function fetchImplFromCacheConfig(cacheConfig: CacheConfig): typeof fetch | undefined {
  const candidate = cacheConfig.metadata?.fetchImpl
  return typeof candidate === 'function' ? (candidate as typeof fetch) : undefined
}

/** `FetchRelayQueryOptions.refusal`, asked about an answer. */
function refusalOf(cacheConfig: CacheConfig, payload: unknown, isQuery: boolean): ApiError | null {
  const candidate = cacheConfig.metadata?.refusal
  if (typeof candidate !== 'function' || !isRecord(payload)) return null
  let message: string | null
  try {
    message = (candidate as (answer: unknown) => string | null)(payload.data)
  } catch (error) {
    // Nothing has checked the shape of the answer yet. A throw from here would reach neither
    // the sink nor the caller, and the read would never end.
    return decodeFailed(`Invalid GraphQL response: ${error instanceof Error ? error.message : String(error)}`)
  }
  if (message === null) return null
  return { kind: 'server', status: 200, code: 'unreadable', message, retryable: isQuery, body: payload }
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

function graphqlUnavailable(payload: unknown): boolean {
  if (!isRecord(payload) || payload.data !== null || !Array.isArray(payload.errors)
    || payload.errors.length !== 1) return false
  const failure: unknown = payload.errors[0]
  return isRecord(failure) && typeof failure.message === 'string'
    && isRecord(failure.extensions) && failure.extensions.code === 'UNAVAILABLE'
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
    const unavailable = graphqlUnavailable(payload)
    return {
      kind: 'server',
      status: 200,
      code: unavailable ? 'graphql_unavailable' : 'graphql_error',
      message: errMsg,
      retryable: unavailable || rosterUnavailable(payload),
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
    const queryText = params.text
    if (!queryText) {
      sink.error(
        new RelayTransportError({
          kind: 'decode',
          status: null,
          code: 'missing_query_text',
          message: `Relay artifact ${params.name} has no query text.`,
          retryable: false,
        }),
      )
      return undefined
    }

    // Per-flight AbortController: Relay's fetchQueryDeduped calls this teardown
    // only after every shared subscriber unsubscribes, so one caller aborting
    // never cancels a sibling caller sharing the in-flight request.
    const controller = new AbortController()
    let active = true
    const startEpoch = currentSessionEpoch()
    const isQuery = params.operationKind === 'query'
    // Relay deduplicates queries by environment and request identifier, so
    // shared transport deadlines apply only to non-deduplicated mutations.
    // Query callers enforce per-caller deadlines via `fetchRelayQuery`.
    const timeoutMs = isQuery ? undefined : timeoutFromCacheConfig(cacheConfig)
    const fetchImpl = fetchImplFromCacheConfig(cacheConfig)
    const privateVariables = cacheConfig.metadata?.privateVariables === true
    const noStore = privateVariables || cacheConfig.metadata?.noStore === true
    const operationName = params.name || undefined
    // Keep the same document and id across server versions. The URL also
    // separates ETags and in-flight reads for the two representations.
    const preparation = isQuery ? [
      cacheConfig.metadata?.keeperTurnPreparation === 'addonStartWait' && 'keeperTurnPreparation=addonStartWait',
      cacheConfig.metadata?.keeperInputPreparation === 'promptCaptureId' && 'keeperInputPreparation=promptCaptureId',
      cacheConfig.metadata?.keeperTurnEvidence === 'retained' && 'keeperTurnEvidence=retained',
    ].filter(Boolean).join('&') : ''

    const options = { headers: GRAPHQL_CLIENT_HEADERS, signal: controller.signal, timeoutMs, fetchImpl }
    const send = (document: GraphqlDocument) => {
      if (isQuery && !privateVariables) {
        const documentPath = document.kind === 'id'
          ? graphqlGetPath({ documentId: document.documentId }, variables, operationName)
          : buildGraphqlGetPath(document.text, variables, operationName)
        const path = preparation ? documentPath + '&' + preparation : documentPath
        if (resolveWorkspaceUrl(path).length <= GRAPHQL_GET_URL_LIMIT) {
          return noStore
            ? apiReadOnce<unknown>({ method: 'GET', path, cache: 'no-store' }, options)
            : apiGet<unknown>(path, { ...options, cache: 'no-cache' })
        }
      }
      const body = {
        ...(document.kind === 'id' ? { documentId: document.documentId } : { query: document.text }),
        variables,
        ...(operationName ? { operationName } : {}),
      }
      return isQuery
        ? apiReadOnce<unknown>({
            method: 'POST', path: preparation ? '/graphql?' + preparation : '/graphql',
            body, cache: noStore ? 'no-store' : undefined,
          }, options)
        : apiMutate<unknown>('POST', '/graphql', body, options)
    }

    void sendDocument(documentIdOf(params, BUNDLE_HASH), queryText, send).then(
      (result) => {
        if (!active) return
        if (!result.ok) {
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
            recheckSession(fetchImpl)
          }
          sink.error(new RelayTransportError(envelopeError))
          return
        }

        const refusal = refusalOf(cacheConfig, result.value, isQuery)
        if (refusal !== null) {
          sink.error(new RelayTransportError(refusal))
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

/** A view that can lose access within a session owns its store until that read permission ends. */
export function createRelayEnvironment(): Environment {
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

export interface FetchRelayQueryOptions<TResponse = unknown> {
  /** A preparation phase this reader can handle beyond the original enum. */
  readonly keeperTurnPreparation?: 'addonStartWait'
  /** Opt into prompt receipts on provider manifests with strict legacy readers. */
  readonly keeperInputPreparation?: 'promptCaptureId'
  readonly keeperTurnEvidence?: 'retained'
  readonly signal?: AbortSignal
  /** Total wait for this caller, including a document retry. Only the
   * last subscriber leaving cancels the request. Disabled by default. */
  readonly timeoutMs?: number
  readonly fetchImpl?: typeof fetch
  readonly environment?: Environment
  /**
   * Why an answer is none: a union member in it says that the server cannot read what was asked for. The read
   * then fails in those words and the store keeps what it had, so a screen can leave up what it shows.
   */
  readonly refusal?: (answer: TResponse) => string | null
  /** Inspect the network answer before normalization. A subscriber joining
   * an older execution receives no such observation of its own. */
  readonly observeAnswer?: (answer: unknown) => void
}

export interface FetchRelaySnapshotOptions extends FetchRelayQueryOptions {
  /**
   * The answer stays out of the browser's HTTP cache and the transport's ETag
   * cache, so private rows do not outlive the section that showed them. Only a
   * snapshot read takes it. Even with a supplied `environment`, the
   * snapshot runs on its own Relay environment, so the supplied store
   * does not keep the answer and no read in flight is joined. Without it a GET
   * revalidates with its ETag (`no-cache`).
   */
  readonly noStore?: boolean
  /** Keep input such as an unpublished draft out of the URL, including
   * on document retries. Also isolates the read and disables caching. */
  readonly privateVariables?: boolean
}

function abortedError(startEpoch: number): ApiError {
  if (!isEpochCurrent(startEpoch)) {
    return {
      kind: 'epoch_stale',
      status: null,
      code: 'epoch_stale',
      message: '세션 또는 작업 공간이 변경되어 요청을 중단했습니다.',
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
  const { noStore, privateVariables, environment, ...rest } = opts
  const policy = privateVariables ? 'private-input' : noStore ? 'no-store' : 'ordinary'
  const snapshotEnvironment = policy === 'ordinary' && environment ? environment : createRelayEnvironment()
  return runRelayQuery<TQuery>(query, variables, { ...rest, environment: snapshotEnvironment }, policy)
}

/**
 * Executes a Relay query via `fetchQuery` (`fetchPolicy: 'network-only'`) so
 * HTTP ETag 304 revalidation and `resourceCache`'s `Observed<T>` / `STREAM_GAP`
 * contracts stay authoritative while still populating Relay's normalized store.
 */
export function fetchRelayQuery<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  opts: FetchRelayQueryOptions<TQuery['response']> = {},
): Promise<Result<TQuery['response'], ApiError>> {
  return runRelayQuery<TQuery>(query, variables, opts, 'ordinary')
}

function runRelayQuery<TQuery extends OperationType>(
  query: GraphQLTaggedNode,
  variables: TQuery['variables'],
  opts: FetchRelayQueryOptions<TQuery['response']>,
  policy: 'ordinary' | 'no-store' | 'private-input',
): Promise<Result<TQuery['response'], ApiError>> {
  const startEpoch = currentSessionEpoch()
  if (opts.signal?.aborted) {
    return Promise.resolve(err(abortedError(startEpoch)))
  }

  const env = opts.environment ?? getRelayEnvironment()
  const metadata: Record<string, unknown> = {}
  if (opts.keeperTurnPreparation) metadata.keeperTurnPreparation = opts.keeperTurnPreparation
  if (opts.keeperInputPreparation) metadata.keeperInputPreparation = opts.keeperInputPreparation
  if (opts.keeperTurnEvidence) metadata.keeperTurnEvidence = opts.keeperTurnEvidence
  if (opts.fetchImpl) metadata.fetchImpl = opts.fetchImpl
  if (policy === 'private-input') metadata.privateVariables = true
  if (policy === 'no-store') metadata.noStore = true
  if (opts.refusal || opts.observeAnswer) {
    if (opts.observeAnswer) metadata.noStore = true
    metadata.refusal = (answer: TQuery['response']) => {
      const refusal = opts.refusal?.(answer) ?? null
      if (refusal === null) opts.observeAnswer?.(answer)
      return refusal
    }
  }

  return new Promise<Result<TQuery['response'], ApiError>>((resolvePromise) => {
    let settled = false
    let listenerAttached = false
    let deadline: ReturnType<typeof setTimeout> | undefined
    let subscription: { unsubscribe: () => void } | null = null

    const finish = (outcome: Result<TQuery['response'], ApiError>) => {
      if (settled) return
      settled = true
      if (deadline !== undefined) clearTimeout(deadline)
      if (listenerAttached && opts.signal) {
        opts.signal.removeEventListener('abort', onAbort)
        listenerAttached = false
      }
      resolvePromise(outcome)
    }

    function stopWaiting(reason: ApiError) {
      if (settled) return
      finish(err(reason))
      subscription?.unsubscribe()
    }

    function onAbort() {
      stopWaiting(abortedError(startEpoch))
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
        finish(err(apiErrorOf(error)))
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
    // Relay shares a network execution by environment and request identifier.
    // A deadline in its metadata would belong to the first caller and stop
    // every subscriber, including those that joined later.
    const { timeoutMs } = opts
    if (!settled && timeoutMs !== undefined && Number.isFinite(timeoutMs) && timeoutMs > 0) {
      deadline = setTimeout(() => {
        stopWaiting(isEpochCurrent(startEpoch) ? requestTimeoutError(timeoutMs) : abortedError(startEpoch))
      }, timeoutMs)
    }
  })
}
