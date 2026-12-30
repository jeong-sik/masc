// The colours and the fonts of a screen, under names that its code uses.
import type { Hex } from '../../colour.ts'
import type { Type } from '../screen.ts'
import { faceKey, type Typeface } from '../typeface.ts'
import { block, call, type Code, nameFor, naming, quoted } from './code.ts'
import type { Ink } from './looks.ts'

const WEIGHTS: readonly (readonly [number, string, string])[] = [[100, 'thin', 'Thin'], [200, 'ultraLight', 'ExtraLight'], [300, 'light', 'Light'], [400, 'regular', ''], [500, 'medium', 'Medium'], [600, 'semibold', 'SemiBold'], [700, 'bold', 'Bold'], [800, 'heavy', 'ExtraBold'], [900, 'black', 'Black']]
const thousandth = (n: number) => String(Math.round(n * 1000) / 1000)
const nearest = (weight: number) => WEIGHTS.toSorted(([a], [b]) => Math.abs(a - weight) - Math.abs(b - weight))[0]!

/** `named` are the colours that the design has a name for. */
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): { readonly ink: Ink; readonly face: (type: Type) => string; readonly code: () => Code; readonly files: () => ReadonlyMap<string, Buffer> } {
  const inks = new Map<string, Hex>(), used = new Map<string, { readonly name: string; readonly face: Typeface }>(), once = naming()
  const literal = (hex: Hex): string => { const share = hex.length > 7 ? parseInt(hex.slice(7), 16) / 255 : 1; return !share ? 'Color.clear' : `Color(0x${hex.slice(1, 7).toUpperCase()}${share < 1 ? `, opacity: ${Math.round(share * 1000) / 1000}` : ''})` }
  const ink: Ink = hex => {
    const name = nameFor(named.get(hex) ?? '')
    if (name === undefined) return literal(hex)
    inks.set(name, hex)
    return `Color.${name}`
  }
  const face = (type: Type): string => {
    const key = faceKey(type), known = used.get(key), one = faces.get(key)
    if (known) return `Faces.${known.name}`
    if (!one) return `Face.system(.${nearest(type.weight)[1]})`
    const name = once(`${nameFor(one.family) ?? 'text'}${nearest(one.weight)[2]}`)
    used.set(key, { name, face: one })
    return `Faces.${name}`
  }
  const code = (): Code => [
    '// The colours and the fonts of this design.', 'import CoreText', 'import SwiftUI', '',
    ...(inks.size ? [...block('extension Color', [...inks].toSorted(([a], [b]) => (a < b ? -1 : 1)).map(([name, hex]) => `static let ${name} = ${literal(hex)}`)), ''] : []),
    ...block('enum Faces', [
      ...[...used.values()].map(({ name, face: one }) => `static let ${name} = ${call('Face', [quoted(one.postscript), `scale: ${thousandth(one.scale)}`, `middle: ${thousandth(one.middle)}`])}`), '',
      '/// Call it once as the app starts, or name the files in Info.plist under UIAppFonts.',
      ...block('static func load()', block(`for file in [${[...new Set([...used.values()].map(({ face: one }) => quoted(one.file)))].join(', ')}]`, ['if let url = Bundle.design.url(forResource: file, withExtension: nil) { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }'])),
    ]), '',
    '/// Where the fonts, the drawings and the pictures lie. In a package it is `Bundle.module`.',
    'extension Bundle { static let design = Bundle.main }',
  ]
  return { ink, face, code, files: () => new Map([...used.values()].map(({ face: one }) => [one.file, one.font.bytes])) }
}
