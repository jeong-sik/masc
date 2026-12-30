// The colours and the fonts of a screen for React Native, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { type Code, naming, thousandth } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, type Typeface } from '../typeface.ts'
import { nameFor, quoted, Said, type Value } from './code.ts'

/** An app asks for a font by the name of its file. */
const nameOf = ({ file }: Typeface): string => file.replace(/\.\w+$/, '')

export interface Theme { readonly ink: (colour: Hex) => Value; readonly face: (type: Type) => string | undefined; readonly code: () => Code; readonly worn: () => readonly Typeface[] }
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): Theme {
  const inks = new Map<Hex, string>(), inkOnce = naming(), used = new Map<string, { readonly name: string; readonly face: Typeface }>(), faceOnce = naming()
  const ink = (hex: Hex): Value => {
    const wanted = nameFor(named.get(hex) ?? '')
    if (wanted === undefined) return hex
    if (!inks.has(hex)) inks.set(hex, inkOnce(wanted))
    return new Said(`colors.${inks.get(hex)}`)
  }
  const face = (type: Type): string | undefined => {
    const one = faces.get(faceKey(type)), known = one && used.get(one.file)
    if (known) return `fonts.${known.name}`
    if (!one) return undefined
    const name = faceOnce(`${nameFor(one.family) ?? 'text'}${one.style.replace('Regular', '')}`)
    used.set(one.file, { name, face: one })
    return `fonts.${name}`
  }
  const code = (): Code => [
    '// The colours and the fonts of this design.', "import { Platform, Text, type TextProps, type TextStyle } from 'react-native'", '',
    ...(inks.size ? ['export const colors = {', ...[...inks].toSorted(([, a], [, b]) => (a < b ? -1 : 1)).map(([hex, name]) => `  ${name}: ${quoted(hex)},`), '} as const', ''] : []),
    '/** `family` is the name of its file, and `tall` is how high it has a line by itself, for letters of one px. */',
    'export interface Face { readonly family: string; readonly tall: number }',
    'export const fonts = {', ...[...used.values()].map(({ name, face: one }) => `  ${name}: { family: ${quoted(nameOf(one))}, tall: ${thousandth(one.tall)} },`), '} as const satisfies Record<string, Face>',
    '/** For `useFonts` of expo-font, or copy the files to where the app keeps its fonts. */',
    'export const fontFiles = {', ...[...used.values()].map(({ face: one }) => `  ${quoted(nameOf(one))}: require(${quoted(`../fonts/${one.file}`)}),`), '}', '',
    '/** Words in a font of the design, each line so high. */',
    'export const set = ({ family, tall }: Face, size: number, line: number): TextStyle => {',
    '  // iOS has the letters in the middle of a line only where that is as high as the font would have it. In a lower one they stand too high.',
    "  const risen = Platform.OS === 'ios' ? Math.max(0, tall * size - line) / 2 : 0",
    '  return { fontFamily: family, fontSize: size, lineHeight: line, top: risen, includeFontPadding: false }',
    '}',
    '/** Some of them that are set in another way. */',
    'export const run = ({ family }: Face, size: number): TextStyle => ({ fontFamily: family, fontSize: size })', '',
    '// Korean words stay whole at the end of a line. On Android they do from React Native 0.89 and Android 14 on, where Korean is the language of the phone. Before that nothing has the name `wordBreak`.',
    "const whole: object = { lineBreakStrategyIOS: 'hangul-word', wordBreak: 'auto-phrase' }",
    'export const Words = (given: TextProps) => <Text {...whole} {...given} />',
  ]
  return { ink, face, code, worn: () => [...used.values()].map(({ face: one }) => one) }
}
