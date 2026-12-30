// The colours and the fonts of a screen for React Native, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { type Code, naming, thousandth, weightName } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, type Typeface } from '../typeface.ts'
import { nameFor, quoted, Said, type Value } from './code.ts'

export interface Theme { readonly ink: (colour: Hex) => Value; readonly face: (type: Type) => string | undefined; readonly code: () => Code; readonly worn: () => readonly Typeface[] }
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): Theme {
  const inks = new Map<string, Hex>(), used = new Map<string, { readonly name: string; readonly face: Typeface }>(), once = naming()
  const ink = (hex: Hex): Value => { const name = nameFor(named.get(hex) ?? ''); if (name === undefined) return hex; inks.set(name, hex); return new Said(`colors.${name}`) }
  const face = (type: Type): string | undefined => {
    const key = faceKey(type), known = used.get(key), one = faces.get(key)
    if (known) return `fonts.${known.name}`
    if (!one) return undefined
    const name = once(`${nameFor(one.family) ?? 'text'}${weightName(one.weight).replace('Regular', '')}`)
    used.set(key, { name, face: one })
    return `fonts.${name}`
  }
  const code = (): Code => [
    '// The colours and the fonts of this design.', "import { Platform, Text, type TextProps, type TextStyle } from 'react-native'", '',
    ...(inks.size ? ['export const colors = {', ...[...inks].toSorted(([a], [b]) => (a < b ? -1 : 1)).map(([name, hex]) => `  ${name}: ${quoted(hex)},`), '} as const', ''] : []),
    '/** `family` is the name of its file. One font draws its letters larger than another at the same size, and higher in the line: `scale` and `lift` bring them to where the design means them. `tall` is how high the font would have a line. */',
    'export interface Face { readonly family: string; readonly scale: number; readonly lift: number; readonly tall: number }',
    'export const fonts = {', ...[...used.values()].map(({ name, face: one }) => `  ${name}: { family: ${quoted(one.postscript)}, scale: ${thousandth(one.scale)}, lift: ${thousandth(one.lift)}, tall: ${thousandth(one.tall)} },`), '} as const satisfies Record<string, Face>',
    '/** For `useFonts` of expo-font, or copy the files to where the app keeps its fonts. */',
    'export const fontFiles = {', ...[...new Map([...used.values()].map(({ face: one }) => [one.postscript, one.file]))].map(([name, file]) => `  ${quoted(name)}: require(${quoted(`../fonts/${file}`)}),`), '}', '',
    '/** Words in a font of the design, each line so high. */',
    'export const set = ({ family, scale, lift, tall }: Face, size: number, line: number): TextStyle => {',
    '  // iOS has the letters in the middle of a line only where that is as high as the font would have it. In a lower one they stand on its end.',
    "  const risen = Platform.OS === 'ios' ? Math.max(0, tall * size - line) / 2 : 0",
    '  return { fontFamily: family, fontSize: size * scale, lineHeight: line, top: risen - lift * size, includeFontPadding: false }',
    '}',
    '/** Some of them that are set in another way. */',
    'export const run = ({ family, scale }: Face, size: number): TextStyle => ({ fontFamily: family, fontSize: size * scale })', '',
    '/** Korean words stay whole at the end of a line. On Android they do from 14 on, where Korean is a language of the phone. */',
    'export const Words = (given: TextProps) => <Text lineBreakStrategyIOS="hangul-word" wordBreak="auto-phrase" {...given} />',
  ]
  return { ink, face, code, worn: () => [...used.values()].map(({ face: one }) => one) }
}
