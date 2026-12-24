import { graphql } from 'relay-runtime'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { apiMutate, type ApiError } from '../core/transport'
import { PUBLISHED_ARTIFACT_ID_RE } from '../lib/keeper-media'
import type { PublishedArtifactDetailQuery } from '../__generated__/PublishedArtifactDetailQuery.graphql'
import type { PublishedArtifactsListQuery } from '../__generated__/PublishedArtifactsListQuery.graphql'
import { err, isOk, ok, type Result } from '../lib/result'
import { Schema } from '../lib/wire-schema'
import { ApiRequestError, DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS, get, getPublic, post } from './core'

export const publishedArtifactsListQuery = graphql`
  query PublishedArtifactsListQuery {
    publishedArtifacts {
      __typename
      ... on PublishedArtifactsListing {
        publishedArtifacts {
          artifactId
          url
          latestRevision {
            revision
            title
            summary
            format
            author
            createdAt
            body {
              sha256
              bytes
            }
            taskId
            goalId
          }
        }
        diagnostics {
          file
          error
        }
      }
      ... on PublishedArtifactsUnavailable {
        message
      }
    }
  }
`

export const publishedArtifactDetailQuery = graphql`
  query PublishedArtifactDetailQuery(
    $artifactId: String!
    $revision: Int
    $expectedBasePath: String
    $expectedMascRoot: String
  ) {
    publishedArtifact(
      artifactId: $artifactId
      revision: $revision
      expectedBasePath: $expectedBasePath
      expectedMascRoot: $expectedMascRoot
    ) {
      __typename
      ... on PublishedArtifactDocument {
        publishedArtifact {
          artifactId
          url
        }
        selectedRevision {
          revision
          title
          summary
          format
          author
          createdAt
          body {
            sha256
            bytes
          }
          taskId
          goalId
        }
        content
        mediaRefs
        revisions {
          revision
          title
          summary
          format
          author
          createdAt
          body {
            sha256
            bytes
          }
          taskId
          goalId
        }
        shared
        shareVersion
        workspaceMatched
      }
      ... on PublishedArtifactNotFound {
        artifactId
      }
      ... on PublishedArtifactInvalidRequest {
        message
      }
      ... on PublishedArtifactWorkspaceMismatch {
        message
      }
      ... on PublishedArtifactUnavailable {
        message
      }
    }
  }
`

const revisionFields = {
  revision: Schema.Int.pipe(Schema.positive(), Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER)),
  body: Schema.Struct({ _blob: Schema.Struct({ sha256: Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/)) }) }),
  title: Schema.String, summary: Schema.String,
  format: Schema.Literal('markdown', 'html'),
  author: Schema.String, created_at: Schema.String,
  task_id: Schema.NullOr(Schema.String), goal_id: Schema.NullOr(Schema.String),
}
export const ArtifactRevisionSchema = Schema.Struct(revisionFields)
export const PublishedArtifactSchema = Schema.Struct({
  ...revisionFields,
  id: Schema.String.pipe(Schema.pattern(PUBLISHED_ARTIFACT_ID_RE)),
  url: Schema.String,
})
export const ArtifactPublicationSchema = Schema.Struct({
  schema: Schema.Literal('masc.published_artifact.v1'),
  artifact: PublishedArtifactSchema,
  revision_url: Schema.String,
})
const ListSchema = Schema.Struct({
  artifacts: Schema.Array(PublishedArtifactSchema),
  diagnostics: Schema.Array(Schema.Struct({ id: Schema.String, error: Schema.String })),
})
const DocumentSchema = Schema.Struct({
  artifact: PublishedArtifactSchema, content: Schema.String, revisions: Schema.Array(ArtifactRevisionSchema),
  media_refs: Schema.optional(Schema.Array(Schema.String)),
  shared: Schema.optional(Schema.Boolean),
  share_version: Schema.optional(Schema.Int.pipe(Schema.nonNegative(), Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER))),
})
const ShareSnapshotSchema = Schema.Struct({
  version: Schema.Int.pipe(Schema.nonNegative(), Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER)),
  shared: Schema.Boolean,
})
const ArtifactShareSchema = Schema.Struct({
  id: Schema.String.pipe(Schema.pattern(PUBLISHED_ARTIFACT_ID_RE)),
  receipt: Schema.Struct({
    operation_id: Schema.String.pipe(Schema.pattern(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)),
    expected_version: Schema.Int.pipe(Schema.nonNegative(), Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER)),
    expected_artifact_revision: Schema.Int.pipe(Schema.positive(), Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER)),
    expected_artifact_sha256: Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/)),
    publication_matches: Schema.Boolean,
    requested: Schema.Boolean,
    outcome: Schema.Literal('applied', 'conflict'),
    snapshot: ShareSnapshotSchema,
  }),
  current: ShareSnapshotSchema,
})
export type ArtifactShareOperation = { id: string; operationId: string; expectedVersion: number; shared: boolean;
  expectedArtifactRevision: number; expectedArtifactSha256: string }
export type ArtifactShareResult = typeof ArtifactShareSchema.Type
export type PublishedArtifact = typeof PublishedArtifactSchema.Type
export type ArtifactDocument = typeof DocumentSchema.Type
export type ArtifactList = typeof ListSchema.Type
export type ArtifactPublication = typeof ArtifactPublicationSchema.Type
export type ArtifactDraft = {
  title: string; summary: string; format: 'markdown' | 'html'; content: string;
  task_id?: string | null; goal_id?: string | null;
}
export type ArtifactPublicationRequest = ArtifactDraft & (
  { id?: never; expected_revision?: never } | { id: string; expected_revision: number }
)
const ArtifactWorkspaceSchema = Schema.Struct({ paths: Schema.Struct({
  effective_base_path: Schema.String.pipe(Schema.nonEmptyString()),
  effective_masc_root: Schema.String.pipe(Schema.nonEmptyString()),
}) })
export type ArtifactWorkspace = { readonly basePath: string; readonly mascRoot: string }
export class ArtifactWorkspaceReadUnattested extends Error {
  constructor(readonly document: ArtifactDocument) {
    super('문서 조회의 작업 공간 확인 응답이 없어 공유 상태를 사용할 수 없습니다.')
  }
}

export async function captureArtifactWorkspace(expectedBasePath: string, signal?: AbortSignal,
  opts?: { reportCredentialRefusal?: boolean }): Promise<ArtifactWorkspace> {
  const health = await get<unknown>('/health', { ...(signal ? { signal } : {}), consumeWithinTimeout: true,
    reportCredentialRefusal: opts?.reportCredentialRefusal })
  const { paths } = Schema.decodeUnknownSync(ArtifactWorkspaceSchema)(health)
  if (paths.effective_base_path !== expectedBasePath) {
    throw new Error('서버의 작업 공간이 원고를 작성한 작업 공간과 다릅니다. 원고를 보관하고 연결을 확인해 주세요.')
  }
  return { basePath: paths.effective_base_path, mascRoot: paths.effective_masc_root }
}

export function artifactWorkspaceHeaders(workspace: ArtifactWorkspace): Record<string, string> {
  return { 'x-masc-expected-base-path': workspace.basePath, 'x-masc-expected-masc-root': workspace.mascRoot }
}
export function artifactWorkspaceBody(workspace: ArtifactWorkspace) {
  return { base_path: workspace.basePath, masc_root: workspace.mascRoot }
}
export function artifactWorkspaceQuery(workspace: ArtifactWorkspace): URLSearchParams {
  return new URLSearchParams({ expected_base_path: workspace.basePath, expected_masc_root: workspace.mascRoot })
}

// A member-session request returns a Result. A refused one throws the
// transport's error unchanged, as the unbound request path does.
function memberValue<A>(result: Result<A, ApiError>): A {
  if (isOk(result)) return result.value
  throw result.error
}

// A publication is sent once. Callers retain the returned identity before
// readback; a failed response/readback must never trigger an automatic retry.
export async function publishArtifact(request: ArtifactPublicationRequest, workspace: ArtifactWorkspace): Promise<ArtifactPublication> {
  const path = '/api/v1/published-artifacts'
  const body = { ...request, expected_workspace: artifactWorkspaceBody(workspace) }
  const headers = artifactWorkspaceHeaders(workspace)
  const raw = canAccessMemberWorkspace(authSession.peek())
    ? memberValue(await apiMutate<unknown>('POST', path, body, { headers, timeoutMs: DEFAULT_POST_TIMEOUT_MS }))
    : await post<unknown>(path, body, headers, DEFAULT_POST_TIMEOUT_MS, undefined, true)
  const result = Schema.decodeUnknownSync(ArtifactPublicationSchema)(raw)
  if (request.id !== undefined && (result.artifact.id !== request.id
    || result.artifact.revision !== request.expected_revision + 1)) {
    throw new Error('저장 응답의 문서 또는 버전이 요청과 다릅니다. 적용 여부를 확인해 주세요.')
  }
  return result
}

export async function setPublishedArtifactShared(operation: ArtifactShareOperation, workspace: ArtifactWorkspace): Promise<ArtifactShareResult> {
  let raw: unknown
  let conflicted = false
  try {
    raw = await post<unknown>('/api/v1/published-artifact-shares', {
      id: operation.id, shared: operation.shared, operation_id: operation.operationId,
      expected_version: operation.expectedVersion,
      expected_artifact_revision: operation.expectedArtifactRevision, expected_artifact_sha256: operation.expectedArtifactSha256,
      expected_workspace: { base_path: workspace.basePath, masc_root: workspace.mascRoot },
    }, artifactWorkspaceHeaders(workspace), DEFAULT_POST_TIMEOUT_MS, undefined, true)
  } catch (error) {
    if (typeof error !== 'object' || error === null || !('status' in error)
      || error.status !== 409 || !('responseData' in error)) throw error
    raw = error.responseData
    if (typeof raw === 'object' && raw !== null && 'code' in raw && raw.code === 'workspace_precondition_failed') {
      // Another tab may already have dispatched this operation. The refusal
      // settles only this HTTP attempt, not every attempt with the same ID.
      throw new Error('이번 시도는 작업 공간이 달라 거부됐습니다. 같은 작업의 다른 시도는 미확인입니다.')
    }
    conflicted = true
  }
  const result = Schema.decodeUnknownSync(ArtifactShareSchema)(raw)
  const receipt = result.receipt
  if (result.id !== operation.id || receipt.operation_id !== operation.operationId
    || receipt.expected_version !== operation.expectedVersion || receipt.requested !== operation.shared
    || receipt.expected_artifact_revision !== operation.expectedArtifactRevision
    || receipt.expected_artifact_sha256 !== operation.expectedArtifactSha256
    || (receipt.outcome === 'conflict') !== conflicted
    || (receipt.outcome === 'applied' && (!receipt.publication_matches || receipt.snapshot.version !== operation.expectedVersion + 1
      || receipt.snapshot.shared !== operation.shared))
    || (receipt.outcome === 'conflict' && receipt.publication_matches && receipt.snapshot.version === operation.expectedVersion)
    || result.current.version < receipt.snapshot.version
    || (result.current.version === receipt.snapshot.version && result.current.shared !== receipt.snapshot.shared)) {
    throw new Error('외부 공유 요청 결과가 보낸 작업과 다릅니다. 적용 여부를 확인해 주세요.')
  }
  return result
}

type RelayPublishedArtifactFormat = Extract<
  PublishedArtifactsListQuery['response']['publishedArtifacts'],
  { readonly __typename: 'PublishedArtifactsListing' }
>['publishedArtifacts'][number]['latestRevision']['format']

export type RelayPublishedArtifactDocument = Extract<
  PublishedArtifactDetailQuery['response']['publishedArtifact'],
  { readonly __typename: 'PublishedArtifactDocument' }
>

function unwrapTransport<T>(method: 'GET' | 'POST', path: string, res: Result<T, ApiError>): T {
  if (res.ok) return res.value
  if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') {
    throw new DOMException(res.error.message, 'AbortError')
  }
  throw new ApiRequestError({
    method,
    path,
    status: res.error.status ?? undefined,
    errorCode: res.error.code ?? undefined,
    detail: res.error.message,
    timeout: res.error.kind === 'timeout',
  })
}

export function mapPublishedArtifactFormat(format: RelayPublishedArtifactFormat): 'markdown' | 'html' {
  switch (format) {
    case 'MARKDOWN':
      return 'markdown'
    case 'HTML':
      return 'html'
    default: {
      const unnamed: '%future added value' = format
      throw new Error(`알 수 없는 아티팩트 형식입니다: ${String(unnamed)}`)
    }
  }
}

function parseRevisionVariable(revision: string | undefined): Result<number | null, ApiError> {
  if (revision === undefined) return ok(null)
  if (!/^[1-9][0-9]*$/.test(revision)) {
    return err({
      kind: 'validation',
      status: 400,
      code: 'invalid_revision',
      message: 'revision must be a positive integer',
      retryable: false,
    })
  }
  const parsed = Number(revision)
  if (!Number.isSafeInteger(parsed)) {
    return err({
      kind: 'validation',
      status: 400,
      code: 'invalid_revision',
      message: 'revision must be a positive integer',
      retryable: false,
    })
  }
  return ok(parsed)
}

type RelayPublishedArtifactRevision = RelayPublishedArtifactDocument['revisions'][number]

function mapRevisionToWire(r: RelayPublishedArtifactRevision) {
  return {
    revision: r.revision,
    title: r.title,
    summary: r.summary,
    format: mapPublishedArtifactFormat(r.format),
    author: r.author,
    created_at: r.createdAt,
    body: { _blob: { sha256: r.body.sha256 } },
    task_id: r.taskId ?? null,
    goal_id: r.goalId ?? null,
  }
}

// The REST-shaped artifact row: the artifact's id and URL with one revision's
// values, the latest in the listing and the selected one in a document.
function mapArtifactToWire(artifact: { readonly artifactId: string; readonly url: string }, revision: RelayPublishedArtifactRevision) {
  return { id: artifact.artifactId, url: artifact.url, ...mapRevisionToWire(revision) }
}

function mapDocumentToWire(doc: RelayPublishedArtifactDocument) {
  return {
    artifact: mapArtifactToWire(doc.publishedArtifact, doc.selectedRevision),
    content: doc.content,
    ...(Array.isArray(doc.mediaRefs) ? { media_refs: [...doc.mediaRefs] } : {}),
    revisions: doc.revisions.map(mapRevisionToWire),
    ...(typeof doc.shared === 'boolean' ? { shared: doc.shared } : {}),
    ...(typeof doc.shareVersion === 'number' ? { share_version: doc.shareVersion } : {}),
  }
}

export async function fetchPublishedArtifactsGql(
  signal?: AbortSignal,
): Promise<Result<Extract<PublishedArtifactsListQuery['response']['publishedArtifacts'], { readonly __typename: 'PublishedArtifactsListing' }>, ApiError>> {
  // Let the transport share reads within a publication generation. Another
  // consumer may still be waiting for a pre-publication Relay request.
  const res = await fetchRelaySnapshot<PublishedArtifactsListQuery>(publishedArtifactsListQuery, {}, { signal })
  if (!res.ok) return res
  const result = res.value.publishedArtifacts
  if (!result) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode',
      message: '아티팩트 목록 응답이 비어 있습니다.',
      retryable: false,
    })
  }
  switch (result.__typename) {
    case 'PublishedArtifactsListing':
      return ok(result)
    case 'PublishedArtifactsUnavailable':
      return err({
        kind: 'server',
        status: 500,
        code: 'published_artifacts_unavailable',
        message: result.message,
        retryable: true,
      })
    default: {
      const unnamed: '%other' = result.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'decode',
        message: `알 수 없는 아티팩트 목록 응답 형식입니다: ${String(unnamed)}`,
        retryable: false,
      })
    }
  }
}

export async function fetchPublishedArtifactGql(
  id: string,
  revision: string | undefined,
  opts: {
    readonly signal?: AbortSignal
    readonly workspace?: ArtifactWorkspace
    readonly timeoutMs?: number
  } = {},
): Promise<Result<RelayPublishedArtifactDocument, ApiError>> {
  const parsedRev = parseRevisionVariable(revision)
  if (!parsedRev.ok) return parsedRev
  const variables: PublishedArtifactDetailQuery['variables'] = {
    artifactId: id,
    revision: parsedRev.value,
    expectedBasePath: opts.workspace ? opts.workspace.basePath : null,
    expectedMascRoot: opts.workspace ? opts.workspace.mascRoot : null,
  }
  const fetchOpts = {
    signal: opts.signal,
    ...(opts.timeoutMs !== undefined ? { timeoutMs: opts.timeoutMs } : {}),
  }
  const res = await fetchRelaySnapshot<PublishedArtifactDetailQuery>(publishedArtifactDetailQuery, variables, fetchOpts)
  if (!res.ok) return res
  const result = res.value.publishedArtifact
  if (!result) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode',
      message: '아티팩트 문서 응답이 비어 있습니다.',
      retryable: false,
    })
  }
  switch (result.__typename) {
    case 'PublishedArtifactDocument':
      return ok(result)
    case 'PublishedArtifactNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'artifact_not_found',
        message: `아티팩트(${result.artifactId})를 찾을 수 없습니다.`,
        retryable: false,
      })
    case 'PublishedArtifactInvalidRequest':
      return err({
        kind: 'validation',
        status: 400,
        code: 'invalid_request',
        message: result.message,
        retryable: false,
      })
    case 'PublishedArtifactWorkspaceMismatch':
      return err({
        kind: 'conflict_cas',
        status: 409,
        code: 'workspace_precondition_failed',
        message: result.message,
        retryable: false,
      })
    case 'PublishedArtifactUnavailable':
      return err({
        kind: 'server',
        status: 500,
        code: 'artifact_unavailable',
        message: result.message,
        retryable: true,
      })
    default: {
      const unnamed: '%other' = result.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'decode',
        message: `알 수 없는 아티팩트 문서 응답 형식입니다: ${String(unnamed)}`,
        retryable: false,
      })
    }
  }
}

export async function fetchPublishedArtifacts(signal?: AbortSignal): Promise<ArtifactList> {
  const listing = unwrapTransport('GET', '/graphql', await fetchPublishedArtifactsGql(signal))
  return Schema.decodeUnknownSync(ListSchema)({
    artifacts: listing.publishedArtifacts.map((row) => mapArtifactToWire(row, row.latestRevision)),
    diagnostics: listing.diagnostics.map((d) => ({ id: d.file, error: d.error })),
  })
}

function artifactRequestPath(id: string, revision: string | undefined): string {
  const query = revision === undefined ? '' : `?revision=${encodeURIComponent(revision)}`
  return `/api/v1/published-artifacts/${encodeURIComponent(id)}${query}`
}

function decodeArtifactDocument(id: string, revision: string | undefined, raw: unknown): ArtifactDocument {
  const doc = Schema.decodeUnknownSync(DocumentSchema)(raw)
  if (doc.artifact.id !== id || (revision !== undefined && String(doc.artifact.revision) !== revision)) {
    throw new Error('요청한 문서와 저장된 문서의 식별자가 다릅니다.')
  }
  return doc
}

export async function fetchPublishedArtifact(id: string, revision: string | undefined, signal?: AbortSignal, workspace?: ArtifactWorkspace,
  consumeWithinTimeout = false): Promise<ArtifactDocument> {
  const doc = unwrapTransport(
    'GET',
    '/graphql',
    await fetchPublishedArtifactGql(id, revision, {
      signal,
      workspace,
      ...(consumeWithinTimeout || signal ? { timeoutMs: DEFAULT_GET_TIMEOUT_MS } : {}),
    }),
  )
  return decodeArtifactDocument(id, revision, mapDocumentToWire(doc))
}

// Sharing authority belongs to the exact workspace that admitted the read.
// GraphQL `workspaceMatched` proves the origin checked the pair even if a proxy
// drops ingress headers; ordinary document viewing can still use the unbound API.
export async function fetchWorkspacePublishedArtifact(id: string, revision: string | undefined, workspace: ArtifactWorkspace, signal?: AbortSignal): Promise<ArtifactDocument> {
  const doc = unwrapTransport(
    'GET',
    '/graphql',
    await fetchPublishedArtifactGql(id, revision, {
      signal,
      workspace,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    }),
  )
  const document = decodeArtifactDocument(id, revision, mapDocumentToWire(doc))
  if (doc.workspaceMatched !== true) {
    throw new ArtifactWorkspaceReadUnattested(document)
  }
  return document
}

export async function fetchPublicArtifact(id: string, revision: string | undefined, signal?: AbortSignal): Promise<ArtifactDocument> {
  const raw = await getPublic<unknown>(artifactRequestPath(id, revision), { signal })
  return decodeArtifactDocument(id, revision, raw)
}
