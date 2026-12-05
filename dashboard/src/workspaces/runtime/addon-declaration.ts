/**
 * Runtime → Add-ons: one declaration file as the server reads and writes it
 * (`GET` and `POST /api/v1/lane-addons/declaration`, `Lane_addon_declaration`).
 *
 * The server validates every candidate text and refuses one that does not
 * load, so nothing here decides whether a declaration is valid.
 */

import { err, ok, type Result } from '../../lib/result'
import {
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
} from '../../lib/wire-decode'

export interface DeclarationDocument {
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceText: string
  /** SHA-256 of the text; a save names the revision it was edited from. */
  readonly sourceRevision: string
  /** What the server's validation says of this text; empty when the declaration loads. */
  readonly messages: readonly string[]
}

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

/** A line that starts a table or an array of tables; top-level keys end there. */
const TABLE_HEADER = /^\s*\[/
/** The one form of the key this edits: a bare key with a boolean, and an optional comment. */
const ENABLED_LINE = /^(\s*enabled\s*=\s*)(?:true|false)(\s*(?:#.*)?)$/
/** Any assignment to the key, bare or quoted, whatever its value. */
const ANY_ENABLED_LINE = /^\s*(?:enabled|"enabled"|'enabled')\s*=/

/**
 * The declaration text with its top-level `enabled` set. The text is edited
 * in place, so comments and order stay. A text this cannot read with
 * certainty is refused, and the operator edits it by hand.
 *
 * A missing key means enabled (`Lane_addon_config`), so turning such a text
 * on changes nothing and turning it off adds the key on the first line,
 * before any table.
 */
export function withEnabled(sourceText: string, enabled: boolean): Result<string, string> {
  const lines = sourceText.split('\n')
  const firstTable = lines.findIndex((line) => TABLE_HEADER.test(line))
  const topLevel = firstTable < 0 ? lines : lines.slice(0, firstTable)
  if (topLevel.some((line) => line.includes('"""') || line.includes("'''"))) {
    return err('a multi-line string stands before the first table')
  }
  const assigned = topLevel.flatMap((line, index) => ANY_ENABLED_LINE.test(line.replace(/\r$/, '')) ? [index] : [])
  if (assigned.length > 1) return err('enabled is set more than once')
  const [index] = assigned
  if (index === undefined) {
    return ok(enabled ? sourceText : `enabled = false\n${sourceText}`)
  }
  const line = lines[index] ?? ''
  const carriageReturn = line.endsWith('\r') ? '\r' : ''
  const match = ENABLED_LINE.exec(carriageReturn === '' ? line : line.slice(0, -1))
  if (match === null) return err('enabled is written in a form this does not edit')
  const edited = [...lines]
  edited[index] = `${match[1]}${enabled ? 'true' : 'false'}${match[2]}${carriageReturn}`
  return ok(edited.join('\n'))
}
