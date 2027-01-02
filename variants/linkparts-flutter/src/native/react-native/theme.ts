// The colours and the fonts of a screen for React Native, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { type Code, naming } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, type Typeface } from '../typeface.ts'
import { nameFor, quoted, Said, type Value } from './code.ts'

/** An app asks for a font by the name of its file. */
const nameOf = ({ file }: Typeface): string => file.replace(/\.\w+$/, '')

/** About that high the systems have a line, for letters of one px. */
const SYSTEM = 1.2

export interface Theme {
  readonly ink: (colour: Hex) => Value
  readonly face: (type: Type) => string | undefined
  /** How high its font has a line by itself. */
  readonly tall: (type: Type) => number
  /** `uses` are the helpers that the styles call. */
  readonly code: (uses: readonly string[]) => Code
  readonly worn: () => readonly Typeface[]
}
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
  const tall = (type: Type): number => { const one = faces.get(faceKey(type)); return (one ? one.above + one.below : SYSTEM) * type.size }
  const code = (uses: readonly string[]): Code => {
    const has = (word: string) => uses.includes(word), native = [...(has('lowered') ? ['Platform'] : []), ...(has('Words') ? ['Text', 'type TextProps'] : []), ...(['lowered', 'run', 'set'].some(has) ? ['type TextStyle'] : [])]
    return [
    '// The colours and the fonts of this design.', ...(native.length ? [`import { ${native.join(', ')} } from 'react-native'`] : []), '',
    ...(inks.size ? ['export const colors = {', ...[...inks].toSorted(([, a], [, b]) => (a < b ? -1 : 1)).map(([hex, name]) => `  ${name}: ${quoted(hex)},`), '} as const', ''] : []),
    '/** Each has the name of its file. */',
    'export const fonts = {', ...[...used.values()].map(({ name, face: one }) => `  ${name}: ${quoted(nameOf(one))},`), '} as const',
    '/** For `useFonts` of expo-font, or copy the files to where the app keeps its fonts. */',
    'export const fontFiles = {', ...[...used.values()].map(({ face: one }) => `  ${quoted(nameOf(one))}: require(${quoted(`../fonts/${one.file}`)}),`), '}',
    ...(has('set') ? ['', '/** Words in a font of the design, each line so high. */', 'export const set = (font: string, size: number, line: number): TextStyle => ({ fontFamily: font, fontSize: size, lineHeight: line, includeFontPadding: false })'] : []),
    ...(has('run') ? ['', '/** Some of them that are set in another way. */', 'export const run = (font: string, size: number): TextStyle => ({ fontFamily: font, fontSize: size })'] : []),
    ...(has('share') ? ['', '/** How much of all there is something has, and no more than that. */', 'export const share = (done: number, all: number): `${number}%` => `${Math.min(Math.max(done / all, 0), 1) * 100}%`'] : []),
    ...(has('lowered') ? [
      '', '/**', ' * For lines that are lower than their letters, by so much. A phone cuts off what stands out of the view, so there is room above', ' * and below, which the margins take back. iOS has the letters too high in such a line, so there they go down by half of it.', ' */',
      "export const lowered = (over: number): TextStyle => ({ paddingVertical: Math.ceil(over), marginVertical: -Math.ceil(over), ...(Platform.OS === 'ios' ? { top: over / 2 } : {}) })",
    ] : []),
    ...(has('Words') ? [
      '', '// Korean words stay whole at the end of a line. On Android they do from React Native 0.89 and Android 14 on, where Korean is the language of the phone. Before that nothing has the name `wordBreak`.',
      "const whole: object = { lineBreakStrategyIOS: 'hangul-word', wordBreak: 'auto-phrase' }",
      'export const Words = (given: TextProps) => <Text {...whole} {...given} />',
    ] : []),
    ]
  }
  return { ink, face, tall, code, worn: () => [...used.values()].map(({ face: one }) => one) }
}
