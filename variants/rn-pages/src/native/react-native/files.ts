// A screen as the files of a React Native app: its views, its colours and
// fonts, and the drawings that it shows. The fonts themselves are in the folder
// that all platforms share.
import { createHash } from 'node:crypto'
import type { Loss } from '../../loss.ts'
import { type Code, indented, naming, typeFor } from '../code.ts'
import type { Miss } from '../looks.ts'
import type { Drawing, Node } from '../screen.ts'
import type { Given, Made } from '../writer.ts'
import { nameFor, quoted, valued } from './code.ts'
import { theming } from './theme.ts'
import { type Shown, writeScreen } from './view.ts'

const written = (code: Code) => `${code.join('\n')}\n`
const SVG = 'react-native-svg'
/** What a drawing is said to be can also be its name, unless that is a sentence. */
const SHORT = 16
/** What the styles can take from theme.ts, and how it is seen there. */
const THEMED = [['colors', /: colors\./], ['fonts', /\(fonts\./], ['run', /\.\.\.run\(/], ['set', /\.\.\.set\(/]] as const

export function reactNativeFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), type = typeFor(name), file = `${type}Screen.tsx`, lost = new Map<string, Loss>()
  const drawings = new Map<string, { readonly name: string; readonly svg: string }>(), once = naming()
  const drawing = ({ svg, called, means }: Pick<Drawing, 'svg' | 'called' | 'means'>): string => {
    const key = createHash('sha256').update(svg).digest('hex'), known = drawings.get(key)?.name ?? once(nameFor(called ?? '') ?? (means.label !== undefined && means.label.length <= SHORT ? nameFor(means.label) : undefined) ?? 'drawing')
    drawings.set(key, { name: known, svg })
    return `drawings.${known}`
  }
  const missAt = ({ mark, is }: Node): Miss => (what, say, outcome = 'dropped') => { const one = { in: file, what: `${mark ?? is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  const picture = (file: string): Shown => {
    const svg = svgs.get(file)
    if (/\.avif$/.test(file)) lost.set(file, { in: `pictures/${file}`, what: 'AVIF', outcome: 'approximated', say: "Metro takes it once 'avif' is among its assetExts, and phones show it from iOS 16 and Android 12 on." })
    return svg === undefined ? { is: 'file', source: `require(${quoted(`../pictures/${file}`)})` } : { is: 'drawing', xml: drawing({ svg, called: file.replace(/\.\w+$/, ''), means: {} }) }
  }
  const { page, held, parts, styles, uses } = writeScreen(screen, { ink: theme.ink, face: theme.face, drawing, picture, tells }, missAt), ground = theme.ink(screen.ground)
  const returned = (code: Code): Code => (code.length === 1 ? [`return ${code[0]}`] : ['return (', ...indented(code), ')'])
  const isKorean = uses.includes('Words'), views = [...new Set([...uses.filter(one => one !== 'Words'), 'ScrollView', 'StyleSheet', 'View'])].toSorted(), sheet = [`screen: { flex: 1, backgroundColor: ${valued(ground)} },`, ...styles]
  const themed = [...THEMED.filter(([, says]) => sheet.some(line => says.test(line))).map(([word]) => word), ...(isKorean ? ['Words'] : [])]
  if (isKorean) lost.set('Words', { in: file, what: 'Korean words that stay whole at the end of a line', outcome: 'approximated', say: 'They do on iOS, and on Android from 14 on where Korean is a language of the phone. Elsewhere a line can end inside a word.' })
  const files = new Map<string, string>([
    [file, written([
      `import { ${views.join(', ')} } from 'react-native'`, ...(drawings.size ? [`import { SvgXml } from '${SVG}'`, "import { drawings } from './drawings'"] : []), ...(themed.length ? [`import { ${themed.join(', ')} } from './theme'`] : []), '',
      `export function ${type}Screen() {`, ...indented(returned([
        '<View style={styles.screen}>', ...indented(['<ScrollView>', ...indented(page), '</ScrollView>', ...held]), '</View>',
      ])), '}',
      ...parts.flatMap(part => ['', `function ${part.name}() {`, ...indented(returned(part.code)), '}']), '',
      'const styles = StyleSheet.create({', ...indented(sheet), '})',
    ])],
    ['theme.tsx', written(theme.code())],
    ...(drawings.size ? [['drawings.ts', written([
      '/** The drawings of this design, as SVG. */', 'export const drawings = {', ...indented([...drawings.values()].map(one => `${one.name}: ${quoted(one.svg)},`)), '} as const',
    ])] as const] : []),
  ])
  return { files, fonts: theme.worn(), lost: [...lost.values()] }
}
