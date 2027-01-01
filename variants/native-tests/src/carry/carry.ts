// A design as files that live anywhere, without the studio.
import { createHash } from 'node:crypto'
import { type Asset, assetsIn, compose, dataUrl, withPictures } from '../compose.ts'
import { write } from '../cross.ts'
import type { Part } from '../expand.ts'
import type { WholeFonts } from '../fonts.ts'
import type { Foundation } from '../foundation.ts'
import { nameOf } from '../frames.ts'
import type { Loss } from '../loss.ts'
import { PACKAGE, packageFile } from '../native/swift/package.ts'
import { SCREEN_JSON } from '../native/tree.ts'
import { stillText } from '../still.ts'
import { partOf } from '../tree.ts'
import type { Values } from '../values.ts'
import { elementFile } from './components/element.ts'
import { asksIn, componentsOf, lossesOf, PAGE, scopeRootOf } from './components/part.ts'
import { reactFiles } from './components/react.ts'
import { fontsOf, handedOn } from './fonts.ts'
import { GUIDE, guide } from './guide.ts'
import { nativeOf, type Phone, SWIFT } from './native.ts'
import { pageCss } from './page.ts'
import { handed, picturesOf, SVG } from './pictures.ts'
import { inPixels } from './pixels.ts'
import { scopedCss } from './scope.ts'
import { SHEET, sheetFile } from './sheet.ts'
import { remIn } from './standing.ts'
import { type Kit, pageIn, startsOf } from './starts.ts'
import { FOUNDATION_CSS, foundationCss, GROUND_CSS, groundCss } from './styles.ts'
import { TAILWIND, tailwind } from './tailwind.ts'
import { inPath, type Parcel } from './tar.ts'
import { DARK_TOKENS, TOKENS, tokens } from './tokens.ts'
import { VERIFY, verifyFile } from './verify.ts'

export type { Parcel } from './tar.ts'

export interface Release {
  readonly name: string
  /** None for a draft that somebody takes without giving it out. */
  readonly version: string | undefined
  /** Where it came from and when somebody chose it, a line each. */
  readonly story: readonly string[]
  readonly lang: string
  readonly foundation: { readonly read: Foundation; readonly values: Values } | undefined
  /** None where nobody has written a page yet. Then the foundation goes out by itself. */
  readonly sheet: string | undefined
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  /** As the engine drew it, with everything inside: the page, or the specimen of the foundation where there is none. */
  readonly page: string
  readonly drawings: readonly { readonly frame: string; readonly picture: Buffer }[]
  /** What the code for apps is written from. None where there is no page. */
  readonly phone: Phone | undefined
}

/** What a release can be called, and its version. Both name files. */
export const NAME = /^[a-z][a-z\d]*(-[a-z\d]+)*$/, VERSION = /^\d+\.\d+\.\d+$/

/** Every file of a release stands in a folder of its name. A newer version takes the place of that folder, and what a site says of the files stays right. */
export async function carry(release: Release, fonts: WholeFonts): Promise<{ readonly files: readonly Parcel[]; readonly lost: readonly Loss[] }> {
  const { name, version, foundation, sheet = '', parts, page, lang } = release, design = version === undefined ? name : `${name} ${version}`, isPage = release.sheet !== undefined, drawn = isPage ? 'page.html' : 'specimen.html'
  if (!NAME.test(name)) throw new Error(`"${name}" cannot name a release; write it like slow-bread`)
  if (version !== undefined && !VERSION.test(version)) throw new Error(`"${version}" is not a version; write it like 1.0.0`)
  for (const part of parts) if (!NAME.test(part.name)) throw new Error(`"${part.name}" cannot name a part; write it like day-row`)
  const files = new Map<string, string | Buffer>(), takes = new Map<Kit, Set<string>>(), lost: Loss[] = [], story = release.story.map(line => line.replace(/\s+/g, ' ').trim())
  const taking = (kit: Kit, all: Iterable<string>): void => { takes.set(kit, new Set([...takes.get(kit) ?? [], ...all])) }
  /** Adds a file for these kinds of code. What is for none of them tells of the design, or is for whoever has another framework. */
  const add = (file: string, data: string | Buffer, ...kits: readonly Kit[]): void => { files.set(file, data); for (const kit of kits) taking(kit, [file]) }

  // Every picture is missed where there is none, those too whose name an attribute fills. A site can use a part that
  // the page has not, or give one less than the page does, so each stands by itself as well, with nothing given to it.
  const without = (html: string) => compose({ html, lang, css: '', parts, assets: new Map() }), { parts: { used }, missing, misplaced } = without(sheet)
  const asked = new Set([...missing, ...without(parts.map(p => `<${p.name}></${p.name}>`).join('')).missing])
  for (const what of asked) if (!release.assets.has(what)) lost.push({ in: 'pictures/', what, outcome: 'dropped', say: 'The design has no picture of that name, so there is none where it is asked for.' })
  // A part goes out as it was written, also with what no drawing shows.
  const shown = [...new Set([...asked, ...parts.flatMap(p => assetsIn(p.html))])].flatMap(asset => release.assets.get(asset) ?? [])
  const pictures = picturesOf(shown), from = (folder: string) => (asset: string) => { const file = pictures.get(asset); return file && `${folder}${file}` }
  const svgs = new Map<string, string>()
  for (const asset of shown) {
    const name = pictures.get(asset.name)!, { data, lost: left } = handed(`pictures/${name}`, asset)
    add(`pictures/${name}`, data, 'web', 'react')
    if (asset.type === SVG) svgs.set(name, data.toString())
    lost.push(...left)
  }

  const worn = await fontsOf(page, drawn, foundation?.values, fonts), styles: string[] = [], decided = foundation && { ...foundation, ...foundationCss(foundation, worn.rules('')) }
  for (const [file, data] of worn.files) add(file, data, 'web', 'react')
  if (foundation && decided) {
    const format = tokens(foundation), theme = tailwind(foundation)
    styles.push(GROUND_CSS, FOUNDATION_CSS)
    for (const [file, data] of [[FOUNDATION_CSS, decided.css], [GROUND_CSS, groundCss(foundation)], [TAILWIND, theme.css]] as const) add(file, data, 'web', 'react')
    add('foundation.txt', write(foundation.read))
    add(TOKENS, format.light)
    if (format.dark) add(DARK_TOKENS, format.dark)
    lost.push(...decided.lost, ...format.lost, ...theme.lost, ...foundation.read.unmeasurable.map(({ text, why }): Loss => ({ in: GUIDE, what: text, outcome: 'dropped', say: `No drawing was held to it: ${why}. It stands in foundation.txt as it was written.` })))
  } else if (worn.levelled.size) {
    styles.push('fonts.css')
    add('fonts.css', `${worn.rules('').join('\n')}\n`, 'web', 'react')
  }

  const { components, lost: undone } = componentsOf(parts, release.sheet, { design: name, lang }), rem = remIn(components), react = reactFiles(components, design, pictures, rem)
  // What is left out of them is told for their components.
  for (const part of parts) add(`parts/${part.name}.html`, stillText(part.html, partOf, asksIn(components)).text)
  for (const component of components.values()) {
    const { name: part, css } = component, root = scopeRootOf(component, components)
    if (component.element) add(`components/${part}.js`, elementFile(component, components, design, pictures), 'web')
    if (!css || part === PAGE) continue
    add(`components/${part}.css`, `${withPictures(css, from('../pictures/'))}\n`, 'web', ...(root ? [] : ['react' as const]))
    if (root) add(`components/${part}.scoped.css`, scopedCss(withPictures(rem === undefined ? css : inPixels(css, rem), from('../pictures/')), root), 'web', 'react')
  }
  for (const { file, text } of react.files) add(`components/${file}`, text, 'react')
  // Beside a part that is called page, the page has another name in React, and its styles go with it.
  const file = `components/${pageIn(react.called)}.css`, whole = pageCss(components, { design: name, file, faces: worn.rules('../'), foundation: decided, address: from('../pictures/') })
  if (whole) { add(file, whole.css, 'react'); lost.push(...whole.lost) }

  const inUse = parts.flatMap(p => (used.includes(p.name) ? components.get(p.name) ?? [] : []))
  const opens = sheetFile({
    sheet, lang, parts, components, address: from('pictures/'),
    styles: [...styles, ...inUse.flatMap(c => (c.css ? `components/${c.name}.css` : []))], scripts: inUse.flatMap(c => (c.element ? `components/${c.name}.js` : [])),
  })
  add(drawn, handedOn(page))
  if (isPage) add(SHEET, opens.page, 'web')
  const native = release.phone && await nativeOf({
    name, phone: release.phone, source: { sheet, lang, parts, components }, values: foundation?.values, pictures: new Map(shown.map(({ name: asset, type, data }) => [dataUrl(type, data), pictures.get(asset)!])), svgs,
  })
  if (isPage && !native) lost.push({ in: SCREEN_JSON, what: 'the page as code for apps', outcome: 'dropped', say: 'It has a size of its own, as a poster, a card or a slide has, and no app shows that as its screen.' })
  for (const [file, data] of native?.files ?? []) add(file, data)
  for (const [kit, all] of native?.takes ?? []) taking(kit, all)
  // Whoever builds the page for another toolkit has it before them as it looks on the phone that it is told for.
  const phone = release.phone && nameOf(release.phone.frame)
  for (const { frame, picture } of release.drawings) add(`drawings/${inPath(frame)}.webp`, picture, ...(frame === phone ? ['other' as const] : []))
  if (story.length) add('story.txt', `${story.join('\n')}\n`)

  lost.push(...lossesOf(opens.stilled, SHEET))
  for (const what of new Set(misplaced.map(({ tag, holder }) => (holder ? `${tag} in ${holder.tag}` : tag)))) lost.push({ in: SHEET, what, outcome: 'approximated', say: 'No markup can say this, so a browser that reads page.html moves it out, as in the drawings. A part that builds itself does put it there, and that can look another way.' })
  lost.push(...worn.lost, ...undone, ...react.lost, ...native?.lost ?? [])
  const list = 'release.json'
  add(VERIFY, verifyFile())
  if (native) add(PACKAGE, packageFile({ design: name, code: SWIFT, asks: native.asks, files: [...files.keys(), GUIDE, list] }))
  // Whoever takes one kind of code has the guide to it as well, and what that opens first.
  for (const kit of [...takes.keys()]) taking(kit, [GUIDE, drawn])
  const begins = { name, foundation: foundation?.read.name, components, called: react.called, apps: native, isTyped: native?.isTyped ?? false, isLinked: native?.isLinked ?? false, files: new Set([...files.keys(), list]), takes, address: from(`${name}/pictures/`) }, starts = startsOf(begins)
  add(GUIDE, guide({ ...begins, version, decided: foundation, starts, fonts: worn.levelled, lost }))
  const parcels = [...files].map(([file, data]) => ({ name: file, data: typeof data === 'string' ? Buffer.from(data) : data })).sort((a, b) => (a.name < b.name ? -1 : 1))
  const hashes = Object.fromEntries(parcels.map(({ name: file, data }) => [file, { sha256: createHash('sha256').update(data).digest('hex'), bytes: data.length }]))
  const all = [...parcels, { name: list, data: Buffer.from(`${JSON.stringify({ name, version, story, begin: starts, files: hashes, lost }, null, 2)}\n`) }]
  return { files: all.map(({ name: file, data }) => ({ name: `${name}/${file}`, data })), lost }
}
