// A screen as the files of an iOS app: its views, what they wear, and the
// drawings that they show. The fonts and the pictures are in the folders that
// all platforms share.
import type { Loss } from '../../loss.ts'
import { block, type Code, typeFor } from '../code.ts'
import { drawingsBy } from '../drawings.ts'
import { type Component, type Node, nodesIn, nodesOf } from '../screen.ts'
import { isWritten } from '../seen.ts'
import { isDark, type Miss } from '../styles.ts'
import type { Given, Made } from '../writer.ts'
import { changed, nameFor, quoted } from './code.ts'
import { privately, structOf } from './component.ts'
import { LAYOUTS } from './layouts.ts'
import { theming } from './theme.ts'
import { EDGE, writeScreen } from './view.ts'
import { VIEWS } from './views.ts'

export const CATALOG = 'Design.xcassets'
const INFO = { author: 'xcode', version: 1 }
const contents = (more: object) => `${JSON.stringify({ ...more, info: INFO }, null, 2)}\n`
const written = (code: Code) => `${code.join('\n')}\n`
/** In a picture that an author made. The drawings of a page say beside each colour how much of it is seen. */
const THROUGH = /\b(?:fill|stroke|stop-color)\s*[=:]\s*["']?\s*(?:#(?:[\da-f]{4}|[\da-f]{8})\b|(?:rgb|hsl)a\()/i
/** A digit or a Latin letter beside a Korean one. SwiftUI ends a line between them, and lets nobody say otherwise. */
const MIXED = /[\uac00-\ud7a3][\dA-Za-z]|[\dA-Za-z][\uac00-\ud7a3]/

export function swiftFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), files = new Map<string, string>(), drawings = drawingsBy(nameFor), pictures = new Set<string>(), type = typeFor(name), file = `${type}Screen.swift`, lost = new Map<string, Loss>()
  /** Every way that a part looks is in the file of the first one. */
  const fileOf = ({ part }: Component): string => `${screen.components.find(one => one.part === part)!.name}.swift`
  const missAt = ({ mark, is }: Node, own?: Component): Miss => (what, say, outcome = 'dropped') => { const one = { in: own ? fileOf(own) : file, what: `${mark || own?.part || is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  if (nodesOf(screen).some(({ means }) => means.link !== undefined)) lost.set('links', { in: file, what: 'where the links lead', outcome: 'dropped', say: 'Each is a button that does nothing yet. screen.json has their addresses.' })
  const mixed = nodesOf(screen).flatMap(node => (node.is === 'words' && node.byWord && !node.straight && node.rows > 1 ? MIXED.exec(node.runs.map(run => run.text).join(''))?.[0] ?? [] : []))
  if (mixed.length) lost.set('mixed', { in: file, what: 'lines that end only between words', outcome: 'approximated', say: `SwiftUI keeps Korean words whole, and can still end a line between a digit or a Latin letter and a Korean one, as in "${mixed[0]}".` })
  // A catalog draws an SVG at any size, and takes neither WebP nor AVIF.
  const picture = (file: string): string => {
    const svg = svgs.get(file)
    if (svg !== undefined) return `Image(${quoted(drawings.nameOf({ svg, called: file.replace(/\.\w+$/, ''), means: {} }))}, bundle: .design)`
    pictures.add(file)
    return `Image(file: ${quoted(file)})`
  }
  const { body, views, states, held, components } = writeScreen(screen, { ink: theme.ink, face: theme.face, drawing: drawings.nameOf, picture, tells }, missAt), ground = theme.ink(screen.ground), ends = screen.ends && theme.ink(screen.ends)
  const keeping = (all: readonly string[]): Code => [...all, ...(all.length ? [''] : [])]
  // A font can have other letters and other spaces for a language, and it is not that of the phone.
  const spoken = screen.lang ? [`.typesettingLanguage(Locale.Language(identifier: ${quoted(screen.lang)}))`] : []
  const moves = ends ? block('ScrollView', [`${type}Content()`, `  .background(${ground})`]) : [`ScrollView { ${type}Content() }`]
  // It comes to the line that somebody writes in by itself, and leaves what is below that behind the keyboard.
  const isBoxed = nodesIn(screen.body).some(node => isWritten(node) && node.pad.bottom > 0), page = isBoxed ? changed(moves, ['// The whole box of a field stands above the keyboard, and not only its line.', `.safeAreaPadding(.bottom, ${EDGE} ?? 0)`]) : moves
  const clock = ['// What moves up ends below the clock, as it ends below the bar of a browser. What lies behind it goes on there.', '.mask { Rectangle().ignoresSafeArea(edges: [.horizontal, .bottom]) }']
  const behind = ends ? block('.background', ['// The room below the page goes on in the colour that the page ends in.', ...block('VStack(spacing: 0)', [ground, ends]), '.ignoresSafeArea()']) : [`.background(${ground})`]
  files.set(file, written([
    'import SwiftUI', '',
    ...block(`public struct ${type}Screen: View`, [
      ...keeping([...(isBoxed ? [`@FocusedValue(\\.${EDGE}) private var ${EDGE}`] : []), ...held.states]), 'public init() {}', '',
      ...block('public var body: some View', changed(page, [...clock, ...held.under, ...behind, ...held.over, ...(held.under.length || held.over.length ? spoken : []), `.preferredColorScheme(${isDark(screen.ground) ? '.dark' : '.light'})`])), ...privately(held.views),
    ]), '',
    ...block(`struct ${type}Content: View`, [
      ...keeping(states), ...block('var body: some View', changed(body, spoken)), ...privately(views),
    ]),
  ]))
  for (const [own, all] of Map.groupBy(components, one => fileOf(one.component))) files.set(own, written(['import SwiftUI', ...all.flatMap(one => ['', ...structOf(one, tells)])]))
  files.set('Theme.swift', written(theme.code()))
  files.set('DesignLayouts.swift', LAYOUTS)
  files.set('DesignViews.swift', VIEWS)
  for (const { name: own, svg } of drawings.all()) {
    if (/\sfilter="/.test(svg)) lost.set(`${own}: a filter`, { in: `${CATALOG}/${own}.imageset/${own}.svg`, what: `${own}: a filter`, outcome: 'dropped', say: 'A catalog draws it as if it had none, and what has its colour from that is black.' })
    if (THROUGH.test(svg)) lost.set(`${own}: a colour`, { in: `${CATALOG}/${own}.imageset/${own}.svg`, what: `${own}: a colour that one sees through`, outcome: 'dropped', say: 'A catalog knows none, and draws it black. It reads fill-opacity and stroke-opacity.' })
    files.set(`${CATALOG}/Contents.json`, contents({}))
    files.set(`${CATALOG}/${own}.imageset/${own}.svg`, svg)
    files.set(`${CATALOG}/${own}.imageset/Contents.json`, contents({ images: [{ filename: `${own}.svg`, idiom: 'universal' }], properties: { 'preserves-vector-representation': true } }))
  }
  return { files, fonts: theme.worn(), pictures: [...pictures], lost: [...lost.values()] }
}
