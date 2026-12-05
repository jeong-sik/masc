import { resourceCache, type Observed } from '../../core/resource-cache'
import { apiGet } from '../../core/transport'
import { ok } from '../../lib/result'
import { asNonEmptyString, decodePublishedArtifactItem, isRecord, type PublishedArtifactItem } from './types'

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

export async function fetchPublishedArtifactsList(signal: AbortSignal) {
  const res = await apiGet<unknown>('/api/v1/published-artifacts', { signal })
  if (!res.ok) return res
  const artifacts: PublishedArtifactItem[] = []
  const diagnostics: { id: string; error: string }[] = []
  if (isRecord(res.value)) {
    if (Array.isArray(res.value.artifacts)) {
      for (const row of res.value.artifacts) {
        const dec = decodePublishedArtifactItem(row)
        if (dec) artifacts.push(dec)
      }
    }
    if (Array.isArray(res.value.diagnostics)) {
      for (const d of res.value.diagnostics) {
        if (!isRecord(d)) continue
        const id = asNonEmptyString(d.id)
        const errMsg = asNonEmptyString(d.error)
        if (id && errMsg) diagnostics.push({ id, error: errMsg })
      }
    }
  }
  return ok<ArtifactListBundle>({ artifacts, diagnostics })
}
