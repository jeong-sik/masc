import { isJsonRecord } from '../../lib/wire-decode'

/**
 * A tool payload that names a file and carries some of its text: a Read
 * result, a Write input, an Edit input. Same rule as the TUI's
 * `Source_payload` (lib/masc_tui/ui/source_payload.ml): the decision reads
 * the payload's own fields, never the tool's name.
 */
export type SourcePayload =
  | {
      readonly kind: 'file_text'
      readonly path: string
      /** 1-based line the text starts at, when the payload says so (a Read result's `offset`). */
      readonly firstLine: number | null
      readonly text: string
    }
  | {
      readonly kind: 'file_edit'
      readonly path: string
      readonly oldText: string
      readonly newText: string
    }

export interface DecodedSourcePayload {
  readonly source: SourcePayload
  /** The payload's other fields, in their order. */
  readonly rest: readonly (readonly [string, unknown])[]
}

function stringField(record: Record<string, unknown>, key: string): string | null {
  const value = record[key]
  return typeof value === 'string' ? value : null
}

function lineField(record: Record<string, unknown>, key: string): number | null {
  const value = record[key]
  return typeof value === 'number' && Number.isInteger(value) && value >= 1 ? value : null
}

function without(record: Record<string, unknown>, keys: readonly string[]): readonly (readonly [string, unknown])[] {
  return Object.entries(record).filter(([key]) => !keys.includes(key))
}

function parseJson(raw: string): unknown {
  const trimmed = raw.trim()
  if (!trimmed.startsWith('{')) return null
  try {
    return JSON.parse(trimmed) as unknown
  } catch {
    return null
  }
}

/**
 * Read, Write and Edit name their file `file_path`; a Read result and the
 * tool_*_file tools name it `path`.
 */
export function decodeSourcePayload(raw: string): DecodedSourcePayload | null {
  const value = parseJson(raw)
  if (!isJsonRecord(value)) return null
  const path = stringField(value, 'file_path') ?? stringField(value, 'path')
  if (path === null) return null
  const oldText = stringField(value, 'old_string')
  const newText = stringField(value, 'new_string')
  if (oldText !== null && newText !== null) {
    return {
      source: { kind: 'file_edit', path, oldText, newText },
      rest: without(value, ['old_string', 'new_string']),
    }
  }
  const text = stringField(value, 'content')
  // An empty content has no rows to show; the payload keeps its content field.
  if (text === null || text === '') return null
  return {
    source: { kind: 'file_text', path, firstLine: lineField(value, 'offset'), text },
    rest: without(value, ['content']),
  }
}

/**
 * The extensions the TUI's `Code_lexer.language_of_path` names a language
 * for. Each is also a tag `parseCodeLanguageTag` reads, so the extension is
 * the language tag.
 */
export const PATH_LANGUAGE_EXTENSIONS: ReadonlySet<string> = new Set([
  'ml', 'mli',
  'sh', 'bash', 'zsh',
  'json',
  'yaml', 'yml',
  'toml',
  'sql',
  'py',
  'css',
  'md', 'markdown',
  'patch', 'diff',
  'ts', 'tsx', 'js', 'jsx', 'mjs', 'cjs',
  'c', 'h', 'cpp', 'cc', 'hpp',
  'go', 'rs', 'java', 'kt', 'swift', 'scala', 'php', 'dart',
])

/** The language tag for a file path, or `null` when no language owns its extension. */
export function languageTagOfPath(path: string): string | null {
  const base = path.slice(path.lastIndexOf('/') + 1)
  const dot = base.lastIndexOf('.')
  if (dot < 0) return null
  const extension = base.slice(dot + 1).toLowerCase()
  return PATH_LANGUAGE_EXTENSIONS.has(extension) ? extension : null
}

/**
 * A file's text as the rows it shows: CRLF read as LF, and the final
 * newline ending the last line instead of opening another.
 */
export function sourceBody(text: string): string {
  const normalized = text.replace(/\r\n/g, '\n')
  return normalized.endsWith('\n') ? normalized.slice(0, -1) : normalized
}

/**
 * An edit's text as the rows it shows: CRLF read as LF. It is a piece of a
 * file, so a newline at its end is part of the change and stays an empty row.
 */
export function editBody(text: string): string {
  return text.replace(/\r\n/g, '\n')
}

export function sourceLines(body: string): readonly string[] {
  return body === '' ? [] : body.split('\n')
}
