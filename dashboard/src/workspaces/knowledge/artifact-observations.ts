import type { ArtifactFormat } from '../../api/artifact-format'
import { fetchPublishedArtifactsGql, mapPublishedArtifactFormat } from '../../api/published-artifacts'
import { noticeNamesFor } from '../../core/observer-notice'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { type PublishedArtifactItem } from './types'
import { asNonEmptyString, asSafeInt, asString } from '../../lib/json-coerce'
import { decodeFailed } from '../../core/transport'

export interface ArtifactListBundle {
  readonly artifacts: readonly PublishedArtifactItem[]
  readonly diagnostics: readonly { readonly id: string; readonly error: string }[]
}

/** Shared catalog for Artifact, Wiki and Work. */
export const PUBLISHED_ARTIFACTS_LIST_KEY = 'kn:artifacts:list'

/** Reads the published artifact list through the shared cache entry. */
export function readPublishedArtifactsList(reason: FetchReason): Promise<Observed<ArtifactListBundle>> {
  return resourceCache.fetch<ArtifactListBundle>(
    PUBLISHED_ARTIFACTS_LIST_KEY,
    fetchPublishedArtifactsList,
    { ttlMs: 15_000, topics: noticeNamesFor(['published_artifacts']), reason },
  )
}

export async function fetchPublishedArtifactsList(signal: AbortSignal): Promise<Result<ArtifactListBundle, ApiError>> {
  const res = await fetchPublishedArtifactsGql(signal)
  if (!res.ok) return res
  const artifacts: PublishedArtifactItem[] = []
  const diagnostics: { id: string; error: string }[] = []
  for (const row of res.value.publishedArtifacts) {
    const id = asNonEmptyString(row.artifactId)
    const latest = row.latestRevision
    const title = asNonEmptyString(latest.title)
    if (!id || !title) continue
    let format: ArtifactFormat
    try {
      format = mapPublishedArtifactFormat(latest.format)
    } catch (cause) {
      return err(decodeFailed(cause instanceof Error ? cause.message : String(cause), 'decode'))
    }
    artifacts.push({
      id,
      revision: asSafeInt(latest.revision) ?? 1,
      title,
      summary: asString(latest.summary, ''),
      format,
      author: asString(latest.author, 'unknown'),
      createdAt: asString(latest.createdAt, ''),
      sha256: asNonEmptyString(latest.body?.sha256) ?? '',
      bytes: asSafeInt(latest.body?.bytes),
      taskId: asNonEmptyString(latest.taskId),
      goalId: asNonEmptyString(latest.goalId),
    })
  }
  for (const d of res.value.diagnostics) {
    const id = asNonEmptyString(d.file)
    const errMsg = asNonEmptyString(d.error)
    if (id && errMsg) diagnostics.push({ id, error: errMsg })
  }
  return ok<ArtifactListBundle>({ artifacts, diagnostics })
}
