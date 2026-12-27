// A release: a design as files that live anywhere, without the studio.
import { createHash } from 'node:crypto'
import { type Asset, assetsIn, compose, withPictures } from '../compose.ts'
import { write } from '../cross.ts'
import type { Part } from '../expand.ts'
import type { WholeFonts } from '../fonts.ts'
import type { Foundation } from '../foundation.ts'
import type { Loss } from '../loss.ts'
import { few } from '../few.ts'
import { flowOf } from '../leads.ts'
import { fileOf, NAME, pageIn } from '../page-name.ts'
import { still, stillText } from '../still.ts'
import { partOf, xmlOf } from '../tree.ts'
import type { Values } from '../values.ts'
import { elementFile } from './components/element.ts'
import { asksIn, componentsOf, lossesOf, PAGES_CSS, scopeRootOf, stylesOf } from './components/part.ts'
import { reactFiles } from './components/react.ts'
import { fontsOf, handedOn } from './fonts.ts'
import { GUIDE, guide } from './guide.ts'
import { scopedCss } from './scope.ts'
import { SHEET, sheetFile } from './sheet.ts'
import { FOUNDATION_CSS, foundationCss, GROUND_CSS, groundCss } from './styles.ts'
import { TAILWIND, tailwind } from './tailwind.ts'
import { inPath, type Parcel } from './tar.ts'
import { DARK_TOKENS, TOKENS, tokens } from './tokens.ts'
import { VERIFY, verifyFile } from './verify.ts'

export type { Parcel } from './tar.ts'

export interface Release {
  readonly name: string
  readonly version: string
  /** Where it came from and when somebody chose it, a line each. */
  readonly story: readonly string[]
  readonly lang: string
  readonly foundation: { readonly read: Foundation; readonly values: Values } | undefined
  /** None where nobody has written a page yet. Then the foundation goes out by itself. */
  readonly sheet: string | undefined
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  /** As the engine drew them, with everything inside: the page, which has no name, or each of those that the sheet names. The specimen of the foundation where there is none. */
  readonly pages: readonly { readonly name: string | undefined; readonly html: string }[]
  readonly drawings: readonly { readonly frame: string; readonly picture: Buffer }[]
}

/** What a release can be called, and its version. Both name files. */
export { NAME }
export const VERSION = /^\d+\.\d+\.\d+$/

const ENDINGS: Readonly<Record<string, readonly string[]>> = { 'image/jpeg': ['jpg', 'jpeg'], 'image/svg+xml': ['svg'] }
const LONGEST_NAME = 60
/** A file for every picture. Its ending is that of its type, since a page that lies on a disk has nothing else to go by. */
function picturesOf(pictures: readonly Asset[]): ReadonlyMap<string, string> {
  const taken = new Set<string>()
  return new Map(pictures.map(({ name, type }) => {
    const endings = ENDINGS[type] ?? [type.slice('image/'.length).replace(/\W/g, '-')], plain = name.split('/').map(folder => folder.replace(/^\.+/, '')).filter(Boolean).join('-').slice(0, LONGEST_NAME)
    let file = endings.some(e => plain.toLowerCase().endsWith(`.${e}`)) ? plain : `${plain}.${endings[0]}`
    // Many disks take Photo.jpg and photo.jpg for one file.
    while (taken.has(file.toLowerCase())) file = `other-${file}`
    taken.add(file.toLowerCase())
    return [name, file]
  }))
}

/** Every file of a release stands in a folder of its name. A newer version takes the place of that folder, and what a site says of the files stays right. */
export async function carry(release: Release, fonts: WholeFonts): Promise<{ readonly files: readonly Parcel[]; readonly lost: readonly Loss[] }> {
  const { name, version, foundation, sheet = '', parts, pages, lang } = release, design = `${name} ${version}`, isPage = release.sheet !== undefined
  const names = pages.flatMap(page => page.name ?? []), leavesAs = (page: string | undefined) => (isPage ? fileOf(page) : 'specimen.html')
  if (!NAME.test(name)) throw new Error(`"${name}" cannot name a release; write it like slow-bread`)
  if (!VERSION.test(version)) throw new Error(`"${version}" is not a version; write it like 1.0.0`)
  for (const part of parts) if (!NAME.test(part.name)) throw new Error(`"${part.name}" cannot name a part; write it like day-row`)
  const files = new Map<string, string | Buffer>(), lost: Loss[] = [], story = release.story.map(line => line.replace(/\s+/g, ' ').trim())

  // Every picture is missed where there is none, those too whose name an attribute fills. A site can use a part that
  // the page has not, or give one less than the page does, so each stands by itself as well, with nothing given to it.
  const without = (html: string, page?: string) => compose({ html, lang, css: '', parts, assets: new Map(), page: page === undefined ? undefined : { name: page, among: names } }), { parts: { used }, missing, misplaced } = without(sheet)
  const asked = new Set([...missing, ...without(parts.map(p => `<${p.name}></${p.name}>`).join('')).missing])
  for (const what of asked) if (!release.assets.has(what)) lost.push({ in: 'pictures/', what, outcome: 'dropped', say: 'The design has no picture of that name, so there is none where it is asked for.' })
  // A part goes out as it was written, also with what no drawing shows.
  const shown = [...new Set([...asked, ...parts.flatMap(p => assetsIn(p.html))])].flatMap(asset => release.assets.get(asset) ?? [])
  const pictures = picturesOf(shown), from = (folder: string) => (asset: string) => { const file = pictures.get(asset); return file && `${folder}${file}` }
  for (const { name: asset, type, data } of shown) {
    const file = `pictures/${pictures.get(asset)}`, drawing = type === 'image/svg+xml' ? partOf(data.toString('utf8')) : undefined, left = drawing ? lossesOf(still(drawing), file) : []
    // A drawing runs nothing as a picture, and somebody can open the file itself.
    files.set(file, drawing && left.length ? xmlOf(drawing) : data)
    lost.push(...left)
  }

  const worn = await fontsOf(pages.map(({ html }) => html), few(pages.map(page => leavesAs(page.name))), foundation?.values, fonts), styles: string[] = []
  for (const [file, data] of worn.files) files.set(file, data)
  if (foundation) {
    const css = foundationCss(foundation, worn.rules), format = tokens(foundation), theme = tailwind(foundation)
    styles.push(GROUND_CSS, FOUNDATION_CSS)
    files.set('foundation.txt', write(foundation.read)).set(FOUNDATION_CSS, css.css).set(GROUND_CSS, groundCss(foundation)).set(TOKENS, format.light).set(TAILWIND, theme.css)
    if (format.dark) files.set(DARK_TOKENS, format.dark)
    lost.push(...css.lost, ...format.lost, ...theme.lost)
  } else if (worn.rules.length) {
    styles.push('fonts.css')
    files.set('fonts.css', `${worn.rules.join('\n')}\n`)
  }

  const { components, lost: undone } = componentsOf(parts, release.sheet, names), react = reactFiles(components, design, pictures)
  // What is left out of them is told for their components.
  for (const part of parts) files.set(`parts/${part.name}.html`, stillText(part.html, partOf, asksIn(components)).text)
  for (const component of components.values()) {
    const { name: part, css } = component
    if (component.element) files.set(`components/${part}.js`, elementFile(component, components, design, pictures))
    if (!css) continue
    const file = stylesOf(component, react.called), said = withPictures(css, from(file === PAGES_CSS ? 'pictures/' : '../pictures/')), root = scopeRootOf(component, components)
    files.set(file, `${said}\n`)
    if (root) files.set(`components/${part}.scoped.css`, scopedCss(said, root))
  }
  for (const { file, text } of react.files) files.set(`components/${file}`, text)

  const inUse = parts.flatMap(p => (used.includes(p.name) ? components.get(p.name) ?? [] : []))
  // Each page is asked for where it leads, since a part on it can lead somewhere too.
  const leads = names.flatMap(page => without(sheet, page).leads), asking = names.filter(page => leads.some(lead => lead.by === 'form' && 'page' in lead && (pageIn(lead.at) ?? page) === page))
  if (asking.length) lost.push({ in: few(asking.map(leavesAs)), what: 'form', outcome: 'dropped', say: 'These files send nothing, so a form in them does not lead on. In a site it does, by the address that it has.' })

  const opens = sheetFile({
    sheet, lang, parts, components, address: from('pictures/'),
    styles: [...styles, ...inUse.flatMap(c => (c.css ? `components/${c.name}.css` : []))], scripts: inUse.flatMap(c => (c.element ? `components/${c.name}.js` : [])),
  })
  for (const page of pages) files.set(leavesAs(page.name), handedOn(page.html))
  if (isPage) files.set(SHEET, opens.page)
  for (const { frame, picture } of release.drawings) files.set(`drawings/${inPath(frame)}.webp`, picture)
  if (story.length) files.set('story.txt', `${story.join('\n')}\n`)

  lost.push(...lossesOf(opens.stilled, SHEET))
  for (const what of new Set(misplaced.map(({ tag, holder }) => (holder ? `${tag} in ${holder.tag}` : tag)))) lost.push({ in: SHEET, what, outcome: 'approximated', say: `No markup can say this, so a browser that reads ${names.length ? 'such a page' : 'page.html'} moves it out, as in the drawings. A part that builds itself does put it there, and that can look another way.` })
  lost.push(...worn.lost, ...undone, ...react.lost)
  const list = 'release.json'
  files.set(VERIFY, verifyFile())
  files.set(GUIDE, guide({ name, version, decided: foundation, components, called: react.called, flow: flowOf(names, leads), files: new Set([...files.keys(), list]), address: from(`${name}/pictures/`), lost }))
  const parcels = [...files].map(([file, data]) => ({ name: file, data: typeof data === 'string' ? Buffer.from(data) : data })).sort((a, b) => (a.name < b.name ? -1 : 1))
  const hashes = Object.fromEntries(parcels.map(({ name: file, data }) => [file, { sha256: createHash('sha256').update(data).digest('hex'), bytes: data.length }]))
  const whole = [...parcels, { name: list, data: Buffer.from(`${JSON.stringify({ name, version, story, files: hashes, lost }, null, 2)}\n`) }]
  return { files: whole.map(({ name: file, data }) => ({ name: `${name}/${file}`, data })), lost }
}
