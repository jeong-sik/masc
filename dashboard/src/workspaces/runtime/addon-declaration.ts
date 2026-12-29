/**
 * Lanes → Add-ons: one declaration file as the server reads and writes it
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
} from '../../lib/wire-decode'
import { isRecord } from '../../lib/type-guards'

export const DECLARATION_PATH = '/api/v1/lane-addons/declaration'

export interface WebhookPort {
  readonly id: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
}

export interface DeclarationDocument {
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceText: string
  /** SHA-256 of the text; a save names the revision it was edited from. */
  readonly sourceRevision: string
  /** Null when parsing failed. Older servers omit the field entirely. */
  readonly installationId: string | null | undefined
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
  /** Saved bindings only. Null for an unreadable declaration or a server without this projection. */
  readonly webhookPorts: readonly WebhookPort[] | null
}

function webhookPortsOf(record: Record<string, unknown>, context: string): readonly WebhookPort[] | null {
  if (record.webhook_ports === null || record.webhook_ports === undefined) return null
  return expectRequiredArrayField(record, 'webhook_ports', context).map((value, index) => {
    const path = `${context} webhook_ports[${index}]`
    const binding = expectWireRecord(value, path)
    const direction = expectRequiredStringField(binding, 'direction', path)
    if (direction !== 'inbound' && direction !== 'outbound') throw new Error(`${path}: 알 수 없는 Webhook 방향입니다.`)
    return {
      id: expectRequiredStringField(binding, 'id', path),
      direction,
      port: expectRequiredStringField(binding, 'port', path),
    }
  })
}

/** A field the server always writes, as a value or as null. */
function nullable<T>(record: Record<string, unknown>, field: string, context: string, is: (value: unknown) => value is T, what: string): T | null {
  const value = record[field]
  if (value === null) return null
  if (is(value)) return value
  throw new Error(`${context}: ${field}이(가) ${what}도 null도 아닙니다(${describeWireType(value)}).`)
}

const isBoolean = (value: unknown): value is boolean => typeof value === 'boolean'
const isString = (value: unknown): value is string => typeof value === 'string'

const WRITE_STATES = ['created', 'saved', 'unchanged', 'removed'] as const

export interface DeclarationReceipt {
  readonly document: DeclarationDocument
  readonly state: (typeof WRITE_STATES)[number]
  /** null when the write is durable; otherwise why the server could not confirm it. */
  readonly unconfirmed: string | null
  readonly ownerRecheckRequired: boolean
}

export function declarationWriteMessage(receipt: DeclarationReceipt, text: string): string {
  const disk = receipt.unconfirmed === null ? '' : ` 디스크 반영은 확인하지 못했습니다. ${receipt.unconfirmed}`
  const owner = receipt.ownerRecheckRequired ? ' 현재 파일과 소유자 기록을 다시 확인하세요.' : ''
  return text + disk + owner
}

export function decodeDeclarationDocument(raw: unknown, context: string): DeclarationDocument {
  const record = expectWireRecord(raw, context)
  const validation = expectRequiredRecordField(record, 'validation', context)
  return {
    fileName: expectRequiredStringField(record, 'file_name', context),
    sourcePath: expectRequiredStringField(record, 'source_path', context),
    sourceText: expectRequiredStringField(record, 'source_text', context),
    sourceRevision: expectRequiredStringField(record, 'source_revision', context),
    installationId: record.installation_id === undefined ? undefined
      : nullable(record, 'installation_id', context, isString, '문자열'),
    messages: expectStringElements(
      expectRequiredArrayField(validation, 'messages', `${context} validation`), 'messages', `${context} validation`,
    ),
    enabled: nullable(record, 'enabled', context, isBoolean, '불리언'),
    runId: nullable(record, 'run_id', context, isString, '문자열'),
    binding: nullable(record, 'binding', context, isRecord, '객체'),
    webhookPorts: webhookPortsOf(record, context),
  }
}

export function decodeDeclarationReceipt(raw: unknown): DeclarationReceipt {
  const context = `POST ${DECLARATION_PATH}`
  const record = expectWireRecord(raw, context)
  const write = expectRequiredRecordField(record, 'write', context)
  const state = WRITE_STATES.find((known) => known === write.state)
  if (state === undefined) throw new Error(`${context}: write.state ${JSON.stringify(write.state)}은(는) 모르는 값입니다.`)
  const durability = write.durability
  if (durability !== 'durable' && durability !== 'unconfirmed') {
    throw new Error(`${context}: write.durability ${JSON.stringify(durability)}은(는) 모르는 값입니다.`)
  }
  if (write.owner_recheck_required !== undefined && !isBoolean(write.owner_recheck_required)) {
    throw new Error('등록 파일 소유자 확인 여부가 올바르지 않습니다.')
  }
  return {
    document: decodeDeclarationDocument(record.document, `${context} document`),
    ownerRecheckRequired: write.owner_recheck_required === true,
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
