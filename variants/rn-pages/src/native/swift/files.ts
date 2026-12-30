// A screen as the files of an iOS app: its views, what they wear, and the
// drawings and fonts that they show.
import { createHash } from 'node:crypto'
import type { Hex } from '../../colour.ts'
import type { Loss } from '../../loss.ts'
import { block, type Code, naming, typeFor } from '../code.ts'
import type { Miss } from '../looks.ts'
import { type Drawing, type Node, nodesOf, type Screen } from '../screen.ts'
import type { Typeface } from '../typeface.ts'
import { changed, nameFor } from './code.ts'
import { KIT } from './kit.ts'
import { theming } from './theme.ts'
import { writeScreen } from './view.ts'

/** `lost` is what SwiftUI has no word for. */
export interface Made { readonly files: ReadonlyMap<string, string | Buffer>; readonly lost: readonly Loss[] }
export interface Given { readonly name: string; readonly screen: Screen; readonly faces: ReadonlyMap<string, Typeface>; readonly named: ReadonlyMap<Hex, string>; readonly tells?: boolean }

const CATALOG = 'Design.xcassets', INFO = { author: 'xcode', version: 1 }
const contents = (more: object) => `${JSON.stringify({ ...more, info: INFO }, null, 2)}\n`
const written = (code: Code) => `${code.join('\n')}\n`
/** A digit or a Latin letter beside a Korean one. SwiftUI ends a line between them, and lets nobody say otherwise. */
const MIXED = /[\uac00-\ud7a3][\dA-Za-z]|[\dA-Za-z][\uac00-\ud7a3]/

export function swiftFiles({ name, screen, faces, named, tells = false }: Given): Made {
  const theme = theming(faces, named), files = new Map<string, string | Buffer>(), drawings = new Map<string, string>(), once = naming(), type = typeFor(name), file = `${type}Screen.swift`, lost = new Map<string, Loss>()
  const missAt = ({ mark, is }: Node): Miss => (what, say, outcome = 'dropped') => { const one = { in: file, what: `${mark ?? is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  const mixed = nodesOf(screen).flatMap(node => (node.is === 'words' && node.byWord && !node.straight && node.rows > 1 ? MIXED.exec(node.runs.map(run => run.text).join(''))?.[0] ?? [] : []))
  if (mixed.length) lost.set('mixed', { in: file, what: 'lines that end only between words', outcome: 'approximated', say: `SwiftUI keeps Korean words whole, and can still end a line between a digit or a Latin letter and a Korean one, as in "${mixed[0]}".` })
  const drawing = ({ svg, called, means }: Drawing): string => {
    const key = createHash('sha256').update(svg).digest('hex'), known = drawings.get(key)
    if (known) return known
    const own = once(nameFor(called ?? '') ?? nameFor(means.label ?? '') ?? 'drawing')
    drawings.set(key, own)
    files.set(`${CATALOG}/${own}.imageset/${own}.svg`, svg)
    files.set(`${CATALOG}/${own}.imageset/Contents.json`, contents({ images: [{ filename: `${own}.svg`, idiom: 'universal' }], properties: { 'preserves-vector-representation': true } }))
    return own
  }
  const { body, views, states, held } = writeScreen(screen, { ink: theme.ink, face: theme.face, drawing, picture: picture => picture, tells }, missAt), ground = theme.ink(screen.ground)
  files.set(file, written([
    'import SwiftUI', '',
    ...block(`struct ${type}Screen: View`, block('var body: some View', [`ScrollView { ${type}Content() }`, `  .background(${ground})`, ...held.map(line => `  ${line}`)])), '',
    ...block(`struct ${type}Content: View`, [
      ...states, ...(states.length ? [''] : []),
      // A font can have other letters and other spaces for a language, and it is not that of the phone.
      ...block('var body: some View', screen.lang ? changed(body, [`.typesettingLanguage(Locale.Language(identifier: ${quoted(screen.lang)}))`]) : body), ...views.toReversed().flatMap(({ name: view, code }) => ['', ...block(`private var ${view}: some View`, code)]),
    ]),
  ]))
  files.set('Theme.swift', written(theme.code()))
  files.set('DesignKit.swift', KIT)
  files.set(`${CATALOG}/Contents.json`, contents({}))
  for (const [font, data] of theme.files()) files.set(`Fonts/${font}`, data)
  return { files, lost: [...lost.values()] }
}
