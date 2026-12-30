// A screen as the files of an iOS app: its views, what they wear, and the
// drawings and fonts that they show.
import { createHash } from 'node:crypto'
import type { Hex } from '../../colour.ts'
import { block, type Code, naming, typeFor } from '../code.ts'
import type { Drawing, Screen } from '../screen.ts'
import type { Typeface } from '../typeface.ts'
import { nameFor } from './code.ts'
import { KIT } from './kit.ts'
import { theming } from './theme.ts'
import { writeScreen } from './view.ts'

export interface Given { readonly name: string; readonly screen: Screen; readonly faces: ReadonlyMap<string, Typeface>; readonly named: ReadonlyMap<Hex, string>; readonly tells?: boolean }

const CATALOG = 'Design.xcassets', INFO = { author: 'xcode', version: 1 }
const contents = (more: object) => `${JSON.stringify({ ...more, info: INFO }, null, 2)}\n`
const written = (code: Code) => `${code.join('\n')}\n`

export function swiftFiles({ name, screen, faces, named, tells = false }: Given): ReadonlyMap<string, string | Buffer> {
  const theme = theming(faces, named), files = new Map<string, string | Buffer>(), drawings = new Map<string, string>(), once = naming(), type = typeFor(name)
  const drawing = ({ svg, called, means }: Drawing): string => {
    const key = createHash('sha256').update(svg).digest('hex'), known = drawings.get(key)
    if (known) return known
    const own = once(nameFor(called ?? '') ?? nameFor(means.label ?? '') ?? 'drawing')
    drawings.set(key, own)
    files.set(`${CATALOG}/${own}.imageset/${own}.svg`, svg)
    files.set(`${CATALOG}/${own}.imageset/Contents.json`, contents({ images: [{ filename: `${own}.svg`, idiom: 'universal' }], properties: { 'preserves-vector-representation': true } }))
    return own
  }
  const { body, views, states, held } = writeScreen(screen, { ink: theme.ink, face: theme.face, drawing, picture: picture => picture, tells }), ground = theme.ink(screen.ground)
  files.set(`${type}Screen.swift`, written([
    'import SwiftUI', '',
    ...block(`struct ${type}Screen: View`, block('var body: some View', [`ScrollView { ${type}Content() }`, `  .background(${ground})`, ...held.map(line => `  ${line}`)])), '',
    ...block(`struct ${type}Content: View`, [
      ...states, ...(states.length ? [''] : []),
      ...block('var body: some View', body), ...views.toReversed().flatMap(({ name: view, code }) => ['', ...block(`private var ${view}: some View`, code)]),
    ]),
  ]))
  files.set('Theme.swift', written(theme.code()))
  files.set('DesignKit.swift', KIT)
  files.set(`${CATALOG}/Contents.json`, contents({}))
  for (const [file, data] of theme.files()) files.set(`Fonts/${file}`, data)
  return files
}
