// A screen as the files of a React Native app: its views, its components, its
// colours and fonts, and the drawings that it shows. The fonts themselves are
// in the folder that all platforms share.
import type { Loss } from '../../loss.ts'
import { type Code, indented, typeFor } from '../code.ts'
import { drawingsBy } from '../drawings.ts'
import { type Component, type Node, nodesOf } from '../screen.ts'
import { isHeldWritten, isWritten } from '../seen.ts'
import { isDark, type Miss } from '../styles.ts'
import type { Given, Made } from '../writer.ts'
import { CHOICES } from './choice.ts'
import { element, nameFor, quoted, returned, valued } from './code.ts'
import { functionsOf } from './component.ts'
import { FOLDS } from './folds.ts'
import type { Shown } from './layers.ts'
import type { Sheet } from './sheet.ts'
import { theming } from './theme.ts'
import { TICKS } from './tick.ts'
import { TILES } from './tiles.ts'
import { type Names, writeScreen } from './view.ts'

const written = (code: Code) => `${code.join('\n')}\n`
/** What a file can take from theme.tsx, and how it is seen there. */
const THEMED = [['colors', /(?:: |=\{)colors\./], ['fonts', /\(fonts\./], ['lowered', /\.\.\.lowered\(/], ['run', /\.\.\.run\(/], ['set', /\.\.\.set\(/], ['share', /: share\(/], ['Words', /<Words\b/]] as const
const themedIn = (code: Code): readonly string[] => THEMED.filter(([, says]) => code.some(line => says.test(line))).map(([word]) => word)
/** The filters of an SVG that react-native-svg knows by name, and draws nothing of. */
const UNDRAWN = /<(fe(?:ComponentTransfer|ConvolveMatrix|DiffuseLighting|DisplacementMap|Image|Morphology|SpecularLighting|Tile|Turbulence))\b/
/** What a view can use that is in a file of the design. */
const OURS: ReadonlyMap<string, string> = new Map([['Choice', './choice'], ['Folds', './folds'], ['Tick', './tick'], ['Tiles', './tiles']])
/** Styles that the file of every page has. */
const SHARED = ['screen', 'canvas', 'below', 'clock', 'held'] as const

export function reactNativeFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), whole = `${typeFor(name)}Screen`, file = `${whole}.tsx`, lost = new Map<string, Loss>()
  const all = drawingsBy(nameFor), pictures = new Set<string>(), drawing: Names['drawing'] = one => `drawings.${all.nameOf(one)}`
  /** Every way that a part looks is in the file of the first one. */
  const homeOf = (part: string): string => screen.components.find(one => one.part === part)!.name
  const missAt = ({ mark, is }: Node, own?: Component): Miss => (what, say, outcome = 'dropped') => { const one = { in: own ? `${homeOf(own.part)}.tsx` : file, what: `${mark || own?.part || is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  const picture = (file: string): Shown => {
    const svg = svgs.get(file)
    if (svg === undefined) pictures.add(file)
    if (/\.avif$/.test(file)) lost.set(file, { in: `pictures/${file}`, what: 'AVIF', outcome: 'approximated', say: "Metro takes it once 'avif' is among its assetExts, and phones show it from iOS 16 and Android 12 on." })
    return svg === undefined ? { is: 'file', source: `require(${quoted(`../pictures/${file}`)})` } : { is: 'drawing', xml: drawing({ svg, called: file.replace(/\.\w+$/, ''), means: {} }) }
  }
  const { page, held, states, parts, sheet, groups } = writeScreen(screen, { whole, ink: theme.ink, face: theme.face, tall: theme.tall, drawing, picture, tells }, missAt, SHARED), ground = theme.ink(screen.ground), ends = screen.ends && theme.ink(screen.ends)

  // -- A file: what it takes from others, its views, and their styles. --
  const homes = new Map(screen.components.map(one => [one.name, homeOf(one.part)])), themed = new Set<string>()
  const filed = ({ uses }: Sheet, home: string | undefined, views: Code, styles: Code, more: Code = []): string => {
    const code = [...views, ...styles], says = (word: RegExp) => views.some(line => word.test(line)), its = themedIn(code), others = [...homes].filter(([one, from]) => from !== home && says(new RegExp(`<${one}(?![\\p{L}\\p{N}])`, 'u')))
    const keeps = says(/ = useState\(/), holds = says(/: ReactNode\b/), native = [...new Set([...uses].filter(one => one !== 'Words' && !OURS.has(one))), ...(styles.length ? ['StyleSheet'] : [])]
    for (const word of its) themed.add(word)
    return written([
      ...(keeps ? [`import { useState${holds ? ', type ReactNode' : ''} } from 'react'`] : holds ? ["import type { ReactNode } from 'react'"] : []),
      `import { ${[...native.toSorted(), ...['StyleProp', 'ImageStyle', 'TextStyle', 'ViewStyle'].filter(one => says(new RegExp(`\\b${one}\\b`))).map(one => `type ${one}`)].join(', ')} } from 'react-native'`, ...more,
      ...(says(/<SvgXml\b/) ? ["import { SvgXml } from 'react-native-svg'"] : []), ...[...Map.groupBy(others, ([, from]) => from)].map(([from, ones]) => `import { ${ones.map(([one]) => one).join(', ')} } from './${from}'`),
      ...(says(/\bdrawings\./) ? ["import { drawings } from './drawings'"] : []), ...[...OURS].flatMap(([one, from]) => (uses.has(one) ? [`import { ${one} } from '${from}'`] : [])), ...(its.length ? [`import { ${its.join(', ')} } from './theme'`] : []), '',
      ...views, ...(styles.length ? ['', 'const styles = StyleSheet.create({', ...indented(styles), '})'] : []),
    ])
  }
  // Only what ends above the keyboard scrolls to the field that somebody writes in. iOS has a word for that, and Android a view.
  const nodes = nodesOf(screen), isTyped = nodes.some(isWritten), outside = isTyped ? 'KeyboardAvoidingView' : 'View', bars = isHeldWritten(screen) ? 'KeyboardAvoidingView' : 'View'
  for (const one of ['ScrollView', 'StatusBar', outside, ...(isTyped ? ['Platform'] : []), ...(held.length ? [bars] : []), 'View']) sheet.use(one)
  const own = [
    `screen: { flex: 1, backgroundColor: ${valued(ground)} },`,
    '// What moves up ends below the clock, as it ends below the bar of a browser.',
    `clock: { position: 'absolute', top: 0, right: 0, left: 0, backgroundColor: ${valued(ground)} },`,
    ...(held.length ? ["held: { position: 'absolute', right: 0, left: 0, pointerEvents: 'box-none' },"] : []),
    ...(ends ? [`canvas: { backgroundColor: ${valued(ground)} },`, '// The room below the page goes on in the colour that the page ends in.', `below: { position: 'absolute', right: 0, bottom: 0, left: 0, height: '50%', backgroundColor: ${valued(ends)} },`] : []),
  ]
  const views = [
    `export function ${whole}() {`, ...indented(['const { top, bottom } = useSafeAreaInsets()', ...states, ...returned([
      ...element(outside, [...(isTyped ? ["enabled={Platform.OS === 'android'}", 'behavior="padding"'] : []), 'style={styles.screen}'], [
        `<StatusBar barStyle="${isDark(screen.ground) ? 'light' : 'dark'}-content" />`, ...(ends ? ['<View style={styles.below} />'] : []),
        ...element('ScrollView', [isTyped && 'automaticallyAdjustKeyboardInsets', 'contentContainerStyle={{ paddingTop: top, paddingBottom: bottom }}'], ends ? element('View', ['style={styles.canvas}'], page) : page),
        '<View style={[styles.clock, { height: top }]} />',
        ...(held.length ? element(bars, [isHeldWritten(screen) && 'behavior="height"', 'style={[styles.held, { top, bottom }]}'], held) : []),
      ]),
    ])]), '}',
    ...parts.flatMap(part => ['', `function ${part.name}() {`, ...indented([...part.states, ...returned(part.code)]), '}']),
  ]
  const files = new Map<string, string>([[file, filed(sheet, undefined, views, [...own, ...sheet.code()], ["import { useSafeAreaInsets } from 'react-native-safe-area-context'"])]])
  for (const { part, sheet: its, drawn } of groups) files.set(`${homeOf(part)}.tsx`, filed(its, homeOf(part), functionsOf(drawn, tells), its.code()))

  const sheets = [sheet, ...groups.map(one => one.sheet)], uses = (word: string) => sheets.some(one => one.uses.has(word)), drawings = all.all()
  if (uses('Words')) lost.set('Words', { in: file, what: 'Korean words that stay whole at the end of a line', outcome: 'approximated', say: 'They do on iOS, and on Android from React Native 0.89 and Android 14 on, where Korean is the language of the phone. Elsewhere a line can end inside a word.' })
  if (nodes.some(({ means }) => means.link !== undefined)) lost.set('links', { in: file, what: 'where the links lead', outcome: 'dropped', say: 'Each does nothing yet when it is pressed. screen.json has their addresses.' })
  if (nodes.some(node => node.is === 'words' && node.balanced)) lost.set('balanced', { in: file, what: 'lines about as long as each other', outcome: 'approximated', say: 'They are on Android. On iOS a line of theirs ends where there is no more room.' })
  files.set('theme.tsx', written(theme.code([...themed])))
  if (uses('Choice')) files.set('choice.tsx', CHOICES)
  if (uses('Folds')) files.set('folds.tsx', FOLDS)
  if (uses('Tick')) files.set('tick.tsx', TICKS)
  if (uses('Tiles')) files.set('tiles.tsx', TILES)
  for (const { name: own, svg } of drawings) { const what = UNDRAWN.exec(svg)?.[1]; if (what) lost.set(`${own}: a filter`, { in: 'drawings.ts', what: `${own}: a filter`, outcome: 'dropped', say: `react-native-svg has no ${what}, and draws it without.` }) }
  if (drawings.length) files.set('drawings.ts', written(['/** The drawings of this design, as SVG. */', 'export const drawings = {', ...indented(drawings.map(one => `${one.name}: ${quoted(one.svg)},`)), '} as const']))
  return { files, fonts: theme.worn(), pictures: [...pictures], lost: [...lost.values()] }
}
