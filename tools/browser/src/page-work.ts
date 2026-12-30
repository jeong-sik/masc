// What a script can do with a page. Every method answers what the contract
// says: a gesture answers a receipt, `{}` when nothing else happened, with the
// popups that it opened and the dialog that cut it short.
import { mkdir, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { type Frame, type Locator, type Page, errors } from 'playwright-core'
import { type Json, SdkError, held, reason, unresolved } from './errors.ts'
import { translate } from './selectors.ts'
import { contractSnapshot } from './snapshot.ts'
import type { Tab, Tabs } from './tab.ts'

/** How long an element may take to become usable, as `help("page.click")` of the contract says. */
const USABLE_MS = 3000
const WAIT_MS = 30_000
/** The limit that ego reports for a script in the page. */
const EVALUATE_MS = 15_000
const PROBE_MS = 1000
const POLL_MS = 100

interface Options { [key: string]: Json | undefined }
const options = (value: Json | undefined): Options => value !== null && typeof value === 'object' && !Array.isArray(value) ? value : {}
const text = (value: Json | undefined, name: string): string => { if (typeof value !== 'string') throw new SdkError(`${name} must be text`); return value }
const number = (value: Json | undefined, name: string): number => { if (typeof value !== 'number' || !Number.isFinite(value)) throw new SdkError(`${name} must be a number`); return value }
const time = (given: Options, otherwise: number) => given['timeout'] === undefined ? otherwise : number(given['timeout'], 'timeout')
/** The named options that were given, for a call that would take `undefined` for a value. */
const pick = (given: Options, names: readonly string[]) => Object.fromEntries(names.flatMap(name => given[name] === undefined ? [] : [[name, given[name]]]))
const CLICK = ['button', 'clickCount', 'delay', 'position', 'force', 'modifiers']

type Work = (tab: Tab, args: Json[], tabs: Tabs) => Promise<Json | undefined>

/** The one element that a target names. A role or a text that the page itself lacks is looked for in its frames. */
const one = (tab: Tab, method: string, written: string, timeout: number) => tab.unblocked(`page.${method}`, () => look(tab, method, written, timeout))
async function look(tab: Tab, method: string, written: string, timeout: number): Promise<Locator> {
  const { selector, ref } = translate(written)
  const failed = (why: string, kind: 'transient' | 'permanent') => unresolved(`page.${method} failed: ${why}`, kind)
  const count = (place: Page | Frame) => place.locator(selector).count().catch((error: unknown) => { throw failed(reason(error), 'permanent') })
  const choose = async (): Promise<Locator | undefined> => {
    if (ref) return await count(tab.page) === 1 ? tab.page.locator(selector) : undefined
    for (const place of [tab.page, ...tab.page.frames().filter(frame => frame !== tab.page.mainFrame())]) {
      const found = await count(place)
      if (found === 1) return place.locator(selector)
      if (found > 1) throw failed(`Selector ${written} matched ${found} elements`, 'permanent')
    }
    return undefined
  }
  const found = await choose()
  if (found) return found
  if (ref) throw failed(`Stale ref: ${written}; take a new snapshot`, 'permanent')
  await tab.page.locator(selector).first().waitFor({ state: 'attached', timeout }).catch((error: unknown) => {
    if (error instanceof errors.TimeoutError) return
    throw failed(reason(error), 'permanent')
  })
  const late = await choose()
  if (late) return late
  throw failed(`Selector ${written} matched no element within ${timeout}ms`, 'transient')
}

/** A gesture on an element. It is tried without the press first, so that a failure there says for certain that nothing was pressed. */
async function press(tab: Tab, tabs: Tabs, method: string, attempt: () => Promise<void>, act: () => Promise<void>): Promise<Json> {
  await tab.unblocked(`page.${method}`, attempt).catch((error: unknown) => {
    throw error instanceof SdkError ? error : unresolved(`page.${method} timed out: ${held(error)}`, 'transient')
  })
  return receipt(tab, tabs, `page.${method}`, act)
}

async function receipt(tab: Tab, tabs: Tabs, method: string, act: () => Promise<unknown>): Promise<Json> {
  tab.free(method)
  const before = tab.popups.length
  const done = await tab.untilDialog(act)
  const dialog = 'dialog' in done ? done.dialog : tab.dialog
  // A dialog stops the page that a popup would come from.
  const popups = dialog ? tab.popups.slice(before) : await tabs.popupsOf(tab, before)
  return {
    ...(popups.length === 0 ? {} : { popups: popups.flatMap(({ label, targetId }) => label === undefined ? [] : [{ label, targetId }]) }),
    ...(dialog === undefined ? {} : { dialog }),
  }
}

/** Runs source in the page. What it gives back goes over the wire, so what JSON has no word for comes back as nothing. */
async function evaluate(tab: Tab, source: string): Promise<Json | undefined> {
  const late = Promise.withResolvers<never>()
  const timer = setTimeout(() => { void stop(tab).then(late.reject) }, EVALUATE_MS)
  try { return await tab.unblocked('page.evaluate', () => Promise.race([tab.page.evaluate(source) as Promise<Json | undefined>, late.promise])) }
  finally { clearTimeout(timer) }
}
/** Ends a script that ran past its time. One that only waits lets the page go on, and nothing ends it but the page itself. */
async function stop(tab: Tab): Promise<SdkError> {
  const answers = () => tab.cdp.send('Runtime.evaluate', { expression: '1' }, { timeout: PROBE_MS }).then(() => true, () => false)
  const waits = await answers()
  if (!waits) await tab.cdp.send('Runtime.terminateExecution', undefined, { timeout: PROBE_MS }).catch(() => undefined)
  const pageResponsive = waits || await answers(), executionStopped = !waits && pageResponsive
  return new SdkError(`page.evaluate ran for more than ${EVALUATE_MS}ms`,
    { code: 'EGO_PAGE_EVALUATION_TIMED_OUT', timeoutMs: EVALUATE_MS, executionStopped, mayHaveLateEffects: !executionStopped, pageResponsive }, 'TimeoutError')
}

async function navigate(tab: Tab, method: string, given: Options, go: (waiting: { timeout: number; waitUntil: 'load' | 'domcontentloaded' | 'networkidle' | 'commit' }) => Promise<unknown>): Promise<undefined> {
  const timeout = time(given, WAIT_MS)
  const waitUntil = (given['waitUntil'] ?? 'load') as 'load' | 'domcontentloaded' | 'networkidle' | 'commit'
  let committed = false
  const moved = (frame: Frame) => { if (frame === tab.page.mainFrame()) committed = true }
  tab.page.on('framenavigated', moved)
  try { await tab.unblocked(`page.${method}`, () => go({ timeout, waitUntil })) }
  catch (error) {
    if (error instanceof SdkError) throw error
    if (!(error instanceof errors.TimeoutError)) throw new SdkError(`page.${method} failed: ${reason(error)}`)
    throw new SdkError(`page.${method} timed out after ${timeout}ms waiting for ${waitUntil}${committed ? `; navigation committed at "${tab.page.url()}"` : ''}`,
      { code: 'EGO_NAVIGATION_TIMEOUT', timeoutMs: timeout, committed, waitUntil, ...(committed ? { url: tab.page.url() } : {}) }, 'TimeoutError')
  } finally { tab.page.off('framenavigated', moved) }
  return undefined
}

async function waited(method: string, tab: Tab, timeout: number, what: string, wait: () => Promise<unknown>): Promise<void> {
  try { await tab.unblocked(`page.${method}`, wait) }
  catch (error) {
    if (error instanceof errors.TimeoutError) throw new SdkError(`page.${method} timed out after ${timeout}ms: ${what}`, { timeoutMs: timeout }, 'TimeoutError')
    throw error instanceof SdkError ? error : new SdkError(`page.${method} failed: ${reason(error)}`)
  }
}

interface View { x: number; y: number; width: number; height: number; ratio: number; pageWidth: number; pageHeight: number }
const VIEW = '({x: scrollX, y: scrollY, width: innerWidth, height: innerHeight, ratio: devicePixelRatio, pageWidth: document.documentElement.scrollWidth, pageHeight: document.documentElement.scrollHeight})'
const view = async (tab: Tab) => await evaluate(tab, VIEW) as unknown as View

/** Hands the page what a paste would, and types the text when the page leaves the paste to the browser. The person's clipboard stays as it is. */
async function paste(tab: Tab, content: { text: string; html?: string }): Promise<void> {
  let place: Frame = tab.page.mainFrame()
  for (const frame of tab.page.frames()) if (frame !== place && await frame.evaluate(() => document.hasFocus() && !/^i?frame$/i.test(document.activeElement?.tagName ?? '')).catch(() => false)) { place = frame; break }
  const left = await place.evaluate(({ text, html }) => {
    let at = document.activeElement
    while (at?.shadowRoot?.activeElement) at = at.shadowRoot.activeElement
    const clipboardData = new DataTransfer()
    clipboardData.setData('text/plain', text)
    if (html !== undefined) clipboardData.setData('text/html', html)
    return (at ?? document.body).dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true, composed: true }))
  }, content)
  if (left) await tab.page.keyboard.insertText(content.text)
}

interface Fetched { ok: boolean; status: number; statusText: string; url: string; headers: Record<string, string>; body: string }
async function fetchIn(tab: Tab, url: string, given: Options): Promise<Json> {
  const { saveAs, timeout, ...init } = given
  const limit = timeout === undefined ? undefined : number(timeout, 'timeout')
  const got = await tab.unblocked('page.fetch', () => tab.page.evaluate(async ({ url, init, limit, binary }) => {
    const answer = await fetch(url, { ...JSON.parse(init) as RequestInit, ...(limit === undefined ? {} : { signal: AbortSignal.timeout(limit) }) })
    const body = binary
      ? await new Response(answer.body).blob().then(blob => new Promise<string>((resolve, reject) => {
        const reader = new FileReader()
        reader.onload = () => { resolve(String(reader.result).replace(/^[^,]*,/, '')) }
        reader.onerror = () => { reject(reader.error ?? new Error('the body could not be read')) }
        reader.readAsDataURL(blob)
      }))
      : await answer.text()
    return { ok: answer.ok, status: answer.status, statusText: answer.statusText, url: answer.url, headers: Object.fromEntries(answer.headers), body }
  }, { url, init: JSON.stringify(init), limit, binary: saveAs !== undefined })) as Fetched
  if (saveAs === undefined) return got as unknown as Json
  const savedPath = text(saveAs, 'saveAs')
  await mkdir(dirname(savedPath), { recursive: true })
  await writeFile(savedPath, Buffer.from(got.body, 'base64'))
  const { body: _, ...metadata } = got
  return { ...metadata, savedPath }
}

export const pageWork: Record<string, Work> = {
  url: async tab => tab.page.url(),
  // The browser hears of a new title a little after the page has it, but knows
  // the last one also while a dialog or a busy script stops the page.
  title: async tab => {
    const seen = tab.dialog ? undefined : await Promise.race([tab.untilDialog(() => tab.page.title()), delay(PROBE_MS, undefined)])
    return seen !== undefined && 'value' in seen ? seen.value : (await tab.cdp.send('Target.getTargetInfo')).targetInfo.title
  },
  info: async tab => {
    if (tab.dialog) return { dialog: tab.dialog }
    const seen = await tab.untilDialog(() => tab.page.evaluate(`({url: location.href, title: document.title, w: innerWidth, h: innerHeight, sx: scrollX, sy: scrollY,
      pw: document.documentElement.scrollWidth, ph: document.documentElement.scrollHeight})`) as Promise<Json>)
    return 'dialog' in seen ? { dialog: seen.dialog } : seen.value
  },
  events: async tab => tab.drain(),
  cdp: async (tab, [method, params]) => {
    const name = text(method, 'method')
    // The contract hides console events until this is asked for. Here Runtime is off in this session until a script turns it on.
    if (name === 'egoAutomated.disable' || name === 'egoAutomated.enable') return {}
    return await tab.cdp.send(name as never, options(params) as never) as Json
  },

  evaluate: (tab, [source]) => evaluate(tab, text(source, 'source')),
  fetch: (tab, [url, given]) => fetchIn(tab, text(url, 'url'), options(given)),
  goto: (tab, [url, given]) => navigate(tab, 'goto', options(given), waiting => tab.page.goto(text(url, 'url'), waiting)),
  reload: (tab, [given]) => navigate(tab, 'reload', options(given), waiting => tab.page.reload(waiting)),
  waitForTimeout: async (tab, [ms]) => { await tab.page.waitForTimeout(number(ms, 'milliseconds')); return undefined },
  waitForLoadState: async (tab, [state, given]) => {
    const wanted = (state ?? 'load') as 'load' | 'domcontentloaded' | 'networkidle', timeout = time(options(given), WAIT_MS)
    await waited('waitForLoadState', tab, timeout, wanted, () => tab.page.waitForLoadState(wanted, { timeout }))
    return undefined
  },
  waitForURL: async (tab, [wanted, given]) => {
    const timeout = time(options(given), WAIT_MS), pattern = options(wanted)
    const matcher = typeof wanted === 'string' ? wanted : new RegExp(text(pattern['source'], 'source'), text(pattern['flags'] ?? '', 'flags'))
    await waited('waitForURL', tab, timeout, String(matcher), () => tab.page.waitForURL(matcher, { timeout, waitUntil: 'commit' }))
    return undefined
  },
  waitForSelector: async (tab, [selector, given]) => {
    const settings = options(given), timeout = time(settings, WAIT_MS), written = text(selector, 'selector')
    const state = (settings['state'] ?? 'visible') as 'attached' | 'detached' | 'visible' | 'hidden'
    await waited('waitForSelector', tab, timeout, written, () => tab.page.locator(translate(written).selector).first().waitFor({ state, timeout }))
    return undefined
  },
  waitForFunction: async (tab, [source, given]) => {
    const timeout = time(options(given), WAIT_MS)
    await waited('waitForFunction', tab, timeout, 'the condition did not come true', () => tab.page.waitForFunction(text(source, 'source'), undefined, { timeout, polling: POLL_MS }))
    return true
  },

  click: async (tab, [selector, given], tabs) => {
    const settings = options(given), timeout = time(settings, USABLE_MS), how = pick(settings, CLICK)
    const target = await one(tab, 'click', text(selector, 'selector'), timeout)
    return press(tab, tabs, 'click', () => target.click({ ...how, timeout, trial: true }), () => target.click({ ...how, timeout }))
  },
  dblclick: async (tab, [selector, given], tabs) => {
    const settings = options(given), timeout = time(settings, USABLE_MS), how = pick(settings, ['button', 'delay', 'position', 'force', 'modifiers'])
    const target = await one(tab, 'dblclick', text(selector, 'selector'), timeout)
    return press(tab, tabs, 'dblclick', () => target.dblclick({ ...how, timeout, trial: true }), () => target.dblclick({ ...how, timeout }))
  },
  hover: async (tab, [selector, given], tabs) => {
    const settings = options(given), timeout = time(settings, USABLE_MS), how = pick(settings, ['position', 'force', 'modifiers'])
    const target = await one(tab, 'hover', text(selector, 'selector'), timeout)
    return press(tab, tabs, 'hover', () => target.hover({ ...how, timeout, trial: true }), () => target.hover({ ...how, timeout }))
  },
  dragAndDrop: async (tab, [selector, destination, given], tabs) => {
    const settings = options(given), timeout = time(settings, USABLE_MS), how = pick(settings, ['sourcePosition', 'targetPosition', 'force'])
    const from = await one(tab, 'dragAndDrop', text(selector, 'selector'), timeout), to = await one(tab, 'dragAndDrop', text(destination, 'destination'), timeout)
    return press(tab, tabs, 'dragAndDrop', () => from.dragTo(to, { ...how, timeout, trial: true }), () => from.dragTo(to, { ...how, timeout }))
  },
  fill: async (tab, [selector, value, given], tabs) => {
    const timeout = time(options(given), USABLE_MS), target = await one(tab, 'fill', text(selector, 'selector'), timeout)
    return receipt(tab, tabs, 'page.fill', () => target.fill(text(value, 'text'), { timeout }))
  },
  focus: async (tab, [selector, given], tabs) => {
    const timeout = time(options(given), USABLE_MS), target = await one(tab, 'focus', text(selector, 'selector'), timeout)
    return receipt(tab, tabs, 'page.focus', () => target.focus({ timeout }))
  },
  press: async (tab, [selector, key, given], tabs) => {
    const settings = options(given), timeout = time(settings, USABLE_MS), target = await one(tab, 'press', text(selector, 'selector'), timeout)
    return receipt(tab, tabs, 'page.press', () => target.press(text(key, 'key'), { ...pick(settings, ['delay']), timeout }))
  },
  selectOption: async (tab, [selector, selection, given]) => {
    const timeout = time(options(given), USABLE_MS), target = await one(tab, 'selectOption', text(selector, 'selector'), timeout)
    return tab.unblocked('page.selectOption', () => target.selectOption((selection ?? null) as Parameters<Locator['selectOption']>[0], { timeout }))
  },
  setInputFiles: async (tab, [selector, paths, given], tabs) => {
    const timeout = time(options(given), USABLE_MS), target = await one(tab, 'setInputFiles', text(selector, 'selector'), timeout)
    return receipt(tab, tabs, 'page.setInputFiles', () => target.setInputFiles(paths as string[], { timeout }))
  },

  'mouse.click': (tab, [x, y, given], tabs) => receipt(tab, tabs, 'page.mouse.click', () => tab.page.mouse.click(number(x, 'x'), number(y, 'y'), pick(options(given), ['button', 'clickCount', 'delay']))),
  'mouse.move': (tab, [x, y, given], tabs) => receipt(tab, tabs, 'page.mouse.move', () => tab.page.mouse.move(number(x, 'x'), number(y, 'y'), pick(options(given), ['steps']))),
  'mouse.down': (tab, [given], tabs) => receipt(tab, tabs, 'page.mouse.down', () => tab.page.mouse.down(pick(options(given), ['button', 'clickCount']))),
  'mouse.up': (tab, [given], tabs) => receipt(tab, tabs, 'page.mouse.up', () => tab.page.mouse.up(pick(options(given), ['button', 'clickCount']))),
  'mouse.wheel': (tab, [x, y], tabs) => receipt(tab, tabs, 'page.mouse.wheel', () => tab.page.mouse.wheel(number(x, 'deltaX'), number(y, 'deltaY'))),
  'keyboard.press': (tab, [key, given], tabs) => receipt(tab, tabs, 'page.keyboard.press', () => tab.page.keyboard.press(text(key, 'key'), pick(options(given), ['delay']))),
  'keyboard.down': (tab, [key], tabs) => receipt(tab, tabs, 'page.keyboard.down', () => tab.page.keyboard.down(text(key, 'key'))),
  'keyboard.up': (tab, [key], tabs) => receipt(tab, tabs, 'page.keyboard.up', () => tab.page.keyboard.up(text(key, 'key'))),
  'keyboard.paste': (tab, [content], tabs) => {
    const given = typeof content === 'string' ? { text: content } : { text: text(options(content)['text'], 'text'), ...(options(content)['html'] === undefined ? {} : { html: text(options(content)['html'], 'html') }) }
    return receipt(tab, tabs, 'page.keyboard.paste', () => paste(tab, given))
  },
  // These two answer nothing. masc proves the end of raw typing from the page's own events (assets/browser/ego-type-window.js).
  'keyboard.type': async (tab, [value, given]) => { await tab.unblocked('page.keyboard.type', () => tab.page.keyboard.type(text(value, 'text'), pick(options(given), ['delay']))); return undefined },
  'keyboard.insertText': async (tab, [value]) => { await tab.unblocked('page.keyboard.insertText', () => tab.page.keyboard.insertText(text(value, 'text'))); return undefined },

  acceptDialog: (tab, [answer]) => tab.answer(true, answer === undefined || answer === null ? undefined : text(answer, 'promptText')),
  dismissDialog: tab => tab.answer(false),

  snapshot: async (tab, [given]) => {
    const settings = options(given), scope = settings['scope'] ?? 'only_within_viewport'
    const how = { mode: 'ai', boxes: true, timeout: WAIT_MS } as const
    if (scope === 'subtree') {
      const root = await one(tab, 'snapshot', text(settings['root'], 'root'), USABLE_MS)
      return contractSnapshot(await tab.unblocked('page.snapshot', () => root.ariaSnapshot(how)))
    }
    if (scope !== 'full_page' && scope !== 'only_within_viewport') throw new SdkError(`unknown snapshot scope ${JSON.stringify(scope)}`)
    const tree = await tab.unblocked('page.snapshot', () => tab.page.ariaSnapshot(how))
    return contractSnapshot(tree, scope === 'full_page' ? undefined : await view(tab))
  },
}

/** Writes a picture and answers its path. One point is one CSS pixel, which is what mouse.click counts in, unless the clip brings a scale of its own. */
export async function screenshot(tab: Tab, given: Json | undefined, scratch: string): Promise<string> {
  const settings = options(given), path = text(settings['path'] ?? join(scratch, `${crypto.randomUUID()}.png`), 'path')
  const { x, y, width, height, ratio, pageWidth, pageHeight } = await view(tab)
  const area = options(settings['clip']), clipped = settings['clip'] !== undefined, whole = settings['fullPage'] === true
  const clip = clipped
    ? { x: number(area['x'], 'x'), y: number(area['y'], 'y'), width: number(area['width'], 'width'), height: number(area['height'], 'height'), scale: area['scale'] === undefined ? 1 / ratio : number(area['scale'], 'scale') }
    : whole ? { x: 0, y: 0, width: pageWidth, height: pageHeight, scale: 1 / ratio } : { x, y, width, height, scale: 1 / ratio }
  const { data } = await tab.unblocked('page.screenshot', () => tab.cdp.send('Page.captureScreenshot', { format: 'png', clip, captureBeyondViewport: clipped || whole }))
  await mkdir(dirname(path), { recursive: true })
  await writeFile(path, Buffer.from(data, 'base64'))
  return path
}
