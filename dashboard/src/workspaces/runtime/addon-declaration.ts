/**
 * Runtime → Add-ons: one declaration file as the server reads and writes it
 * (`GET` and `POST /api/v1/lane-addons/declaration`, `Lane_addon_declaration`).
 *
 * The server validates every candidate text and refuses one that does not
 * load, so nothing here decides whether a declaration is valid.
 */

import { err, ok, type Result } from '../../lib/result'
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

/** A line that starts a table or an array of tables, when no value is open; top-level keys end there. */
const TABLE_HEADER = /^\s*\[/
/** The one form of the key this edits: a bare key with a boolean, and an optional comment. */
const ENABLED_LINE = /^(\s*enabled\s*=\s*)(true|false)(\s*(?:#.*)?)$/
/** The one form of `run_id` this edits: a basic or a literal string on its line, and an optional comment. */
const RUN_ID_LINE = /^(\s*run_id\s*=\s*)("(?:[^"\\]|\\.)*"|'[^']*')(\s*(?:#.*)?)$/
/** Any assignment to a top-level key of these two, bare or quoted, whatever its value. */
const ANY_ASSIGNMENT: Readonly<Record<'enabled' | 'run_id', RegExp>> = {
  enabled: /^\s*(?:enabled|"enabled"|'enabled')\s*=/,
  run_id: /^\s*(?:run_id|"run_id"|'run_id')\s*=/,
}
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
 * Where the text sets a top-level key, or null when it does not. Lines of an array that is still open are part of
 * that value: one of them may start with `[` without being a table, or hold the word without setting it.
 */
function topLevelAssignment(
  sourceText: string,
  key: keyof typeof ANY_ASSIGNMENT,
): Result<{ readonly lines: readonly string[]; readonly index: number | null }, string> {
  const lines = sourceText.split('\n')
  const assigned: number[] = []
  let open = 0
  for (const [index, line] of lines.entries()) {
    if (open === 0 && TABLE_HEADER.test(line)) break
    if (line.includes('"""') || line.includes("'''")) return err('a multi-line string stands before the first table')
    if (open === 0 && ANY_ASSIGNMENT[key].test(line)) assigned.push(index)
    open += bracketsLeftOpen(line)
  }
  if (assigned.length > 1) return err(`${key} is set more than once`)
  return ok({ lines, index: assigned[0] ?? null })
}

const withoutCarriageReturn = (line: string): string => (line.endsWith('\r') ? line.slice(0, -1) : line)
const UNEDITABLE_FORM = 'enabled is written in a form this does not edit'

/** What the text says of its top-level `enabled`. A missing key means enabled (`Lane_addon_config`). */
export function enabledOf(sourceText: string): Result<boolean, string> {
  const found = topLevelAssignment(sourceText, 'enabled')
  if (!found.ok) return found
  const { lines, index } = found.value
  if (index === null) return ok(true)
  const match = ENABLED_LINE.exec(withoutCarriageReturn(lines[index] ?? ''))
  return match === null ? err(UNEDITABLE_FORM) : ok(match[2] === 'true')
}

/**
 * The `enabled` a module's switch goes by. Where the file is ahead of what the server last read, it is read from
 * the file. Where the server has read this very file the list is the server's own reading of it, and so is it
 * where the file's `enabled` is in a form this does not read.
 */
export function enabledToGoBy(file: DeclarationDocument | null, listedRevision: string | null, listedEnabled: boolean): boolean {
  if (file === null || file.sourceRevision === listedRevision) return listedEnabled
  const says = enabledOf(file.sourceText)
  return says.ok ? says.value : listedEnabled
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
  const found = topLevelAssignment(sourceText, 'enabled')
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

const RUN_ID_FORM = 'run_id is written in a form this does not edit'
/** A basic string whose escapes TOML and JSON read alike. TOML has neither `\/` nor an escape for a surrogate. */
const SHARED_BASIC_STRING = /^"(?:[^"\\\u007f]|\\[btnfr"\\]|\\u(?![dD][89a-fA-F])[0-9a-fA-F]{4})*"$/
/** Half of a surrogate pair on its own: JSON writes it as an escape TOML refuses. */
const LONE_SURROGATE = /\p{Cs}/u
// A raw control character cannot stand in a TOML basic string.
const CONTROL_CHARACTER = /[\u0000-\u001f\u007f]/

/** The line that sets the top-level `run_id`, in its three parts. A declaration must set it, so a text without one is refused. */
function runIdLine(sourceText: string): Result<{ readonly lines: readonly string[]; readonly index: number; readonly parts: RegExpExecArray }, string> {
  const found = topLevelAssignment(sourceText, 'run_id')
  if (!found.ok) return found
  const { lines, index } = found.value
  if (index === null) return err('run_id is not set')
  const parts = RUN_ID_LINE.exec(withoutCarriageReturn(lines[index] ?? ''))
  return parts === null ? err(RUN_ID_FORM) : ok({ lines, index, parts })
}

/** The run the text names. A string with an escape that TOML and JSON do not both read is not read. */
export function runIdOf(sourceText: string): Result<string, string> {
  const found = runIdLine(sourceText)
  if (!found.ok) return found
  const literal = found.value.parts[2] ?? ''
  if (literal.startsWith("'")) return ok(literal.slice(1, -1))
  if (!SHARED_BASIC_STRING.test(literal)) return err(RUN_ID_FORM)
  try {
    const value: unknown = JSON.parse(literal)
    return typeof value === 'string' ? ok(value) : err(RUN_ID_FORM)
  } catch {
    return err(RUN_ID_FORM)
  }
}

/**
 * The declaration text with its top-level `run_id` set: the module moves to that run, which may be a run of its
 * own. The line is edited in place, so comments and order stay. The server takes any string that is not blank.
 */
export function withRunId(sourceText: string, runId: string): Result<string, string> {
  if (runId.trim() === '') return err('run_id is blank')
  if (CONTROL_CHARACTER.test(runId)) return err('run_id holds a control character')
  if (LONE_SURROGATE.test(runId)) return err('run_id holds half of a surrogate pair')
  const found = runIdLine(sourceText)
  if (!found.ok) return found
  const { lines, index, parts } = found.value
  const edited = [...lines]
  // A JSON string is a TOML basic string once control characters are out: every escape JSON writes is one TOML reads.
  edited[index] = `${parts[1]}${JSON.stringify(runId)}${parts[3]}${(lines[index] ?? '').endsWith('\r') ? '\r' : ''}`
  return ok(edited.join('\n'))
}
