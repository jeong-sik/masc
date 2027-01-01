// A screen as the files of a package for Flutter: its widgets, its components,
// its colours and fonts, its drawings, and what of ours goes along with them.
// The fonts and the pictures are in the folders that all platforms share.
import type { Loss } from '../../loss.ts'
import { type Code, indented, naming, typeFor } from '../code.ts'
import { drawingsBy } from '../drawings.ts'
import { plainSvg } from '../plain-svg.ts'
import { type Component, type Node, nodesOf } from '../screen.ts'
import { isHeldWritten } from '../seen.ts'
import { isDark, type Miss } from '../styles.ts'
import type { Given, Made } from '../writer.ts'
import { type Dart, filed, listed, made, nameFor, packageFor, quoted, snaked, written } from './code.ts'
import { classOf, widgetOf } from './component.ts'
import { DECORATIONS } from './decorations.ts'
import { ENTRIES } from './entries.ts'
import { lettersFor } from './letters.ts'
import { LINE } from './line.ts'
import { theming } from './theme.ts'
import { writeScreen } from './view.ts'
import { VIEWS } from './views.ts'

/** What an app opens of a package lies here, and all else one folder further in. */
const LIB = 'lib/', INSIDE = `${LIB}src/`
/** What the files of a design give each other. `told.dart` comes from whoever tests them. */
const HOMES: Readonly<Record<string, readonly string[]>> = {
  'design_fields.dart': ['Choice', 'Field', 'Slide'],
  'design_line.dart': ['Flexed', 'Line'],
  'design_looks.dart': ['Dashes', 'Edges', 'Falls', 'Glow', 'InnerShade', 'Layers', 'Slope', 'Tiles'],
  'design_views.dart': ['Closer', 'Folds', 'Opened', 'Opens', 'Part', 'Parts', 'Pinned', 'Press', 'Screen', 'Tick', 'Turned', 'percent', 'share'],
  'design_words.dart': ['Face', 'Run', 'Words', 'plain'],
  'drawings.dart': ['Drawings'],
  'pictures.dart': ['Pictures'],
  'theme.dart': ['Faces', 'Inks'],
  'told.dart': ['Told'],
}
const PACKAGES: Readonly<Record<string, readonly string[]>> = {
  'package:flutter/rendering.dart': ['OverflowBoxFit'],
  'package:flutter/widgets.dart': ['AssetImage', 'Color', 'StatefulWidget', 'StatelessWidget'],
  'package:flutter_svg/flutter_svg.dart': ['SvgPicture', 'SvgStringLoader'],
}

/** A filter that has one of these is left out as a whole. */
const UNDRAWN = /<(fe(?!(?:GaussianBlur|Offset|Merge|MergeNode)\b)\w+)/
/** flutter_svg begins the line of a ring at its top, and takes every line for one that begins with a dash. */
const DASHED = /\sstroke-dasharray="(?!none)/
const REMARK = /^\s*\/\//, STRING = /'(?:[^'\\]|\\.)*'/g, NAME = /[A-Za-z_]\w*/g
/** What stands in a string by its name. A sign that is only a letter there has another before it. */
const PUT_IN = /(?<=(?:^|[^\\])(?:\\\\)*)\$(?:\{([^}]*)\}|(\w+))/g
/** Every name that some code has outside of what it says. */
const namesIn = (code: Code): ReadonlySet<string> => new Set(code.filter(line => !REMARK.test(line)).flatMap(line => line.replace(STRING, text => [...text.matchAll(PUT_IN)].map(([, code = '', name = '']) => ` ${code}${name} `).join('')).match(NAME) ?? []))

export function flutterFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), type = typeFor(name), pack = packageFor(name), file = `${snaked(type)}_screen.dart`, drawings = drawingsBy(nameFor), pictures = new Map<string, string>(), pictureOnce = naming(), lost = new Map<string, Loss>()
  const homes = new Map<string, string>(), fileOnce = naming()
  for (const one of [...Object.keys(HOMES), file]) fileOnce(one)
  /** Every way that a part looks is in the file of the first one. */
  const homeOf = (part: string): string => {
    const known = homes.get(part), home = known ?? fileOnce(`${snaked(screen.components.find(one => one.part === part)!.name)}.dart`)
    homes.set(part, home)
    return home
  }
  const lose = (key: string, one: Loss) => lost.set(key, one)
  const missAt = ({ mark, is }: Node, own?: Component): Miss => (what, say, outcome = 'dropped') => { const one = { in: INSIDE + (own ? homeOf(own.part) : file), what: `${mark || own?.part || is}: ${what}`, outcome, say }; lose(JSON.stringify(one), one) }
  const drawing = (file: string): Dart => `Drawings.${drawings.nameOf({ svg: svgs.get(file)!, called: file.replace(/\.\w+$/, ''), means: {} })}`
  const picture = (file: string): Dart => {
    if (!pictures.has(file)) pictures.set(file, pictureOnce(nameFor(file.replace(/\.\w+$/, '')) ?? 'picture'))
    if (/\.avif$/.test(file)) lose(file, { in: `pictures/${file}`, what: 'AVIF', outcome: 'approximated', say: 'Android shows it from version 12 on.' })
    return `Pictures.${pictures.get(file)}`
  }
  const names = { screen: `${type}Screen`, content: `${type}Content` }
  const { page, kept, parts, held, groups } = writeScreen(screen, { face: theme.face, drawing: one => `Drawings.${drawings.nameOf(one)}`, paints: { ink: theme.ink, picture, drawing, svgs }, tells }, missAt, Object.values(names).flatMap(one => [one, `_${one}State`]))
  if (nodesOf(screen).some(({ means }) => means.link !== undefined)) lose('links', { in: INSIDE + file, what: 'where the links lead', outcome: 'dropped', say: 'Each does nothing yet when it is pressed. screen.json has their addresses.' })
  const whole = made('Screen', { ground: theme.ink(screen.ground), ends: screen.ends && theme.ink(screen.ends), isDark: isDark(screen.ground) && 'true', under: held.under.length > 0 && listed(held.under), over: held.over.length > 0 && listed(held.over), risesWithKeyboard: isHeldWritten(screen) && 'true', child: made(names.content, {}) })
  const code: Code = [
    ...classOf({ name: names.screen, about: ['/// The page as a whole screen, which scrolls and keeps clear of the bars of the phone.'], body: whole, kept: held.kept }), '',
    ...classOf({ name: names.content, about: ['/// The page by itself, for a screen that has a scroll and bars of its own.'], body: page, kept }),
    ...parts.toReversed().flatMap(part => ['', ...classOf(part)]),
  ]

  /** One name for each, in what the design has of something. */
  const holding = (about: string, holder: string, all: readonly (readonly [name: string, value: Dart])[]): Code => [`/// ${about}`, `abstract final class ${holder} {`, ...indented(all.flatMap(([name, value]) => written(value, { before: `static const ${name} = `, after: ';', isConst: true, deep: 2 }))), '}']
  const inside = new Map<string, Code>([[file, code], ...groups.map(({ part, drawn }) => [homeOf(part), drawn.flatMap((one, i) => [...(i ? [''] : []), ...widgetOf(one, tells)])] as const)]), themed = theme.code(), drawn = drawings.all()
  if (themed.length) inside.set('theme.dart', themed)
  if (pictures.size) inside.set('pictures.dart', holding('The pictures of this design.', 'Pictures', [...pictures].map(([file, name]) => [name, made('AssetImage', { package: quoted(pack) }, [quoted(`pictures/${file}`)])])))
  for (const { name, svg } of drawn) { const what = UNDRAWN.exec(svg)?.[1]; if (what) lose(`${name}: a filter`, { in: `${INSIDE}drawings.dart`, what: `${name}: a filter`, outcome: 'dropped', say: `flutter_svg has no ${what}, and draws it without the filter.` }) }
  const lines = ({ name, svg }: { readonly name: string; readonly svg: string }): string => {
    const plain = DASHED.test(svg) ? plainSvg(svg) : svg
    if (plain === undefined) lose(`${name}: dashes`, { in: `${INSIDE}drawings.dart`, what: `${name}: where the dashes begin`, outcome: 'approximated', say: 'flutter_svg begins a ring at its top, and every line with a dash.' })
    return plain ?? svg
  }
  if (drawn.length) inside.set('drawings.dart', holding('The drawings of this design.', 'Drawings', drawn.map(one => [one.name, made('SvgStringLoader', {}, [quoted(lines(one))])])))
  const own = Object.fromEntries(groups.map(({ part, drawn }) => [homeOf(part), drawn.map(one => one.component.name)])), used = new Set<string>()
  const withImports = (file: string, code: Code): string => {
    const names = namesIn(code), needs = (homes: Readonly<Record<string, readonly string[]>>) => Object.entries(homes).filter(([home, its]) => home !== file && its.some(one => names.has(one))).map(([home]) => home).toSorted(), ours = needs({ ...HOMES, ...own })
    for (const one of ours) used.add(one)
    const imports = [needs(PACKAGES), ours].filter(all => all.length).flatMap(all => [...all.map(one => `import ${quoted(one)};`), ''])
    return filed([...imports, ...code])
  }
  const files = new Map([...inside].map(([file, code]) => [INSIDE + file, withImports(file, code)] as const))
  // What is laid out in every language needs these two, and the others are there where something asks for them.
  for (const [file, text] of [['design_words.dart', lettersFor(pack, screen.lang)], ['design_views.dart', VIEWS], ['design_line.dart', LINE], ['design_looks.dart', DECORATIONS], ['design_fields.dart', ENTRIES]] as const) if (used.has(file) || /words|views/.test(file)) files.set(INSIDE + file, text)
  const shown = [...inside.keys()].filter(file => file !== 'drawings.dart' && file !== 'pictures.dart').map(one => `export ${quoted(`src/${one}`)};`)
  files.set(`${LIB}${pack}.dart`, filed([`/// The screen of ${name}, and what it is made of.`, 'library;', '', ...[...shown, "export 'src/design_words.dart' show Face, Run, Words;"].toSorted()]))
  return { files, fonts: theme.worn(), pictures: [...pictures.keys()], lost: [...lost.values()] }
}
