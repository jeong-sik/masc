/** The one write of the Models screen, `POST /api/v1/runtime/models`. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { apiMutate, type ApiError } from '../../core/transport'
import type { BilingualCopy } from '../../lib/copy'
import { isRecord, isStringArray } from '../../lib/type-guards'
import type { Change } from './changes'
import type { ModelSettings } from './model-types'
import { readRefusals, type Refusal } from './refusals'

/** Changes the server wrote for taking a save back. The screen sends them as they came. */
export type UndoChanges = readonly unknown[]

export type SaveAnswer =
  /** `undo` is empty when the settings are as they were, and `null` when something went that no change can write again. */
  | { readonly kind: 'saved'; readonly revision: string; readonly undo: UndoChanges | null; readonly warnings: readonly BilingualCopy[] }
  | { readonly kind: 'refused'; readonly refusals: readonly Refusal[] }
  /** Nothing was saved, for a reason that is in no part of the settings: a lock, or a file the server cannot use. */
  | { readonly kind: 'turned_down'; readonly message: string }
  /** The settings moved on since `revision`. Nothing was saved. */
  | { readonly kind: 'moved_on' }
  /** No answer that says what happened. The change may have been saved. */
  | { readonly kind: 'failed'; readonly message: string }

/** What the line of changes asks of the server. */
export interface LineServer {
  /** The settings the screen has. */
  stored(): Promise<ModelSettings | null>
  /** Reads the settings again. `null` when no answer came. */
  reread(): Promise<ModelSettings | null>
  /** The settings of the next read that comes through, whoever asks for it, or `null` when waiting stops. */
  nextRead(signal: AbortSignal): Promise<ModelSettings | null>
  /** Hands over the settings of every read that comes through, whoever asked for it and whether or not a screen is open. */
  follow(seen: (settings: ModelSettings) => void): void
  save(revision: string, changes: readonly Change[] | UndoChanges): Promise<SaveAnswer>
}

/** A key in a file outlives its account: another workspace of the computer may use it. */
export const keyLeft = (account: string): BilingualCopy => ({
  ko: `「${account}」 계정의 키는 이 컴퓨터에 남아 있습니다. 다른 곳에서 쓰지 않으면 키를 만든 곳에서 폐기하세요.`,
  en: `The key of “${account}” is still on this computer. If nothing else uses it, revoke it where it was made.`,
})

/**
 * What a save left for a person to know, `null` when the answer does not say. The server names the accounts whose keys
 * are still in their files, and says the rest in sentences of its own.
 */
export function readWarnings(raw: unknown): readonly BilingualCopy[] | null {
  if (!isRecord(raw) || !isStringArray(raw.keys_left) || !isStringArray(raw.warnings)) return null
  return [
    ...raw.keys_left.map(keyLeft),
    ...raw.warnings.map((text) => ({ ko: text, en: text })),
  ]
}

function decodeSaved(raw: unknown): Extract<SaveAnswer, { readonly kind: 'saved' }> {
  const warnings = readWarnings(raw)
  if (!isRecord(raw) || typeof raw.revision !== 'string' || !(raw.undo === null || Array.isArray(raw.undo)) || warnings === null) {
    throw new Error('the answer to a model settings save has no revision, undo, keys left or warnings')
  }
  return { kind: 'saved', revision: raw.revision, undo: raw.undo, warnings }
}

function unsaved(error: ApiError): SaveAnswer {
  switch (error.kind) {
    case 'conflict_cas':
      return { kind: 'moved_on' }
    case 'validation': {
      const refusals = readRefusals(error.body, error.message)
      return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'turned_down', message: error.message }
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
