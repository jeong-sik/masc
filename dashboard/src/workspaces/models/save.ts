/** The one write of the Models screen, `POST /api/v1/runtime/models`. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { apiMutate, type ApiError } from '../../core/transport'
import { isRecord, isStringArray } from '../../lib/type-guards'
import type { Change } from './changes'
import { readRefusals, type Refusal } from './refusals'

/** Changes the server wrote for taking a save back. The screen sends them as they came. */
export type UndoChanges = readonly unknown[]

export type SaveAnswer =
  | { readonly kind: 'saved'; readonly revision: string; readonly undo: UndoChanges; readonly warnings: readonly string[] }
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[] }
  /** The settings moved on since `revision`. Nothing was saved. */
  | { readonly kind: 'moved_on' }
  /** No answer that says what happened. The change may have been saved. */
  | { readonly kind: 'failed'; readonly message: string }

/** `undo` is `null` when something went that no change can write again. Like an empty list, it is no way back. */
function decodeSaved(raw: unknown): Extract<SaveAnswer, { readonly kind: 'saved' }> {
  if (!isRecord(raw) || typeof raw.revision !== 'string' || !(raw.undo === null || Array.isArray(raw.undo)) || !isStringArray(raw.warnings)) {
    throw new Error('the answer to a model settings save has no revision, undo or warnings')
  }
  return { kind: 'saved', revision: raw.revision, undo: raw.undo ?? [], warnings: raw.warnings }
}

function unsaved(error: ApiError): SaveAnswer {
  switch (error.kind) {
    case 'conflict_cas':
      return { kind: 'moved_on' }
    case 'validation': {
      const refusals = readRefusals(error.body, error.message)
      return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'failed', message: error.message }
    }
    default:
      return { kind: 'failed', message: error.message }
  }
}

export async function saveModelChanges(revision: string, changes: readonly Change[] | UndoChanges): Promise<SaveAnswer> {
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models',
    { expected_revision: revision, changes },
    { decode: decodeSaved, timeoutMs: DEFAULT_POST_TIMEOUT_MS },
  )
  return answer.ok ? answer.value : unsaved(answer.error)
}
