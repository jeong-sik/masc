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

/** A save or a removal is always made from the same document that supplied the file name. */
export type DeclarationWrite =
  | { readonly mode: 'create'; readonly fileName: string; readonly sourceText: string }
  | { readonly mode: 'save'; readonly from: DeclarationDocument; readonly sourceText: string }
  | { readonly mode: 'remove'; readonly from: DeclarationDocument }

export function declarationRequest(change: DeclarationWrite) {
  if (change.mode === 'create') {
    return { mode: change.mode, file_name: change.fileName, source_text: change.sourceText }
  }
  const target = { file_name: change.from.fileName, expected_source_revision: change.from.sourceRevision }
  return change.mode === 'remove'
    ? { mode: change.mode, ...target }
    : { mode: change.mode, ...target, source_text: change.sourceText }
}

type DeclarationState = 'created' | 'saved' | 'unchanged' | 'removed'

export type DeclarationReceipt =
  | { readonly kind: 'confirmed'; readonly document: DeclarationDocument; readonly state: DeclarationState }
  | { readonly kind: 'recheck'; readonly message: string }

export function decodeDeclarationDocument(raw: unknown, context: string, expectedPath?: string): DeclarationDocument {
  const record = expectWireRecord(raw, context)
  const validation = expectRequiredRecordField(record, 'validation', context)
  const fileName = expectRequiredStringField(record, 'file_name', context)
  const sourcePath = expectRequiredStringField(record, 'source_path', context)
  const sourceRevision = expectRequiredStringField(record, 'source_revision', context)
  if (!fileName.endsWith('.toml') || fileName.includes('\\') || sourcePath.includes('\0')
    || fileName !== sourcePath.slice(sourcePath.lastIndexOf('/') + 1)
    || (expectedPath !== undefined && sourcePath !== expectedPath)) {
    throw new Error('선택한 선언 파일과 응답의 파일 경로가 다릅니다.')
  }
  if (!sourceRevision.trim()) throw new Error('선언 파일의 버전을 확인할 수 없습니다.')
  const messages = expectStringElements(
    expectRequiredArrayField(validation, 'messages', `${context} validation`), 'messages', `${context} validation`,
  )
  if (validation.valid !== undefined && validation.valid !== (messages.length === 0)) {
    throw new Error('선언 검증 결과와 오류 목록이 서로 다릅니다.')
  }
  return {
    fileName, sourcePath, sourceRevision, messages,
    sourceText: expectRequiredStringField(record, 'source_text', context),
    installationId: record.installation_id === undefined ? undefined
      : nullable(record, 'installation_id', context, isString, '문자열'),
    enabled: nullable(record, 'enabled', context, isBoolean, '불리언'),
    runId: nullable(record, 'run_id', context, isString, '문자열'),
    binding: nullable(record, 'binding', context, isRecord, '객체'),
    webhookPorts: webhookPortsOf(record, context),
  }
}

function expectedState(change: DeclarationWrite): DeclarationState {
  switch (change.mode) {
    case 'create': return 'created'
    case 'remove': return 'removed'
    case 'save': return change.sourceText === change.from.sourceText ? 'unchanged' : 'saved'
  }
}

export function decodeDeclarationReceipt(raw: unknown, change: DeclarationWrite): DeclarationReceipt {
  const context = `POST ${DECLARATION_PATH}`
  const record = expectWireRecord(raw, context)
  const write = expectRequiredRecordField(record, 'write', context)
  const state = expectedState(change)
  if (write.state !== state || record.application !== 'pending_reconciliation' || 'error' in record) {
    throw new Error('선언 변경 요청과 서버의 처리 결과가 다릅니다.')
  }
  if (write.owner_recheck_required !== undefined && !isBoolean(write.owner_recheck_required)) {
    throw new Error('등록 파일 소유자 확인 여부가 올바르지 않습니다.')
  }
  const owner = write.owner_recheck_required === true
  const { durability, detail } = write
  if (durability !== 'durable' && durability !== 'unconfirmed') {
    throw new Error('선언 변경의 디스크 반영 여부를 확인할 수 없습니다.')
  }
  // A restricted caller receives neither the file nor the private filesystem error.
  if (record.document === null && owner && detail === null) {
    return { kind: 'recheck', message: '서버가 선언 변경을 처리했지만 소유자를 확인하지 못했습니다. 현재 파일과 소유자 기록을 다시 확인하세요.' }
  }
  if (durability === 'durable' ? detail != null : typeof detail !== 'string' || !detail.trim()) {
    throw new Error('선언 변경의 디스크 반영 결과와 설명이 서로 다릅니다.')
  }
  const document = decodeDeclarationDocument(record.document, `${context} document`,
    change.mode === 'create' ? undefined : change.from.sourcePath)
  const fileName = change.mode === 'create' ? change.fileName : change.from.fileName
  const sourceText = change.mode === 'remove' ? change.from.sourceText : change.sourceText
  if (document.fileName !== fileName || document.sourceText !== sourceText) {
    throw new Error('처리한 선언 파일이나 본문이 요청과 다릅니다.')
  }
  // Revisions are issued by the server. Only a changed file can acquire a new one.
  if (change.mode !== 'create' && (state === 'saved') !== (document.sourceRevision !== change.from.sourceRevision)) {
    throw new Error('처리한 선언 파일의 버전이 요청과 맞지 않습니다.')
  }
  if (change.mode !== 'remove' && document.messages.length !== 0) {
    throw new Error('검증을 통과하지 못한 선언에 저장 응답이 왔습니다.')
  }
  if (owner || durability === 'unconfirmed') {
    const disk = durability === 'unconfirmed' ? ` 디스크 반영을 확인하지 못했습니다. ${detail}` : ''
    const check = owner ? ' 현재 파일과 소유자 기록을 다시 확인하세요.' : ' 현재 파일을 다시 확인하세요.'
    return { kind: 'recheck', message: `서버가 ${fileName} 변경을 처리했습니다.${disk}${check}` }
  }
  return { kind: 'confirmed', document, state }
}

/**
 * The `enabled` a module's switch goes by. Where the file is ahead of what the server last read, it goes by the
 * server loader's reading of the file. Where the server has read this very file the list stands, and likewise
 * where the loader refused the file (`file.enabled === null`).
 */
export function enabledToGoBy(file: DeclarationDocument | null, listedRevision: string | null, listedEnabled: boolean): boolean {
  return file === null || file.sourceRevision === listedRevision || file.enabled === null ? listedEnabled : file.enabled
}
