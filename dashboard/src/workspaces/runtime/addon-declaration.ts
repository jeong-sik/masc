/**
 * Runtime → Add-ons: one declaration file as the server reads and writes it
 * (`GET` and `POST /api/v1/lane-addons/declaration`, `Lane_addon_declaration`).
 *
 * The server parses every declaration text (`enabled`, `run_id`, `binding`) and
 * refuses one that does not load; the dashboard carries no TOML grammar of its own.
 */

import {
  describeWireType,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
  isJsonRecord,
} from '../../lib/wire-decode'

export interface DeclarationDocument {
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceText: string
  /** SHA-256 of the text; a save names the revision it was edited from. */
  readonly sourceRevision: string
  /** What the server's validation says of this text; empty when the declaration loads. */
  readonly messages: readonly string[]
  /** Whether the declaration is enabled, as the server's loader read it; null when the loader refuses the text. */
  readonly enabled: boolean | null
  /** The run the server's loader read from the text; null when the loader refuses the text. */
  readonly runId: string | null
  /**
   * The binding the server's loader read from the text, in the shape a worker record states its own; null when
   * the loader refuses the text. It is what the file declares, which the worker may not run with yet.
   */
  readonly binding: Readonly<Record<string, unknown>> | null
}

/** A field the server always writes, as a value or as null. */
function nullable<T>(record: Record<string, unknown>, field: string, context: string, is: (value: unknown) => value is T, what: string): T | null {
  const value = record[field]
  if (value === null) return null
  if (is(value)) return value
  throw new Error(`${context}: ${field} 가 ${what}도 null 도 아닙니다(${describeWireType(value)}).`)
}

const isBoolean = (value: unknown): value is boolean => typeof value === 'boolean'
const isString = (value: unknown): value is string => typeof value === 'string'

const WRITE_STATES = ['created', 'saved', 'unchanged'] as const

export interface DeclarationReceipt {
  readonly document: DeclarationDocument
  readonly state: (typeof WRITE_STATES)[number]
  /** null when the write is durable; otherwise why the server could not confirm it. */
  readonly unconfirmed: string | null
}

export function decodeDeclarationDocument(raw: unknown, context: string): DeclarationDocument {
  const record = expectWireRecord(raw, context)
  const validation = expectRequiredRecordField(record, 'validation', context)
  return {
    fileName: expectRequiredStringField(record, 'file_name', context),
    sourcePath: expectRequiredStringField(record, 'source_path', context),
    sourceText: expectRequiredStringField(record, 'source_text', context),
    sourceRevision: expectRequiredStringField(record, 'source_revision', context),
    messages: expectStringElements(
      expectRequiredArrayField<unknown>(validation, 'messages', `${context} validation`), 'messages', `${context} validation`,
    ),
    enabled: nullable(record, 'enabled', context, isBoolean, '불리언'),
    runId: nullable(record, 'run_id', context, isString, '문자열'),
    binding: nullable(record, 'binding', context, isJsonRecord, '객체'),
  }
}

export function decodeDeclarationReceipt(raw: unknown): DeclarationReceipt {
  const context = 'POST /api/v1/lane-addons/declaration'
  const record = expectWireRecord(raw, context)
  const write = expectRequiredRecordField(record, 'write', context)
  const state = WRITE_STATES.find((known) => known === write.state)
  if (state === undefined) throw new Error(`${context}: write.state ${JSON.stringify(write.state)} 는 모르는 값입니다.`)
  const durability = write.durability
  if (durability !== 'durable' && durability !== 'unconfirmed') {
    throw new Error(`${context}: write.durability ${JSON.stringify(durability)} 는 모르는 값입니다.`)
  }
  return {
    document: decodeDeclarationDocument(record.document, `${context} document`),
    state,
    unconfirmed: durability === 'durable' ? null : typeof write.detail === 'string' ? write.detail : '',
  }
}

/**
 * The `enabled` a module's switch goes by. Where the file is ahead of what the server last read, it goes by the
 * server loader's reading of the file. Where the server has read this very file the list stands, and likewise
 * where the loader refused the file (`file.enabled === null`).
 */
export function enabledToGoBy(file: DeclarationDocument | null, listedRevision: string | null, listedEnabled: boolean): boolean {
  return file === null || file.sourceRevision === listedRevision || file.enabled === null ? listedEnabled : file.enabled
}
