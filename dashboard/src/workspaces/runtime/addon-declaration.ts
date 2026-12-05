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

/** What a declaration card saved, and the file revision the list showed when it did. */
export interface DeclarationWrite {
  readonly enabled: boolean
  readonly listedRevision: string
}

/** By module id. */
export type DeclarationWrites = ReadonlyMap<string, DeclarationWrite>

/**
 * The writes the server has not read past. A write is over once the list shows another file revision than it showed
 * at the write: the server then read the written file, or a later one by someone else. The same map is returned
 * when every write is still pending.
 */
export function pendingWrites(writes: DeclarationWrites, listed: ReadonlyMap<string, string | null>): DeclarationWrites {
  const pending = [...writes].filter(([moduleId, write]) => listed.get(moduleId) === write.listedRevision)
  return pending.length === writes.size ? writes : new Map(pending)
}

/** A line that starts a table or an array of tables, when no value is open; top-level keys end there. */
const TABLE_HEADER = /^\s*\[/
/** The one form of the key this edits: a bare key with a boolean, and an optional comment. */
const ENABLED_LINE = /^(\s*enabled\s*=\s*)(true|false)(\s*(?:#.*)?)$/
/** Any assignment to the key, bare or quoted, whatever its value. */
const ANY_ENABLED_LINE = /^\s*(?:enabled|"enabled"|'enabled')\s*=/
const BYTE_ORDER_MARK = '\uFEFF'

/** How many brackets a line leaves open, outside its strings and its comment. Multi-line strings are refused before this is asked. */
function bracketsLeftOpen(line: string): number {
  let open = 0
  let quote: '"' | "'" | null = null
  for (let at = 0; at < line.length; at += 1) {
    const char = line[at]
    if (quote !== null) {
      // Only a basic string has escapes.
      if (quote === '"' && char === '\\') at += 1
      else if (char === quote) quote = null
    } else if (char === '"' || char === "'") quote = char
    else if (char === '#') break
    else if (char === '[' || char === '{') open += 1
    else if (char === ']' || char === '}') open -= 1
  }
  return open
}

/**
 * Where the text sets its top-level `enabled`, or null when it does not. Lines of an array that is still open
 * are part of that value: one of them may start with `[` without being a table, or hold the word without setting it.
 */
function topLevelEnabled(sourceText: string): Result<{ readonly lines: readonly string[]; readonly index: number | null }, string> {
  const lines = sourceText.split('\n')
  const assigned: number[] = []
  let open = 0
  for (const [index, line] of lines.entries()) {
    if (open === 0 && TABLE_HEADER.test(line)) break
    if (line.includes('"""') || line.includes("'''")) return err('a multi-line string stands before the first table')
    if (open === 0 && ANY_ENABLED_LINE.test(line)) assigned.push(index)
    open += bracketsLeftOpen(line)
  }
  if (assigned.length > 1) return err('enabled is set more than once')
  return ok({ lines, index: assigned[0] ?? null })
}

const withoutCarriageReturn = (line: string): string => (line.endsWith('\r') ? line.slice(0, -1) : line)
const UNEDITABLE_FORM = 'enabled is written in a form this does not edit'

/** What the text says of its top-level `enabled`. A missing key means enabled (`Lane_addon_config`). */
export function enabledOf(sourceText: string): Result<boolean, string> {
  const found = topLevelEnabled(sourceText)
  if (!found.ok) return found
  const { lines, index } = found.value
  if (index === null) return ok(true)
  const match = ENABLED_LINE.exec(withoutCarriageReturn(lines[index] ?? ''))
  return match === null ? err(UNEDITABLE_FORM) : ok(match[2] === 'true')
}

/**
 * The declaration text with its top-level `enabled` set. The text is edited
 * in place, so comments and order stay. A text this cannot read with
 * certainty is refused, and the operator edits it by hand.
 *
 * Turning on a text that does not set the key changes nothing; turning it off
 * adds the key on the first line, before any table.
 */
export function withEnabled(sourceText: string, enabled: boolean): Result<string, string> {
  const found = topLevelEnabled(sourceText)
  if (!found.ok) return found
  const { lines, index } = found.value
  if (index === null) {
    if (enabled) return ok(sourceText)
    // A byte-order mark stays the first character of the file.
    const mark = sourceText.startsWith(BYTE_ORDER_MARK) ? BYTE_ORDER_MARK : ''
    return ok(`${mark}enabled = false\n${sourceText.slice(mark.length)}`)
  }
  const line = lines[index] ?? ''
  const match = ENABLED_LINE.exec(withoutCarriageReturn(line))
  if (match === null) return err(UNEDITABLE_FORM)
  const edited = [...lines]
  edited[index] = `${match[1]}${enabled ? 'true' : 'false'}${match[3]}${line.endsWith('\r') ? '\r' : ''}`
  return ok(edited.join('\n'))
}
