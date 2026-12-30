/**
 * Editing an `.xlsx` attachment in the editor that runs at another host
 * (`/api/v1/office-editor`). The dashboard shows the editor's page in a frame
 * and hands it the configuration that masc signed; the editor's server then
 * reads and saves the file with masc by itself.
 */

import { apiGet, apiMutate, type ApiError } from '../core/transport'
import type { Result } from '../lib/result'
import { Schema } from '../lib/wire-schema'
import { decodeAttachmentRef, type AttachmentRef } from './attachments'

const OFFICE_EDITOR_PATH = '/api/v1/office-editor'

const StateSchema = Schema.Struct({
  state: Schema.Literal('not_set_up', 'ready', 'misconfigured'),
  detail: Schema.optional(Schema.NonEmptyString),
})

/** `misconfigured` says which setting is missing or wrong. */
export type OfficeEditorState =
  | { readonly kind: 'not_set_up' }
  | { readonly kind: 'ready' }
  | { readonly kind: 'misconfigured'; readonly detail: string }

function decodeState(raw: unknown): OfficeEditorState {
  const { state, detail } = Schema.decodeUnknownSync(StateSchema)(raw)
  if (state !== 'misconfigured') return { kind: state }
  if (detail === undefined) throw new Error('편집기 설정에서 무엇이 잘못됐는지 빠졌습니다.')
  return { kind: 'misconfigured', detail }
}

const EditSchema = Schema.Struct({
  ticket: Schema.NonEmptyString,
  editor: Schema.NonEmptyString,
  configuration: Schema.Unknown,
})

export interface OfficeEdit {
  /** Names this edit when asking for its saves. */
  readonly ticket: string
  /** The origin the editor's page is served from. */
  readonly editor: string
  readonly configuration: unknown
}

function decodeEdit(raw: unknown): OfficeEdit {
  const { ticket, editor, configuration } = Schema.decodeUnknownSync(EditSchema)(raw)
  return { ticket, editor: new URL(editor).origin, configuration }
}

const SavesSchema = Schema.Struct({
  saves: Schema.Array(Schema.Struct({
    row: Schema.Struct({
      at: Schema.Finite,
      still_open: Schema.Boolean,
      saved: Schema.optional(Schema.NonEmptyString),
      failed: Schema.optional(Schema.String),
      unchanged: Schema.optional(Schema.Boolean),
    }),
    attachment: Schema.Unknown,
  })),
})

export interface OfficeSave {
  /** Seconds since 1970. */
  readonly at: number
  /** False once the editor closed. A failed one may be followed by another. */
  readonly stillOpen: boolean
  readonly outcome:
    | { readonly kind: 'saved'; readonly copy: AttachmentRef }
    | { readonly kind: 'failed'; readonly detail: string }
    /** What the editor holds is the original, so there is no copy. */
    | { readonly kind: 'unchanged' }
}

function decodeSaves(raw: unknown): readonly OfficeSave[] {
  return Schema.decodeUnknownSync(SavesSchema)(raw).saves.map(({ row, attachment }) => {
    const save = { at: row.at, stillOpen: row.still_open }
    if (row.failed !== undefined) return { ...save, outcome: { kind: 'failed', detail: row.failed } }
    if (row.unchanged === true) return { ...save, outcome: { kind: 'unchanged' } }
    const copy = decodeAttachmentRef(attachment)
    return copy
      ? { ...save, outcome: { kind: 'saved', copy } }
      : { ...save, outcome: { kind: 'failed', detail: '저장된 첨부를 찾지 못했습니다.' } }
  })
}

export interface OfficeEditorRequestOptions {
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
}

export function fetchOfficeEditorState(
  options: OfficeEditorRequestOptions = {},
): Promise<Result<OfficeEditorState, ApiError>> {
  return apiGet(OFFICE_EDITOR_PATH, { ...options, decode: decodeState })
}

export function startOfficeEdit(
  attachment: Pick<AttachmentRef, 'sha256'>,
  options: OfficeEditorRequestOptions = {},
): Promise<Result<OfficeEdit, ApiError>> {
  return apiMutate('POST', `${OFFICE_EDITOR_PATH}/edits/${attachment.sha256}`, undefined, {
    ...options,
    decode: decodeEdit,
  })
}

/** In the order the editor saved; the closing ones last. */
export function fetchOfficeSaves(
  edit: Pick<OfficeEdit, 'ticket'>,
  options: OfficeEditorRequestOptions = {},
): Promise<Result<readonly OfficeSave[], ApiError>> {
  return apiGet(`${OFFICE_EDITOR_PATH}/saves/${edit.ticket}`, { ...options, decode: decodeSaves })
}
