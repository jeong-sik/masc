import { parseUniqueJson } from './json-unique'
import { parsePalette, samePalette, type LocalPalette } from './palette-format'
import { err, ok, type Result } from './result'

// Each ID has its own key. Saving a preference or installing another file
// never rewrites this file, including a file this version cannot decode.
const PREFIX = 'masc:palette:v1:'

interface UnreadablePalette {
  readonly id: string
  readonly original: string
}

export type PaletteFile = LocalPalette | UnreadablePalette
export type PaletteStorageError = 'duplicate' | 'changed' | 'storage'

export interface PaletteLibrary {
  readonly palettes: readonly LocalPalette[]
  readonly unreadable: readonly UnreadablePalette[]
}

export const isPaletteFile = (key: string): boolean => key.startsWith(PREFIX)

function decode(id: string, original: string): PaletteFile {
  let data: unknown
  try {
    data = parseUniqueJson(original)
  } catch {
    return { id, original }
  }
  const parsed = parsePalette(data)
  return parsed.ok && parsed.value.id === id ? parsed.value : { id, original }
}

export function samePaletteFile(a: PaletteFile, b: PaletteFile): boolean {
  if ('original' in a) return 'original' in b && a.id === b.id && a.original === b.original
  return !('original' in b) && samePalette(a, b)
}

export function readPaletteLibrary(): Result<PaletteLibrary, 'storage'> {
  try {
    const store = window.localStorage
    const palettes: LocalPalette[] = []
    const unreadable: UnreadablePalette[] = []
    for (let i = 0; i < store.length; i++) {
      const key = store.key(i)
      if (key === null || !isPaletteFile(key)) continue
      const raw = store.getItem(key)
      if (raw === null) continue
      const file = decode(key.slice(PREFIX.length), raw)
      if ('original' in file) unreadable.push(file)
      else palettes.push(file)
    }
    palettes.sort((a, b) => a.id.localeCompare(b.id))
    unreadable.sort((a, b) => a.id.localeCompare(b.id))
    return ok({ palettes, unreadable })
  } catch {
    return err('storage')
  }
}

export function savePaletteFile(file: LocalPalette): Result<void, PaletteStorageError> {
  try {
    const store = window.localStorage
    const key = PREFIX + file.id
    if (store.getItem(key) !== null) return err('duplicate')
    store.setItem(key, JSON.stringify(file))
    return ok(undefined)
  } catch {
    return err('storage')
  }
}

export function deletePaletteFile(file: PaletteFile): Result<void, PaletteStorageError> {
  try {
    const store = window.localStorage
    const key = PREFIX + file.id
    const raw = store.getItem(key)
    // Another tab might have replaced this ID after the confirmation opened.
    if (raw === null || !samePaletteFile(decode(file.id, raw), file)) return err('changed')
    store.removeItem(key)
    return ok(undefined)
  } catch {
    return err('storage')
  }
}
