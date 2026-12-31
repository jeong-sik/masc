/**
 * Bounded Most-Recently-Used (MRU) storage for the `⌘K` Command Palette.
 *
 * - Stores at most `CMDK_MRU_MAX_STORED` (10) command IDs in `localStorage` under
 *   `masc.cmdk.mru.v1` as a strictly validated JSON string array.
 * - Corrupt or unavailable storage silently yields an empty list (never throws).
 * - Resolution filters against the current session's live + static command catalog,
 *   dropping missing or `locked` entries so RBAC/role downgrades never expose
 *   restricted items.
 */

export const CMDK_MRU_STORAGE_KEY = 'masc.cmdk.mru.v1'
export const CMDK_MRU_MAX_STORED = 10
export const CMDK_MRU_MAX_SHOWN = 5

const EPHEMERAL_COMMAND_IDS: ReadonlySet<string> = new Set(['setting:search'])
const EPHEMERAL_COMMAND_PREFIXES: readonly string[] = ['file:', 'memo:', 'board-comment:']

function isEphemeralCommandId(id: string): boolean {
  if (EPHEMERAL_COMMAND_IDS.has(id)) return true
  return EPHEMERAL_COMMAND_PREFIXES.some((prefix) => id.startsWith(prefix))
}

type ReadableStorage = Pick<Storage, 'getItem'>
type WritableStorage = Pick<Storage, 'getItem' | 'setItem'>

function defaultStorage(): Storage | null {
  try {
    return typeof localStorage === 'undefined' ? null : localStorage
  } catch {
    return null
  }
}

/** Pure: strictly parse a JSON string array into deduplicated non-empty IDs (max 10). */
export function parsePaletteMruIds(raw: string | null): readonly string[] {
  if (raw === null || raw === '') return []
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return []
  }
  if (!Array.isArray(parsed) || !parsed.every((entry): entry is string => typeof entry === 'string')) {
    return []
  }
  const seen = new Set<string>()
  const out: string[] = []
  for (const id of parsed) {
    const trimmed = id.trim()
    if (trimmed === '' || isEphemeralCommandId(trimmed) || seen.has(trimmed)) continue
    seen.add(trimmed)
    out.push(trimmed)
    if (out.length >= CMDK_MRU_MAX_STORED) break
  }
  return out
}

export function readPaletteMru(storage: ReadableStorage | null = defaultStorage()): readonly string[] {
  if (!storage) return []
  try {
    return parsePaletteMruIds(storage.getItem(CMDK_MRU_STORAGE_KEY))
  } catch {
    return []
  }
}

export function recordPaletteMru(
  id: string,
  storage: WritableStorage | null = defaultStorage(),
): readonly string[] {
  const trimmed = id.trim()
  if (trimmed === '' || isEphemeralCommandId(trimmed)) {
    return readPaletteMru(storage)
  }
  const prev = readPaletteMru(storage)
  const next = [trimmed, ...prev.filter((item) => item !== trimmed)].slice(0, CMDK_MRU_MAX_STORED)
  if (storage) {
    try {
      storage.setItem(CMDK_MRU_STORAGE_KEY, JSON.stringify(next))
    } catch {
      // Storage quota or private-mode restriction: keep in-memory return value only.
    }
  }
  return next
}

/**
 * Pure: map stored MRU IDs onto currently available, unlocked commands for the
 * active session, capped at `maxShown` (default 5).
 */
export function resolveMruCommands<T extends { readonly id: string; readonly locked?: boolean }>(
  mruIds: readonly string[],
  commands: readonly T[],
  maxShown = CMDK_MRU_MAX_SHOWN,
): readonly T[] {
  if (mruIds.length === 0 || commands.length === 0 || maxShown <= 0) return []
  const byId = new Map<string, T>()
  for (const cmd of commands) {
    if (!byId.has(cmd.id)) byId.set(cmd.id, cmd)
  }
  const out: T[] = []
  for (const id of mruIds) {
    const cmd = byId.get(id)
    if (!cmd || cmd.locked) continue
    out.push(cmd)
    if (out.length >= maxShown) break
  }
  return out
}
