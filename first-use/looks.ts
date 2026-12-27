// The windows of the walk. One is the person's, in which everything is done. The
// others only look at the same address: light, and as a telephone shows it.
import { appendFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import type { BrowserContext, Locator, Page } from 'playwright'
import { clean, found, out, pictures, reason, say } from './journal.ts'
import { operatorKey, origin } from './masc.ts'

// The dashboard has Playwright among its packages. This folder has none.
const { chromium } = createRequire(join(import.meta.dirname, '../dashboard/package.json'))('playwright') as typeof import('playwright')

const WIDE = { viewport: { width: 1600, height: 1000 } }
const PHONE = { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true }
const OTHERS = { 'wide-light': { ...WIDE, theme: 'light' }, 'phone-dark': { ...PHONE, theme: 'dark' }, 'phone-light': { ...PHONE, theme: 'light' } }

const LONGEST_WAIT_MS = 20_000
const browser = await chromium.launch({ headless: true })
const trouble = join(out, 'browser.txt')
const told = new Set<string>()

/** What the page itself complains about. Each complaint once. */
function listen(page: Page, name: string): void {
  const note = (line: string) => {
    const bare = clean(line).slice(0, 500)
    if (told.has(bare)) return
    told.add(bare)
    appendFileSync(trouble, `${name}: ${bare}\n`)
  }
  page.on('pageerror', problem => { note(`throws ${problem.message}`) })
  page.on('console', message => { if (message.type() === 'error') note(`says ${message.text()}`) })
  page.on('response', response => { if (response.status() >= 400) note(`${response.status()} for ${response.request().method()} ${new URL(response.url()).pathname}`) })
}

async function open(name: string, { theme, ...looks }: { readonly viewport: { width: number; height: number }; readonly theme?: string }): Promise<Page> {
  const context: BrowserContext = await browser.newContext({ ...looks, locale: 'ko-KR', timezoneId: 'Asia/Seoul', acceptDownloads: true })
  if (theme) await context.addInitScript(chosen => {
    // An empty page has no storage, and says so with an error.
    if (location.protocol.startsWith('http')) localStorage.setItem('masc:user-prefs:v1', JSON.stringify({ theme: chosen }))
  }, theme)
  // Nothing that the dashboard shows may come from another machine.
  await context.route('**/*', route => new URL(route.request().url()).origin === origin || route.request().url().startsWith('data:') || route.request().url().startsWith('blob:')
    ? route.continue() : route.abort('blockedbyclient'))
  const page = await context.newPage()
  page.setDefaultTimeout(LONGEST_WAIT_MS)
  listen(page, name)
  return page
}

/** The person's window: wide, and with the looks that the dashboard has by itself. */
export const me = await open('wide-dark', WIDE)
let others: readonly (readonly [string, Page])[] = []

/** Signs a window in the short way, with the key that lies in the workspace. */
export async function signIn(page: Page): Promise<void> {
  const answer = await page.context().request.post(`${origin}/api/v1/auth/local-login`, { headers: { origin }, data: { key: operatorKey() }, maxRedirects: 0 })
  if (answer.status() >= 400) throw new Error(`a window cannot sign in: ${answer.status()}`)
}

export async function openOthers(): Promise<void> {
  others = await Promise.all(Object.entries(OTHERS).map(async ([name, looks]) => {
    const page = await open(name, looks)
    await signIn(page)
    return [name, page] as const
  }))
}

/** Opens an address of the dashboard in the person's window. */
export async function go(route: string): Promise<void> {
  const at = new URL(me.url())
  at.hash = route
  await me.goto(at.href)
}

const SETTLES_MS = 900
/** What comes in with letters and pictures is there, and what moves has come to rest. */
export async function settled(page: Page): Promise<void> {
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  await page.waitForTimeout(SETTLES_MS)
}

let count = 0
/** A picture of the person's window, and where it lies. With `everywhere` the other windows open the same address, and are pictured too. */
export async function picture(name: string, everywhere?: { readonly ready: (page: Page) => Locator }): Promise<string> {
  const number = String(++count).padStart(3, '0'), path = join(pictures, `${number}-${name}-wide-dark.png`)
  await settled(me)
  await me.screenshot({ path })
  if (!everywhere) return path
  const address = me.url()
  await Promise.all(others.map(async ([look, page]) => {
    try {
      await page.goto('about:blank')
      await page.goto(address)
      await everywhere.ready(page).filter({ visible: true }).first().waitFor()
    } catch (problem) { found(`${name}: the ${look} window does not show what the wide one shows (${reason(problem)})`) }
    await settled(page)
    await page.screenshot({ path: join(pictures, `${number}-${name}-${look}.png`) })
    const wider = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    if (wider > 0) found(`${name}: the ${look} window is ${wider} px wider than its screen`)
  }))
  return path
}

/** Opens a file from the disk, as somebody does who has no masc. It may ask nobody for anything. */
export async function openFile(file: string, name: string): Promise<void> {
  for (const { viewport } of [WIDE, PHONE]) {
    const context = await browser.newContext({ viewport }), page = await context.newPage()
    await context.route('**/*', route => {
      if (/^(file|data|blob):/.test(route.request().url())) return route.continue()
      found(`${name}: the file asks for ${route.request().url()}`)
      return route.abort('blockedbyclient')
    })
    listen(page, name)
    await page.goto(pathToFileURL(file).href)
    await settled(page)
    await page.screenshot({ path: join(pictures, `${String(++count).padStart(3, '0')}-${name}-${viewport.width}.png`), fullPage: true })
    await context.close()
  }
}

/** What is on the person's screen when a part breaks off, as a picture and as text. */
export async function broken(part: string): Promise<void> {
  const name = part.replaceAll(/\W+/g, '-').toLowerCase()
  await me.screenshot({ path: join(pictures, `x-${name}.png`) })
  appendFileSync(join(out, 'broken.txt'), `${part}\n${new URL(me.url()).hash}\n${await me.locator('body').innerText()}\n\n`)
}

/** Whether these words can be read now, on their own and not as a piece of others. */
export const reads = (words: string, within: Page | Locator = me): Promise<boolean> =>
  within.getByText(words, { exact: true }).filter({ visible: true }).first().isVisible()

/** A label that the guide names. When it is not there in time, that is a finding. */
export async function label(words: string, where: string, within: Page | Locator = me, patience = 5000): Promise<boolean> {
  const there = await within.getByText(words, { exact: true }).filter({ visible: true }).first().waitFor({ timeout: patience }).then(() => true, () => false)
  if (there) say(`  ok  「${words}」 is on the screen: ${where}`)
  else found(`the guide says 「${words}」, and it is not on the screen: ${where}`)
  return there
}

export const button = (name: string | RegExp, within: Page | Locator = me): Locator =>
  within.getByRole('button', typeof name === 'string' ? { name, exact: true } : { name }).filter({ visible: true }).first()

export const closeAll = (): Promise<void> => browser.close()
