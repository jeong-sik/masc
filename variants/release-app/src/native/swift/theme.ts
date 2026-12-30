// The colours and the fonts of a screen, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { block, call, type Code, naming, thousandth, weightName } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, type Typeface } from '../typeface.ts'
import { nameFor, quoted } from './code.ts'
import type { Ink } from './looks.ts'

/** What SwiftUI calls the weights that others call Thin and Bold. */
const OWN: Readonly<Record<string, string>> = { Thin: 'thin', ExtraLight: 'ultraLight', Light: 'light', Regular: 'regular', Medium: 'medium', SemiBold: 'semibold', Bold: 'bold', ExtraBold: 'heavy', Black: 'black' }
const literal = (hex: Hex): string => { const share = hex.length > 7 ? parseInt(hex.slice(7), 16) / 255 : 1; return !share ? 'Color.clear' : `Color(0x${hex.slice(1, 7).toUpperCase()}${share < 1 ? `, opacity: ${Math.round(share * 1000) / 1000}` : ''})` }

export interface Theme { readonly ink: Ink; readonly face: (type: Type) => string; readonly code: () => Code; readonly worn: () => readonly Typeface[] }
/** `named` are the colours that the design has a name for. */
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): Theme {
  const inks = new Map<Hex, string>(), inkOnce = naming(), used = new Map<string, { readonly name: string; readonly face: Typeface }>(), faceOnce = naming()
  const ink: Ink = hex => {
    const wanted = nameFor(named.get(hex) ?? '')
    if (wanted === undefined) return literal(hex)
    if (!inks.has(hex)) inks.set(hex, inkOnce(wanted))
    return `Colors.${inks.get(hex)}`
  }
  const face = (type: Type): string => {
    const one = faces.get(faceKey(type)), known = one && used.get(one.postscript)
    if (known) return `Faces.${known.name}`
    if (!one) return `Face.system(.${OWN[weightName(type.weight)]})`
    const name = faceOnce(`${nameFor(one.family) ?? 'text'}${one.style.replace('Regular', '')}`)
    used.set(one.postscript, { name, face: one })
    return `Faces.${name}`
  }
  const code = (): Code => [
    '// The colours and the fonts of this design.', ...(used.size ? ['import CoreText'] : []), 'import SwiftUI', '',
    ...(inks.size ? [...block('enum Colors', [...inks].toSorted(([, a], [, b]) => (a < b ? -1 : 1)).map(([hex, name]) => `static let ${name} = ${literal(hex)}`)), ''] : []),
    ...(used.size ? [...block('enum Faces', [
      ...[...used.values()].map(({ name, face: one }) => `static let ${name} = ${call('Face', [quoted(one.postscript), `scale: ${thousandth(one.scale)}`, one.middle !== undefined && `middle: ${thousandth(one.middle)}`])}`), '',
      '/// Takes the files of the fonts into the app, once.',
      'static func load() { files }',
      ...block('private static let files: Void =', block(`for file in [${[...new Set([...used.values()].map(({ face: one }) => quoted(one.file)))].join(', ')}]`, ['if let url = Bundle.design.url(forResource: file, withExtension: nil) { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }']), '}()'),
    ]), ''] : []),
    '/// Where the fonts, the drawings and the pictures lie. Outside of a package that is `Bundle.main`.',
    'extension Bundle { static let design = Bundle.module }',
  ]
  return { ink, face, code, worn: () => [...used.values()].map(({ face: one }) => one) }
}
