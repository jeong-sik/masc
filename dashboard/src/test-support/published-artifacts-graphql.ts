/**
 * Test helper for mocking Relay `PublishedArtifactsListQuery`,
 * `PublishedArtifactDetailQuery`, and `MarkdownEmbedRuntimeArtifactsQuery`
 * responses from existing REST-shaped published-artifact fixtures.
 */

export function isPublishedArtifactsListGqlUrl(url: string): boolean {
  return url.includes('/graphql')
    && (url.includes('PublishedArtifactsListQuery')
      || url.includes('MarkdownEmbedRuntimeArtifactsQuery'))
}

export function isPublishedArtifactDetailGqlUrl(url: string): boolean {
  return url.includes('/graphql') && url.includes('PublishedArtifactDetailQuery')
}

export function parseGqlVariables(url: string): Record<string, unknown> {
  const qIdx = url.indexOf('?')
  if (qIdx < 0) return {}
  const raw = new URLSearchParams(url.slice(qIdx + 1)).get('variables')
  if (!raw) return {}
  try {
    const parsed: unknown = JSON.parse(raw)
    return typeof parsed === 'object' && parsed !== null && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : {}
  } catch {
    return {}
  }
}

function asRecord(v: unknown): Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
    ? (v as Record<string, unknown>)
    : {}
}

function toFormatEnum(format: unknown): string {
  if (format === 'html' || format === 'HTML') return 'HTML'
  if (format === 'markdown' || format === 'MARKDOWN') return 'MARKDOWN'
  return typeof format === 'string' ? format : 'MARKDOWN'
}

function toGqlBlob(raw: unknown): Record<string, unknown> {
  const r = asRecord(raw)
  const body = asRecord(r.body)
  const blob = asRecord(body._blob ?? body)
  return {
    sha256: String(blob.sha256 ?? r.sha256 ?? ''),
    bytes: typeof blob.bytes === 'number' ? blob.bytes : (typeof r.bytes === 'number' ? r.bytes : 0),
  }
}

export function toGqlPublishedArtifactRevision(raw: unknown): Record<string, unknown> {
  const r = asRecord(raw)
  return {
    revision: typeof r.revision === 'number' ? r.revision : 1,
    title: String(r.title ?? ''),
    summary: String(r.summary ?? ''),
    format: toFormatEnum(r.format),
    author: String(r.author ?? 'unknown'),
    createdAt: String(r.createdAt ?? r.created_at ?? ''),
    body: toGqlBlob(r),
    taskId: (r.taskId ?? r.task_id ?? null) as string | null,
    goalId: (r.goalId ?? r.goal_id ?? null) as string | null,
  }
}

/** A `PublishedArtifact` from a REST artifact row. Its latest revision is
 * `latest`, the row itself unless a document passes its newest revision. */
export function toGqlPublishedArtifact(raw: unknown, latest: unknown = raw): Record<string, unknown> {
  const r = asRecord(raw)
  const artifactId = String(r.artifactId ?? r.id ?? '')
  return {
    id: btoa(`PublishedArtifact:${artifactId}`),
    artifactId,
    url: String(r.url ?? `/dashboard/#/knowledge/artifacts/${artifactId}`),
    latestRevision: toGqlPublishedArtifactRevision(latest),
  }
}

export function makePublishedArtifactsListingGqlEnvelope(restPayload: {
  readonly artifacts: readonly unknown[]
  readonly diagnostics?: readonly unknown[]
}) {
  return {
    data: {
      publishedArtifacts: {
        __typename: 'PublishedArtifactsListing',
        publishedArtifacts: restPayload.artifacts.map((artifact) => toGqlPublishedArtifact(artifact)),
        diagnostics: (restPayload.diagnostics ?? []).map((d) => {
          const rec = asRecord(d)
          return {
            file: String(rec.file ?? rec.id ?? ''),
            error: String(rec.error ?? ''),
          }
        }),
      },
    },
  }
}

export function makePublishedArtifactDocumentGqlEnvelope(restPayload: {
  readonly artifact: unknown
  readonly content: string
  readonly media_refs?: readonly string[]
  readonly revisions?: readonly unknown[]
  readonly shared?: boolean
  readonly share_version?: number
  readonly workspaceMatched?: boolean
}) {
  return {
    data: {
      publishedArtifact: {
        __typename: 'PublishedArtifactDocument',
        publishedArtifact: toGqlPublishedArtifact(restPayload.artifact, restPayload.revisions?.[0] ?? restPayload.artifact),
        selectedRevision: toGqlPublishedArtifactRevision(restPayload.artifact),
        content: restPayload.content,
        mediaRefs: restPayload.media_refs ? [...restPayload.media_refs] : [],
        revisions: (restPayload.revisions ?? []).map(toGqlPublishedArtifactRevision),
        shared: typeof restPayload.shared === 'boolean' ? restPayload.shared : null,
        shareVersion: typeof restPayload.share_version === 'number' ? restPayload.share_version : null,
        workspaceMatched: restPayload.workspaceMatched ?? false,
      },
    },
  }
}
