import { fetchPublishedArtifactsGql, mapPublishedArtifactFormat } from '../../api/published-artifacts'
import { resourceCache, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { asNonEmptyString, asSafeInt, asString, type PublishedArtifactItem } from './types'

export interface ArtifactListBundle {
  readonly artifacts: readonly PublishedArtifactItem[]
  readonly diagnostics: readonly { readonly id: string; readonly error: string }[]
}

/** Shared catalog for Artifact, Wiki and Work. */
export const PUBLISHED_ARTIFACTS_LIST_KEY = 'kn:artifacts:list'

/** Reads the published artifact list through the shared cache entry. */
export function readPublishedArtifactsList(reason: 'mount' | 'manual'): Promise<Observed<ArtifactListBundle>> {
  return resourceCache.fetch<ArtifactListBundle>(
    PUBLISHED_ARTIFACTS_LIST_KEY,
    fetchPublishedArtifactsList,
    { ttlMs: 15_000, topics: ['artifacts'], reason },
  )
}

export async function fetchPublishedArtifactsList(signal: AbortSignal): Promise<Result<ArtifactListBundle, ApiError>> {
  const res = await fetchPublishedArtifactsGql(signal)
  if (!res.ok) return res
  const artifacts: PublishedArtifactItem[] = []
  const diagnostics: { id: string; error: string }[] = []
  for (const row of res.value.artifacts) {
    const id = asNonEmptyString(row.artifactId)
    const title = asNonEmptyString(row.title)
    if (!id || !title) continue
    let format: 'markdown' | 'html'
    try {
      format = mapPublishedArtifactFormat(row.format)
    } catch (cause) {
      return err({
        kind: 'decode',
        status: 200,
        code: 'decode',
        message: cause instanceof Error ? cause.message : String(cause),
        retryable: false,
      })
    }
    artifacts.push({
      id,
      revision: asSafeInt(row.revision) ?? 1,
      title,
      summary: asString(row.summary, ''),
      format,
      author: asString(row.author, 'unknown'),
      createdAt: asString(row.createdAt, ''),
      sha256: asNonEmptyString(row.body?.sha256) ?? '',
      bytes: asSafeInt(row.body?.bytes),
      taskId: asNonEmptyString(row.taskId),
      goalId: asNonEmptyString(row.goalId),
    })
  }
  for (const d of res.value.diagnostics) {
    const id = asNonEmptyString(d.file)
    const errMsg = asNonEmptyString(d.error)
    if (id && errMsg) diagnostics.push({ id, error: errMsg })
  }
  return ok<ArtifactListBundle>({ artifacts, diagnostics })
}
