/**
 * Editing an `.xlsx` attachment in the editor that runs at another host
 * (`/api/v1/office-editor`). The dashboard shows the editor's page in a frame
 * and hands it the configuration that masc signed; the editor's server then
 * reads and saves the file with masc by itself.
 */

import { apiGet, apiMutate, type ApiError } from '../core/transport'
import { ok, type Result } from '../lib/result'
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

/** The features that masc compares (`Workbook_feature`). */
const WORKBOOK_FEATURES = [
  'values', 'formulas', 'cell formats', 'bold inside a cell', 'layout', 'filters', 'input rules',
  'conditional formats', 'comments', 'links', 'charts', 'pictures', 'shapes', 'sparklines', 'tables',
  'pivot tables', 'inserted files', 'printing', 'protection', 'sheets', 'macros', 'other files',
  'properties', 'names',
] as const

export type WorkbookFeature = (typeof WORKBOOK_FEATURES)[number]

const LossesSchema = Schema.Struct({
  features: Schema.Array(Schema.Struct({
    feature: Schema.Literal(...WORKBOOK_FEATURES),
    had: Schema.NonNegativeInt,
    lost: Schema.NonNegativeInt,
    /** The first places, each from the name of its sheet on. */
    examples: Schema.Array(Schema.Array(Schema.String)),
  })),
  /** Kinds of XML element that vanish and that no feature speaks of. */
  gone: Schema.Array(Schema.NonEmptyString),
})

export type SaveLosses = typeof LossesSchema.Type

export type SaveTrial =
  | { readonly kind: 'told'; readonly losses: SaveLosses }
  /** The file may be edited, and nobody could tell what a save loses. */
  | { readonly kind: 'unknown'; readonly detail: string }

/** masc has no comparison (503), the converter cannot read the file (422), or this build cannot read the answer. */
const isUnknown = ({ kind, status }: ApiError) => status === 503 || status === 422 || kind === 'decode'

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

const NewsSchema = Schema.Struct({
  being_edited: Schema.Boolean,
  closings: Schema.NonNegativeInt,
  saves: Schema.Array(Schema.Struct({
    edited_at: Schema.Finite,
    still_open: Schema.Boolean,
    saved: Schema.optional(Schema.NonEmptyString),
    failed: Schema.optional(Schema.String),
    unchanged: Schema.optional(Schema.Boolean),
    attachment: Schema.optional(Schema.Unknown),
    attachment_error: Schema.optional(Schema.String),
  })),
})

export interface OfficeSave {
  /** The last change in the file, in seconds since 1970. The same time is the same content. */
  readonly editedAt: number
  readonly outcome:
    | { readonly kind: 'saved'; readonly copy: AttachmentRef }
    | { readonly kind: 'failed'; readonly detail: string }
    /** The file is the original, so there is no copy. */
    | { readonly kind: 'unchanged' }
}

export interface OfficeEditNews {
  /** False while a lost connection is away too, so it is no end by itself. */
  readonly beingEdited: boolean
  /** How often masc heard the editor close, a lost connection included. */
  readonly closings: number
  /** The newest content last. */
  readonly saves: readonly OfficeSave[]
}

function decodeNews(raw: unknown): OfficeEditNews {
  const { being_edited: beingEdited, closings, saves } = Schema.decodeUnknownSync(NewsSchema)(raw)
  return {
    beingEdited,
    closings,
    saves: saves.map((save): OfficeSave => {
      const editedAt = save.edited_at
      if (save.failed !== undefined) return { editedAt, outcome: { kind: 'failed', detail: save.failed } }
      if (save.unchanged === true) return { editedAt, outcome: { kind: 'unchanged' } }
      const copy = decodeAttachmentRef(save.attachment)
      return copy
        ? { editedAt, outcome: { kind: 'saved', copy } }
        : { editedAt, outcome: { kind: 'failed', detail: save.attachment_error ?? '저장된 첨부를 찾지 못했습니다.' } }
    }),
  }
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

/** Has the editor save the file with nothing changed. An error is one that an edit of the file would meet too. */
export async function trySave(
  attachment: Pick<AttachmentRef, 'sha256'>,
  options: OfficeEditorRequestOptions = {},
): Promise<Result<SaveTrial, ApiError>> {
  const answer = await apiMutate('POST', `${OFFICE_EDITOR_PATH}/trials/${attachment.sha256}`, undefined, {
    ...options,
    decode: Schema.decodeUnknownSync(LossesSchema),
  })
  if (answer.ok) return ok({ kind: 'told', losses: answer.value })
  return isUnknown(answer.error) ? ok({ kind: 'unknown', detail: answer.error.message }) : answer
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

export function fetchOfficeEditNews(
  edit: Pick<OfficeEdit, 'ticket'>,
  options: OfficeEditorRequestOptions = {},
): Promise<Result<OfficeEditNews, ApiError>> {
  return apiGet(`${OFFICE_EDITOR_PATH}/saves/${edit.ticket}`, { ...options, decode: decodeNews })
}
