// The parts of a PowerPoint file, as ECMA-376-1 names them in 13.3, around the
// slides that somebody else has written: one theme, one master, one layout.
import { createHash } from 'node:crypto'
import { posix } from 'node:path'
import type { Parcel } from '../tar.ts'
import { roles, type Theme, themeXml, type Voice } from './theme.ts'
import { tag, text, whole, type Xml } from './xml.ts'
import { zip } from './zip.ts'

export interface Picture { readonly data: Buffer; readonly type: 'png' | 'jpeg' }
/** What a slide refers to beside itself. Each of these gives the name that its XML has for it. */
export interface Ties { picture(picture: Picture): string; link(address: string): string }
export interface Slide {
  readonly name: string
  readonly draw: (ties: Ties) => { readonly ground: Xml; readonly shapes: readonly Xml[] }
}
export interface Deck {
  readonly title: string
  /** In EMU, of which an inch has 914,400. All slides of a file have one size. */
  readonly width: number
  readonly height: number
  readonly lang: string
  readonly theme: Theme
  readonly slides: readonly Slide[]
}

const OFFICE = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships', PACKAGE = 'http://schemas.openxmlformats.org/package/2006'
const NAMES = { 'xmlns:a': 'http://schemas.openxmlformats.org/drawingml/2006/main', 'xmlns:r': OFFICE, 'xmlns:p': 'http://schemas.openxmlformats.org/presentationml/2006/main' }
const SLIDES = 'application/vnd.openxmlformats-officedocument.presentationml'

/** `to` is a file of this package, or an address outside of it. */
interface Tie { readonly kind: string; readonly to: string; readonly outside?: boolean }
interface Part { readonly path: string; readonly type: string; readonly xml: Xml; readonly ties?: readonly Tie[] }
const nameOf = (i: number) => `rId${i + 1}`

const tiesXml = (folder: string, ties: readonly Tie[]) => whole(tag('Relationships', { xmlns: `${PACKAGE}/relationships` },
  ...ties.map(({ kind, to, outside }, i) => tag('Relationship', { Id: nameOf(i), Type: kind.includes(':') ? kind : `${OFFICE}/${kind}`, Target: outside ? to : posix.relative(folder, to), TargetMode: outside ? 'External' : undefined }))))

/** Letters of this size and larger ones are kerned, in 1/100 pt. PowerPoint kerns none where nothing is said ([MS-OI29500] 2.1.1399). */
export const KERNED = 100

/** The shapes of a slide, in the order that they are painted. The first number belongs to the slide itself. */
const tree = (shapes: readonly Xml[]) => tag('p:spTree', {}, tag('p:nvGrpSpPr', {}, tag('p:cNvPr', { id: 1, name: '' }), tag('p:cNvGrpSpPr'), tag('p:nvPr')), tag('p:grpSpPr'), ...shapes)
const AS_MASTER = tag('p:clrMapOvr', {}, tag('a:masterClrMapping'))

/** The place of a title. A slide without one is still offered it when somebody adds a slide. */
const titlePlace = (lang: string, ...at: readonly Xml[]) => tag('p:sp', {},
  tag('p:nvSpPr', {}, tag('p:cNvPr', { id: 2, name: 'Title' }), tag('p:cNvSpPr', {}, tag('a:spLocks', { noGrp: 1 })), tag('p:nvPr', {}, tag('p:ph', { type: 'title' }))),
  tag('p:spPr', {}, ...at),
  tag('p:txBody', {}, tag('a:bodyPr'), tag('a:lstStyle'), tag('a:p', {}, tag('a:r', {}, tag('a:rPr', { lang }), tag('a:t', {}, text('Title'))))))

/** How words look that say nothing of themselves, such as those that somebody adds. */
const styled = (name: string, { size }: Voice, of: 'mj' | 'mn') => tag(name, {}, tag('a:lvl1pPr', {}, tag('a:defRPr', { sz: size, kern: KERNED },
  tag('a:solidFill', {}, tag('a:schemeClr', { val: 'tx1' })), tag('a:latin', { typeface: `+${of}-lt` }), tag('a:ea', { typeface: `+${of}-ea` }), tag('a:cs', { typeface: `+${of}-cs` }))))

function masterOf({ width, height, lang, theme }: Deck): Xml {
  const SIDE = 0.05, HIGH = 0.16, share = (n: number, of: number) => Math.round(n * of), same = ['accent1', 'accent2', 'accent3', 'accent4', 'accent5', 'accent6', 'hlink', 'folHlink'].map(place => [place, place] as const)
  const at = tag('a:xfrm', {}, tag('a:off', { x: share(SIDE, width), y: share(SIDE, height) }), tag('a:ext', { cx: share(1 - 2 * SIDE, width), cy: share(HIGH, height) }))
  return tag('p:sldMaster', NAMES,
    tag('p:cSld', {}, tag('p:bg', {}, tag('p:bgPr', {}, tag('a:solidFill', {}, tag('a:schemeClr', { val: 'bg1' })), tag('a:effectLst'))), tree([titlePlace(lang, at, tag('a:prstGeom', { prst: 'rect' }))])),
    tag('p:clrMap', { ...roles(theme.dark), ...Object.fromEntries(same) }), tag('p:sldLayoutIdLst', {}, tag('p:sldLayoutId', { id: 2_147_483_649, 'r:id': nameOf(0) })),
    tag('p:txStyles', {}, styled('p:titleStyle', theme.title, 'mj'), styled('p:bodyStyle', theme.text, 'mn'), styled('p:otherStyle', theme.text, 'mn')))
}

export function deck(made: Deck): Buffer {
  const { title, width, height, lang, theme, slides } = made, media = new Map<string, Parcel>(), LAYOUT = 'ppt/slideLayouts/slideLayout1.xml', MASTER = 'ppt/slideMasters/slideMaster1.xml', THEME = 'ppt/theme/theme1.xml', MAIN = 'ppt/presentation.xml', PROPS = 'ppt/presProps.xml', CORE = 'docProps/core.xml'
  const drawn = slides.map(({ name, draw }, i): Part => {
    const ties: Tie[] = [{ kind: 'slideLayout', to: LAYOUT }]
    const tied = (tie: Tie) => { const at = ties.findIndex(t => t.kind === tie.kind && t.to === tie.to); return nameOf(at < 0 ? ties.push(tie) - 1 : at) }
    const { ground, shapes } = draw({
      picture({ data, type }) {
        // A picture that stands in several places lies in the file once.
        const key = createHash('sha256').update(data).digest('hex'), file = media.get(key) ?? { name: `ppt/media/picture${media.size + 1}.${type}`, data }
        media.set(key, file)
        return tied({ kind: 'image', to: file.name })
      },
      link: address => tied({ kind: 'hyperlink', to: address, outside: true }),
    })
    return { path: `ppt/slides/slide${i + 1}.xml`, type: `${SLIDES}.slide+xml`, ties, xml: tag('p:sld', NAMES, tag('p:cSld', { name }, tag('p:bg', {}, tag('p:bgPr', {}, ground, tag('a:effectLst'))), tree(shapes)), AS_MASTER) }
  })
  // Without its last attribute PowerPoint makes pictures coarser as soon as somebody saves the file.
  const main = tag('p:presentation', { ...NAMES, autoCompressPictures: 0 },
    tag('p:sldMasterIdLst', {}, tag('p:sldMasterId', { id: 2_147_483_648, 'r:id': nameOf(0) })), tag('p:sldIdLst', {}, ...drawn.map((_, i) => tag('p:sldId', { id: 256 + i, 'r:id': nameOf(i + 1) }))),
    tag('p:sldSz', { cx: width, cy: height }), tag('p:notesSz', { cx: 6_858_000, cy: 9_144_000 }), styled('p:defaultTextStyle', theme.text, 'mn'))
  const parts: readonly Part[] = [
    { path: MAIN, type: `${SLIDES}.presentation.main+xml`, xml: main, ties: [{ kind: 'slideMaster', to: MASTER }, ...drawn.map(({ path }) => ({ kind: 'slide', to: path })), { kind: 'presProps', to: PROPS }, { kind: 'theme', to: THEME }] },
    { path: PROPS, type: `${SLIDES}.presProps+xml`, xml: tag('p:presentationPr', NAMES) },
    { path: THEME, type: 'application/vnd.openxmlformats-officedocument.theme+xml', xml: themeXml(theme) },
    { path: MASTER, type: `${SLIDES}.slideMaster+xml`, xml: masterOf(made), ties: [{ kind: 'slideLayout', to: LAYOUT }, { kind: 'theme', to: THEME }] },
    { path: LAYOUT, type: `${SLIDES}.slideLayout+xml`, xml: tag('p:sldLayout', { ...NAMES, type: 'titleOnly', preserve: 1 }, tag('p:cSld', { name: 'Title' }, tree([titlePlace(lang)])), AS_MASTER), ties: [{ kind: 'slideMaster', to: MASTER }] },
    ...drawn,
    { path: CORE, type: 'application/vnd.openxmlformats-package.core-properties+xml', xml: tag('cp:coreProperties', { 'xmlns:cp': `${PACKAGE}/metadata/core-properties`, 'xmlns:dc': 'http://purl.org/dc/elements/1.1/' }, tag('dc:title', {}, text(title))) },
  ]
  const types = tag('Types', { xmlns: `${PACKAGE}/content-types` },
    ...[['rels', 'application/vnd.openxmlformats-package.relationships+xml'], ['png', 'image/png'], ['jpeg', 'image/jpeg']].map(([Extension, ContentType]) => tag('Default', { Extension, ContentType })), ...parts.map(({ path, type }) => tag('Override', { PartName: `/${path}`, ContentType: type })))
  return zip([
    { name: '[Content_Types].xml', data: whole(types) },
    { name: '_rels/.rels', data: tiesXml('', [{ kind: 'officeDocument', to: MAIN }, { kind: `${PACKAGE}/relationships/metadata/core-properties`, to: CORE }]) },
    ...parts.flatMap(({ path, xml, ties }) => [{ name: path, data: whole(xml) }, ...(ties ? [{ name: `${posix.dirname(path)}/_rels/${posix.basename(path)}.rels`, data: tiesXml(posix.dirname(path), ties) }] : [])]),
    ...media.values(),
  ])
}
