// The browser reports a rendered colour, without the name that produced
// it. Only an exact, unambiguous value can supply a name to app code.
import { type Hex, toHex } from '../colour.ts'
import type { Values } from '../values.ts'

export function colourNames(values: Values, dark: boolean): ReadonlyMap<Hex, string> {
  const seen = new Set<Hex>(), named = new Map<Hex, string>()
  for (const [name, value] of values) {
    const shown = dark ? value.dark ?? value.light : value.light
    if (shown.kind !== 'colour') continue
    const hex = toHex(shown.colour) as Hex
    // Opaque values may reach the writers with or without an alpha byte.
    const rgba = hex.length === 7 ? `${hex}ff` as const : hex
    const keys = rgba.endsWith('ff') ? [rgba, rgba.slice(0, 7) as Hex] : [rgba]
    for (const key of keys) {
      if (seen.has(key)) named.delete(key)
      else { seen.add(key); named.set(key, name) }
    }
  }
  return named
}
