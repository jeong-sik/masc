// A screen as the files of an Android app in Jetpack Compose: its views, its
// components, its colours and fonts, and its drawings. The fonts and the pictures are in the
// folders that all platforms share.
import type { Loss } from '../../loss.ts'
import { type Code, indented, typeFor } from '../code.ts'
import { drawingsBy } from '../drawings.ts'
import { type Component, type Node, nodesOf } from '../screen.ts'
import { isChoice, isHeldWritten, isWritten } from '../seen.ts'
import { isDark, type Miss } from '../styles.ts'
import type { Given, Made } from '../writer.ts'
import { importsOf, made, nameFor, packageFor, quoted, written } from './code.ts'
import { functionOf } from './component.ts'
import { lettersFor } from './letters.ts'
import { listsFor } from './lists.ts'
import { theming } from './theme.ts'
import { DRAWING, DRAWING_USES, vectorOf } from './vector.ts'
import { writeScreen } from './view.ts'
import { viewsFor } from './views.ts'

const KOREAN = /[가-힣]{2}/

export function composeFiles({ name, screen, faces, named, svgs = new Map(), tells = false }: Given): Made {
  const theme = theming(faces, named), type = typeFor(name), file = `${type}Screen.kt`, pack = packageFor(name), drawings = drawingsBy(nameFor), pictures = new Set<string>(), lost = new Map<string, Loss>(), nodes = nodesOf(screen)
  /** Every way that a part looks is in the file of the first one. */
  const homeOf = (part: string): string => `${screen.components.find(one => one.part === part)!.name}.kt`
  const missAt = ({ mark, is }: Node, own?: Component): Miss => (what, say, outcome = 'dropped') => { const one = { in: own ? homeOf(own.part) : file, what: `${mark || own?.part || is}: ${what}`, outcome, say }; lost.set(JSON.stringify(one), one) }
  const picture = (file: string): string => {
    const svg = svgs.get(file)
    if (svg !== undefined) return `rememberVectorPainter(Drawings.${drawings.nameOf({ svg, called: file.replace(/\.\w+$/, ''), means: {} })})`
    pictures.add(file)
    if (/\.avif$/.test(file)) lost.set(file, { in: `pictures/${file}`, what: 'AVIF', outcome: 'approximated', say: 'Android shows it from version 12 on.' })
    return `picture(${quoted(file)})`
  }
  const names = { screen: `${type}Screen`, content: `${type}Content`, preview: `${type}Preview` }, { page, parts, held, groups } = writeScreen(screen, { ink: theme.ink, face: theme.face, drawing: drawings.nameOf, picture, tells }, missAt, Object.values(names)), ground = theme.ink(screen.ground), ends = screen.ends && theme.ink(screen.ends)
  if (nodes.some(({ means }) => means.link !== undefined)) lost.set('links', { in: file, what: 'where the links lead', outcome: 'dropped', say: 'Each does nothing yet when it is pressed. screen.json has their addresses.' })
  if (nodes.some(node => node.is === 'words' && node.byWord && !node.straight && node.runs.some(run => KOREAN.test(run.text)))) lost.set('words', { in: file, what: 'Korean words that stay whole at the end of a line', outcome: 'approximated', say: 'They do from Android 14 on. Before that a line can end inside of one.' })
  const isTyped = nodes.some(isWritten)
  /** What stays where it is while the page moves keeps off the bars of the phone. The keyboard comes over it as it does in a browser, unless somebody writes in it. */
  const staying = (code: Code): Code => (code.length ? made('Box', [{ name: '', on: 'Modifier', links: ['.matchParentSize()', ...(isTyped && !isHeldWritten(screen) ? ['.systemBarsPadding()', '.displayCutoutPadding()'] : ['.safeDrawingPadding()'])] }], code) : [])
  const code: Code = [
    '@Composable', `fun ${names.screen}(modifier: Modifier = Modifier) {`, ...indented([
      `BarsOn(isDark = ${isDark(screen.ground)})`,
      ...made('Box', [{ name: '', on: 'modifier', links: ['.fillMaxSize()', `.background(${ground})`] }], [
        ...(ends ? ['// The room below the page goes on in the colour that the page ends in.', `Spacer(Modifier.align(Alignment.BottomStart).fillMaxWidth().fillMaxHeight(0.5f).background(${ends}))`] : []),
        ...staying(held.under),
        // Only what ends above the keyboard scrolls to the field that somebody writes in.
        `${names.content}(Modifier${isTyped ? '.imePadding()' : ''}.verticalScroll(rememberScrollState()).safeDrawingPadding()${ends ? `.background(${ground})` : ''})`,
        '// What moves up ends below the clock, as it ends below the bar of a browser.',
        `Spacer(Modifier.fillMaxWidth().windowInsetsTopHeight(WindowInsets.safeDrawing).background(${ground}))`,
        ...staying(held.over),
      ]),
    ]), '}', '',
    '/** The page by itself, for a screen that has a scroll and bars of its own. */', '@Composable', `fun ${names.content}(modifier: Modifier = Modifier) {`, ...indented(page([], 'modifier')), '}',
    ...parts.toReversed().flatMap(part => ['', '@Composable', `private fun ${part.on ? `${part.on}.${part.name}()` : `${part.name}(modifier: Modifier = Modifier)`} {`, ...indented(part.code), '}']), '',
    '@Preview(widthDp = 390, heightDp = 844)', '@Composable', `private fun ${names.preview}() = ${names.screen}()`,
  ]
  const inFile = (held: Code, uses = held) => { const imports = importsOf(uses); return written([`package ${pack}`, '', ...imports, ...(imports.length ? [''] : []), ...held]) }
  const files = new Map([[file, inFile(code)], ...groups.map(({ part, drawn }) => [homeOf(part), inFile(drawn.flatMap((one, i) => [...(i ? [''] : []), ...functionOf(one, tells)]))] as const), ['Theme.kt', inFile(theme.code())], ['DesignWords.kt', written(lettersFor(pack, screen.lang).trimEnd().split('\n'))], ['DesignViews.kt', written(viewsFor(pack, name).trimEnd().split('\n'))]])
  if (nodes.some(isChoice)) files.set('DesignLists.kt', written(listsFor(pack).trimEnd().split('\n')))
  const all = drawings.all().map(({ name, svg }) => {
    const { code, isLeftOut, lost: more } = vectorOf(name, svg), miss = (what: string, say: string) => lost.set(`${name} ${what}`, { in: 'Drawings.kt', what: `${name}: ${what}`, outcome: 'dropped', say })
    if (isLeftOut) miss('all of the drawing', 'It has more strokes than the code of an app can hold. Its place is there, and is empty.')
    for (const what of more) miss(what, 'A drawing of Android has nothing like it, and shows the rest.')
    return code
  })
  if (all.length) { const held = made('object Drawings', [], all.flatMap((one, i) => (i ? ['', ...one] : one))); files.set('Drawings.kt', inFile(['/** The drawings of this design. */', ...held, '', ...DRAWING], [...held, DRAWING_USES])) }
  return { files, fonts: theme.worn(), pictures: [...pictures], lost: [...lost.values()] }
}
