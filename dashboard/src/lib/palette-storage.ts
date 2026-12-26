import { parsePalette, samePalette, type LocalPalette, type PaletteError } from './local-palettes'
import { err, ok, type Result } from './result'

// Each ID has its own key. Saving a preference or installing another file
// never rewrites this file, including a file this version cannot decode.
const PREFIX = 'masc:palette:v1:'

export interface PaletteLibrary {
  readonly palettes: readonly LocalPalette[]
  readonly unreadable: number
}

export const isPaletteFile = (key: string): boolean => key.startsWith(PREFIX)

function decode(raw: string): LocalPalette | null {
  let data: unknown
  try {
    data = JSON.parse(raw)
  } catch {
    return null
  }
  const parsed = parsePalette(data)
  return parsed.ok ? parsed.value : null
}

export function readPaletteLibrary(): Result<PaletteLibrary, 'storage'> {
  try {
    const store = window.localStorage
    const palettes: LocalPalette[] = []
    let unreadable = 0
    for (let i = 0; i < store.length; i++) {
      const key = store.key(i)
      if (key === null || !isPaletteFile(key)) continue
      const raw = store.getItem(key)
      if (raw === null) continue
      const file = decode(raw)
      if (file && key === PREFIX + file.id) palettes.push(file)
      else unreadable++
    }
    palettes.sort((a, b) => a.id.localeCompare(b.id))
    return ok({ palettes, unreadable })
  } catch {
    return err('storage')
  }
}

export function savePaletteFile(file: LocalPalette): Result<void, PaletteError> {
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

export function deletePaletteFile(file: LocalPalette): Result<void, PaletteError> {
  try {
    const store = window.localStorage
    const key = PREFIX + file.id
    const raw = store.getItem(key)
    // Another tab might have replaced this ID after the confirmation opened.
    const current = raw === null ? null : decode(raw)
    if (!current || !samePalette(current, file)) return err('changed')
    store.removeItem(key)
    return ok(undefined)
  } catch {
    return err('storage')
  }
}
