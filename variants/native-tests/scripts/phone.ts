// Shows pages on the simulator of an iPhone as the SwiftUI screens that a
// release has for them, and tells how far everything stands from where the page
// has it. Nothing runs this by itself: it is for whoever changes how those
// screens are written. It needs a Mac with Xcode.
//
//   node scripts/phone.ts --out shown                    the pages in planted/ and in phone/
//   node scripts/phone.ts --out shown tasteful-bakery    one of them
//   node scripts/phone.ts --out shown mine.html          another, whose pictures and parts are in mine/
//   node scripts/phone.ts --out shown --ios 18.6         on an older iOS that Xcode has
//
// The folder holds for each page its files, what the compiler said of them
// (compiled.txt), the page and the screen as pictures (was.390.webp and
// is.390.png), what did not come along (lost.txt), and what stands elsewhere
// than on the page (compared.txt).
import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { cp, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, dirname, extname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import { componentsOf } from '../src/carry/components/part.ts'
import { laidOn, nativeOf, phoneAmong, SWIFT } from '../src/carry/native.ts'
import { handed, SVG } from '../src/carry/pictures.ts'
import { type Asset, dataUrl } from '../src/compose.ts'
import { crew, PAGES } from '../src/crew.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox } from '../src/eyes/layout.ts'
import type { Part } from '../src/expand.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import { typeFor } from '../src/native/code.ts'
import type { Screen } from '../src/native/screen.ts'
import { CATALOG } from '../src/native/swift/files.ts'
import { SCREEN_JSON } from '../src/native/tree.ts'
import { OTHER_WIDTHS } from '../src/native/widths.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    out: { type: 'string', default: 'shown' }, ios: { type: 'string', default: '' },
    browser: { type: 'string' }, fonts: { type: 'string', default: join(process.env['TMPDIR'] ?? '/tmp', 'design-fonts') },
  },
})
const stop = (why: string): never => { process.stderr.write(`${why}\n`); process.exit(1) }
const at = (path: string) => fileURLToPath(new URL(path, import.meta.url)), PHONE = phoneAmong([])!, WIDTHS = [PHONE.width, ...OTHER_WIDTHS].toSorted((a, b) => a - b), OLDEST = '18.0'
const TYPES: Readonly<Record<string, string>> = { '.jpg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp', '.avif': 'image/avif', '.svg': SVG }

const pagesIn = async (folder: string) => (await readdir(folder)).filter(file => file.endsWith('.html')).map(file => [basename(file, '.html'), join(folder, file)] as const)
const known = new Map((await Promise.all([at('./planted'), at('./phone')].map(pagesIn))).flat())
const pages = positionals.length ? positionals.map(name => [basename(name, '.html'), known.get(name) ?? (existsSync(name) ? name : stop(`there is no page ${name}`))] as const) : [...known]

/** What a program said. One that takes longer than so many minutes has gone wrong. */
const run = (minutes: number, program: string, ...given: readonly string[]) => new Promise<{ readonly isDone: boolean; readonly said: string }>(end =>
  execFile(program, given, { timeout: minutes * 60_000, killSignal: 'SIGKILL', maxBuffer: 2 ** 26 }, (wrong, out, err) => end({ isDone: !wrong, said: `${out}${err}` })))
async function must(minutes: number, program: string, ...given: readonly string[]): Promise<string> {
  const { isDone, said } = await run(minutes, program, ...given)
  if (!isDone) throw new Error(`${program} ${given.join(' ')} went wrong or took more than ${minutes} minutes: ${said}`)
  return said.trim()
}

// -- The phone. --

interface Runtime { readonly identifier: string; readonly version: string; readonly isAvailable: boolean; readonly supportedDeviceTypes: readonly { readonly name: string; readonly identifier: string }[] }
/** A new phone with the newest iOS, or with the one that was asked for. */
async function startPhone(): Promise<string> {
  const { runtimes } = JSON.parse(await must(5, 'xcrun', 'simctl', 'list', '--json', 'runtimes', 'iOS')) as { readonly runtimes: readonly Runtime[] }
  const has = runtimes.filter(one => one.isAvailable && `${one.version}.`.startsWith(values.ios && `${values.ios}.`)).toSorted((a, b) => a.version.localeCompare(b.version, 'en', { numeric: true })).at(-1)
  const kind = has?.supportedDeviceTypes.find(({ name }) => /^iPhone \d+$/.test(name))
  if (!has || !kind) throw new Error(`Xcode has no iOS ${values.ios}. This fetches one: xcodebuild -downloadPlatform iOS${values.ios && ` -buildVersion ${values.ios}`}`)
  const phone = await must(5, 'xcrun', 'simctl', 'create', 'Design', kind.identifier, has.identifier)
  await must(20, 'xcrun', 'simctl', 'bootstatus', phone, '-b')
  console.log(`${kind.name}, iOS ${has.version}`)
  return phone
}

// -- A page as an app that shows its screen. --

type Areas = Readonly<Record<string, Area>>
/** Of what is turned a phone tells the room that it takes then, and a page where it lay before, so that is left out. */
const areasIn = ({ mark, at: area, style, kids }: LayoutBox): Areas => (['transform', 'rotate', 'scale', 'translate'].some(move => style[move] !== undefined) ? {} : Object.assign(mark && area ? { [mark]: area } : {}, ...kids.map(kid => (isWords(kid) ? {} : areasIn(kid)))))
interface App { readonly name: string; readonly id: string; readonly folder: string; readonly was: Readonly<Record<string, Areas>> }

const out = values.out, made = await mkdtemp(join(tmpdir(), 'design-phone-'))
const program = await findBrowser(values.browser) ?? stop('no Chromium was found; name one with --browser')
const browser = await startBrowser(program), fonts = openFonts(values.fonts), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
async function put(file: string, data: string | Buffer): Promise<string> {
  await mkdir(dirname(file), { recursive: true })
  await writeFile(file, data)
  return file
}
/** What lies beside a page in a folder of its name: the parts that it is built from, and its pictures. */
async function besideOf(page: string): Promise<{ readonly parts: readonly Part[]; readonly assets: ReadonlyMap<string, Asset> }> {
  const folder = page.slice(0, -extname(page).length), files = existsSync(folder) ? (await readdir(folder)).toSorted() : [], isPart = (file: string) => extname(file) === '.html'
  const parts = await Promise.all(files.filter(isPart).map(async file => ({ name: basename(file, '.html'), html: await readFile(join(folder, file), 'utf8') })))
  return { parts, assets: new Map(await Promise.all(files.filter(file => !isPart(file)).map(async file => [file, { name: file, type: TYPES[extname(file)] ?? stop(`${file} is no picture`), data: await readFile(join(folder, file)) }] as const))) }
}

async function build(name: string, page: string, sdk: string): Promise<App | undefined> {
  const html = await readFile(page, 'utf8'), { parts, assets } = await besideOf(page), job = { html, lang: 'ko', foundation: undefined, parts, assets, frames: [] }, to = join(out, name), folder = join(made, name, 'Design.app'), id = `design.${name}`
  await fetcher.bring(wantedBy([html, ...parts.map(part => part.html)], new Map()))
  const laid = await laidOn(PHONE, frame => hand.layout(job, frame)), was: Record<string, Areas> = Object.fromEntries([PHONE.width, ...OTHER_WIDTHS].map((width, n) => [width, areasIn([laid.layout, ...laid.others][n]!)]))
  const { files, lost } = await nativeOf({
    name, phone: { ...laid, fonts: withCustomFound(fonts, []) }, source: { sheet: html, lang: job.lang, parts, components: componentsOf(parts, html).components }, values: undefined, tells: true,
    pictures: new Map([...assets.values()].map(({ name: file, type, data }) => [dataUrl(type, data), file])),
    svgs: new Map([...assets.values()].flatMap(one => (one.type === SVG ? [[one.name, handed(one.name, one).data.toString()] as const] : []))),
  })
  await put(join(to, `was.${PHONE.width}.webp`), (await hand.make({ ...job, frames: [PHONE] })).shown[0]!.picture)
  await put(join(to, 'lost.txt'), lost.map(({ in: file, what, outcome, say }) => `${file}: ${what}: ${outcome}. ${say}\n`).join(''))
  const swift: string[] = [at('./phone/check.swift')], { ground } = JSON.parse(String(files.get(SCREEN_JSON))) as Screen
  for (const [file, data] of files) {
    // It is an app here and no package.
    const written = await put(join(to, file), file.endsWith('.swift') ? String(data).replace('Bundle.module', 'Bundle.main') : data)
    if (file.startsWith(SWIFT) && file.endsWith('.swift')) swift.push(written)
    if (/^(fonts|pictures)\//.test(file)) await put(join(folder, basename(file)), data)
  }
  for (const { name: file, data } of assets.values()) await put(join(folder, file), data)
  swift.push(await put(join(to, SWIFT, 'main.swift'), `import SwiftUI\n\nlet content: @MainActor () -> AnyView = { AnyView(${typeFor(name)}Content()) }, ground = Color(0x${ground.slice(1).toUpperCase()})\nMainActor.assumeIsolated { _ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Delegate.self)) }\n`))
  const plist = await put(join(folder, 'Info.plist'), JSON.stringify({ CFBundleIdentifier: id, CFBundleExecutable: 'Design', CFBundleName: 'Design', CFBundlePackageType: 'APPL', CFBundleShortVersionString: '1', CFBundleVersion: '1', LSRequiresIPhoneOS: true, MinimumOSVersion: OLDEST, CFBundleSupportedPlatforms: ['iPhoneSimulator'], UILaunchScreen: {} }))
  await must(1, 'plutil', '-convert', 'xml1', plist)
  const catalog = join(to, SWIFT, CATALOG)
  if (existsSync(catalog)) await must(5, 'xcrun', 'actool', catalog, '--compile', folder, '--platform', 'iphonesimulator', '--minimum-deployment-target', OLDEST, '--target-device', 'iphone')
  const { isDone, said } = await run(10, 'xcrun', '--sdk', 'iphonesimulator', 'swiftc', '-sdk', sdk, '-target', `arm64-apple-ios${OLDEST}-simulator`, ...swift, '-o', join(folder, 'Design'))
  await put(join(to, 'compiled.txt'), said)
  return isDone ? { name, id, folder, was } : undefined
}

// -- What stands where. --

type Stood = readonly [x: number, y: number, w: number, h: number, isWide: 0 | 1, isHigh: 0 | 1]
const NEAR = 1, DOWN = 2, WORST = 12, shown = (all: readonly number[]) => all.map(n => n.toFixed(1)).join(' ')
/** How far one is from where it stands on the page and from how large it is there. A line of words that is only as wide as its letters is on the page as wide as what is around it, and nobody sees that: its letters begin, end or have their middle at the same place. The same goes for one that is only as high as they are. */
const offOf = (was: Area, [x, , w, h, isWide, isHigh]: Stood): number => {
  const [left, middle, right] = [was.x - x, was.x + was.w / 2 - x - w / 2, was.x + was.w - x - w].map(Math.abs) as [number, number, number]
  return Math.max(isHigh ? Math.abs(was.h - h) : 0, isWide ? Math.max(left, Math.abs(was.w - w)) : Math.min(left, middle, right))
}
/** How many boxes have the place across and the size that they have on the page, and which have not. */
function compared(was: App['was'], is: Readonly<Record<string, Readonly<Record<string, Stood>>>>): { readonly line: string; readonly text: string } {
  const widths = Object.entries(is).map(([width, boxes]) => {
    const pairs = Object.entries(boxes).flatMap(([mark, one]) => {
      const area = was[width]?.[mark], [x, y, w, h] = one
      return area ? [{ mark, off: offOf(area, one), down: Math.abs(area.y - y), text: `${shown([area.x, area.y, area.w, area.h])}  ->  ${shown([x, y, w, h])}` }] : []
    })
    const share = (some: readonly unknown[]) => `${Math.round((100 * some.length) / (pairs.length || 1))}%`
    return { width, says: `${share(pairs.filter(({ off }) => off <= NEAR))} of ${pairs.length}, ${share(pairs.filter(({ down }) => down <= DOWN))} down`, far: pairs.filter(({ off }) => off > NEAR).toSorted((a, b) => b.off - a.off).slice(0, WORST) }
  })
  return { line: widths.map(({ width, says }) => `${width}: ${says}`).join(' · '), text: widths.map(({ width, says, far }) => [`${width}: ${says}`, ...far.map(({ mark, text }) => `  ${mark}  ${text}`), ''].join('\n')).join('\n') }
}

async function show({ name, id, folder, was }: App, phone: string): Promise<string> {
  await must(4, 'xcrun', 'simctl', 'install', phone, folder)
  await must(4, 'xcrun', 'simctl', 'launch', '--console-pty', phone, id, ...WIDTHS.map(String))
  await cp(join(await must(1, 'xcrun', 'simctl', 'get_app_container', phone, id, 'data'), 'Documents'), join(out, name), { recursive: true })
  const { line, text } = compared(was, JSON.parse(await readFile(join(out, name, 'is.json'), 'utf8')) as Parameters<typeof compared>[1])
  await put(join(out, name, 'compared.txt'), text)
  return line
}

// The first one that asks for it on a new machine waits until Xcode is up.
const booting = startPhone(), sdk = await must(10, 'xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'), builders = crew(PAGES, async () => undefined, async () => undefined)
booting.catch(() => undefined)
let failed = 0
try {
  const apps = await Promise.all(pages.map(async ([name, page]) => ({ name, app: await builders.put(() => build(name, page, sdk)) }))), phone = await booting
  for (const { name, app } of apps) {
    const said = app ? await show(app, phone).catch((why: Error) => { failed += 1; return why.message }) : (failed += 1, 'does not compile: see compiled.txt')
    console.log(`${name}  ${said}`)
  }
} finally {
  await browser.close()
  await rm(made, { recursive: true, force: true })
  await booting.then(phone => run(5, 'xcrun', 'simctl', 'delete', phone), () => undefined)
}
process.exitCode = failed ? 1 : 0
