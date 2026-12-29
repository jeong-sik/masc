import type { ApiError } from '../core/transport'
import { PUBLISHED_ARTIFACT_ID_RE } from '../lib/keeper-media'
import { err, type Result } from '../lib/result'
import { type DocumentFetchOptions, downloadExport } from './attachments'

/** Mirrors OCaml `Page_export_format.t`. */
export const ARTIFACT_EXPORT_FORMATS = [
  'pdf', 'hwpx', 'hwp', 'docx', 'pptx', 'xlsx', 'markdown', 'html',
] as const
export type ArtifactExportFormat = (typeof ARTIFACT_EXPORT_FORMATS)[number]

const EXPORT_PATH = '/api/v1/published-artifact-exports/'

/** Has the server convert one revision, and saves the file under the name it gives. */
export async function exportPublishedArtifact(
  artifact: { readonly id: string; readonly revision: number },
  format: ArtifactExportFormat,
  opts: DocumentFetchOptions = {},
): Promise<Result<void, ApiError>> {
  if (!PUBLISHED_ARTIFACT_ID_RE.test(artifact.id)) {
    return err({ kind: 'validation', status: null, code: 'invalid_id', message: '올바르지 않은 산출물 ID입니다.', retryable: false })
  }
  const query = new URLSearchParams({ format, revision: String(artifact.revision) })
  return downloadExport(`${EXPORT_PATH}${artifact.id}?${query}`, `${artifact.id}-r${artifact.revision}`, opts)
}
