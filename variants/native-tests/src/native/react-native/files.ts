// A screen as the files of a React Native app: its views, its colours and
// fonts, and the drawings that it shows. The fonts themselves are in the folder
// that all platforms share.
import type { Loss } from '../../loss.ts'
import { type Code, indented, typeFor } from '../code.ts'
import { drawingsBy } from '../drawings.ts'
import { type Node, nodesOf } from '../screen.ts'
import { isDark, type Miss } from '../styles.ts'
import type { Given, Made } from '../writer.ts'
import { element, nameFor, quoted, valued } from './code.ts'
import { FOLDS } from './folds.ts'
import { theming } from './theme.ts'
import { type Names, type Shown, writeScreen } from './view.ts'

const written = (code: Code) => `${code.join('\n')}\n`
const SVG = 'react-native-svg'
/** What the styles can take from theme.ts, and how it is seen there. */
const THEMED = [['colors', /(?:: |=\{)colors\./], ['fonts', /\(fonts\./], ['lowered', /\.\.\.lowered\(/], ['run', /\.\.\.run\(/], ['set', /\.\.\.set\(/]] as const

export function reactNativeFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), type = typeFor(name), file = `${type}Screen.tsx`, lost = new Map<string, Loss>()
  const all = drawingsBy(nameFor), pictures = new Set<string>(), drawing: Names['drawing'] = one => `drawings.${all.nameOf(one)}`
  const missAt = ({ mark, is }: Node): Miss => (what, say, outcome = 'dropped') => { const one = { in: file, what: `${mark ?? is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  const picture = (file: string): Shown => {
    const svg = svgs.get(file)
    if (svg === undefined) pictures.add(file)
    if (/\.avif$/.test(file)) lost.set(file, { in: `pictures/${file}`, what: 'AVIF', outcome: 'approximated', say: "Metro takes it once 'avif' is among its assetExts, and phones show it from iOS 16 and Android 12 on." })
    return svg === undefined ? { is: 'file', source: `require(${quoted(`../pictures/${file}`)})` } : { is: 'drawing', xml: drawing({ svg, called: file.replace(/\.\w+$/, ''), means: {} }) }
  }
  const { page, held, parts, styles, uses } = writeScreen(screen, { ink: theme.ink, face: theme.face, tall: theme.tall, drawing, picture, tells }, missAt), ground = theme.ink(screen.ground), ends = screen.ends && theme.ink(screen.ends)
  const returned = (code: Code): Code => (code.length === 1 ? [`return ${code[0]}`] : ['return (', ...indented(code), ')'])
  const drawings = all.all(), isKorean = uses.includes('Words'), isFolding = uses.includes('Folds'), views = [...new Set([...uses.filter(one => one !== 'Words' && one !== 'Folds'), 'ScrollView', 'StatusBar', 'StyleSheet', 'View'])].toSorted(), own = [
    `screen: { flex: 1, backgroundColor: ${valued(ground)} },`,
    ...(held.length ? ["held: { position: 'absolute', right: 0, left: 0, pointerEvents: 'box-none' },"] : []),
    ...(ends ? [`canvas: { backgroundColor: ${valued(ground)} },`, '// The room below the page goes on in the colour that the page ends in.', `below: { position: 'absolute', right: 0, bottom: 0, left: 0, height: '50%', backgroundColor: ${valued(ends)} },`] : []),
  ], sheet = [...own, ...styles]
  const code = [...sheet, ...page, ...held, ...parts.flatMap(part => part.code)], themed = [...THEMED.filter(([, says]) => code.some(line => says.test(line))).map(([word]) => word), ...(isKorean ? ['Words'] : [])]
  if (isKorean) lost.set('Words', { in: file, what: 'Korean words that stay whole at the end of a line', outcome: 'approximated', say: 'They do on iOS, and on Android from React Native 0.89 and Android 14 on, where Korean is the language of the phone. Elsewhere a line can end inside a word.' })
  if (nodesOf(screen).some(({ means }) => means.link !== undefined)) lost.set('links', { in: file, what: 'where the links lead', outcome: 'dropped', say: 'Each does nothing yet when it is pressed. screen.json has their addresses.' })
  if (nodesOf(screen).some(node => node.is === 'words' && node.balanced)) lost.set('balanced', { in: file, what: 'lines about as long as each other', outcome: 'approximated', say: 'They are on Android. On iOS a line of theirs ends where there is no more room.' })
  const files = new Map<string, string>([
    [file, written([
      `import { ${views.join(', ')} } from 'react-native'`, "import { useSafeAreaInsets } from 'react-native-safe-area-context'", ...(drawings.length ? [`import { SvgXml } from '${SVG}'`, "import { drawings } from './drawings'"] : []), ...(isFolding ? ["import { Folds } from './folds'"] : []), ...(themed.length ? [`import { ${themed.join(', ')} } from './theme'`] : []), '',
      `export function ${type}Screen() {`, ...indented(['const { top, bottom } = useSafeAreaInsets()', ...returned([
        '<View style={styles.screen}>', ...indented([
          `<StatusBar barStyle="${isDark(screen.ground) ? 'light' : 'dark'}-content" />`, ...(ends ? ['<View style={styles.below} />'] : []),
          ...element('ScrollView', ['contentContainerStyle={{ paddingTop: top, paddingBottom: bottom }}'], ends ? element('View', ['style={styles.canvas}'], page) : page),
          ...(held.length ? element('View', ['style={[styles.held, { top, bottom }]}'], held) : []),
        ]), '</View>',
      ])]), '}',
      ...parts.flatMap(part => ['', `function ${part.name}() {`, ...indented(returned(part.code)), '}']), '',
      'const styles = StyleSheet.create({', ...indented(sheet), '})',
    ])],
    ['theme.tsx', written(theme.code(themed))], ...(isFolding ? [['folds.tsx', FOLDS] as const] : []),
    ...(drawings.length ? [['drawings.ts', written([
      '/** The drawings of this design, as SVG. */', 'export const drawings = {', ...indented(drawings.map(one => `${one.name}: ${quoted(one.svg)},`)), '} as const',
    ])] as const] : []),
  ])
  return { files, fonts: theme.worn(), pictures: [...pictures], lost: [...lost.values()] }
}
