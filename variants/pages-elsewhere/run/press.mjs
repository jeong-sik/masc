// Opens pages by their names in the engine's own browser, where no script of theirs runs, and presses and types there as a person
// does. A draft of what `flow` is to do, which also keeps everything that the browser tells meanwhile.
import { setTimeout as pause } from 'node:timers/promises'
import { startBrowser } from '../src/eyes/browser.ts'
import { emulate } from '../src/eyes/look.ts'
import { rest } from '../src/eyes/rest.ts'
import { findBrowser } from '../src/find-browser.ts'

export const HERE = 'http://sheet.invalid/'
const POLICY = "script-src 'none'"
const HEARD = ['Page.frameRequestedNavigation', 'Page.frameStartedNavigating', 'Page.frameStartedLoading', 'Page.frameNavigated', 'Page.navigatedWithinDocument', 'Page.frameStoppedLoading',
  'Page.windowOpen', 'Page.downloadWillBegin', 'Page.fileChooserOpened', 'Page.javascriptDialogOpening', 'Page.frameAttached', 'Target.attachedToTarget', 'Inspector.targetCrashed']
/** Says that a page is about to go somewhere. */
export const GOES = /^(frameRequestedNavigation|frameStartedNavigating|frameStartedLoading|navigatedWithinDocument|asked)/

export const HUNG = Symbol('hung')
/** What comes of a promise within so many ms. */
export const within = (ms, promise) => Promise.race([promise, pause(ms, HUNG, { ref: false })])

let program
export async function browser() { program ??= await findBrowser(undefined); return startBrowser(program) }

/** Runs in the page: where a finger would go to press this, and what lies on top there. */
function spotOf(selector) {
  const e = document.querySelector(selector), name = one => (one ? `${one.tagName.toLowerCase()}${one.id ? `#${one.id}` : ''}` : 'nothing')
  if (!e) return { none: 'is not there' }
  e.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })
  const boxes = [...e.getClientRects()].filter(r => r.width && r.height), r = boxes[0]
  if (!r) return { none: 'has no place on the page' }
  const x = (Math.max(0, r.left) + Math.min(innerWidth, r.right)) / 2, y = (Math.max(0, r.top) + Math.min(innerHeight, r.bottom)) / 2, top = document.elementFromPoint(x, y)
  const all = e.getBoundingClientRect(), middle = document.elementFromPoint(all.left + all.width / 2, all.top + all.height / 2)
  return { x, y, boxes: boxes.length, top: name(top), own: !!top && (e === top || e.contains(top)), middleIsOwn: !!middle && (e === middle || e.contains(middle)) }
}

/** Runs in the page: how it stands. */
function standing() {
  const name = e => (e ? `${e.tagName.toLowerCase()}${e.id ? `#${e.id}` : e.getAttribute('name') ? `[${e.getAttribute('name')}]` : ''}` : ''), all = q => [...document.querySelectorAll(q)].map(name)
  const held = document.activeElement
  return {
    at: location.href.replace('http://sheet.invalid/', ''), here: document.querySelector('[data-page]')?.getAttribute('data-page') ?? '',
    focus: held === document.body ? '' : name(held), ring: held?.matches(':focus-visible') ?? false, says: held?.validationMessage ?? '',
    wrong: all(':user-invalid'), unfit: all(':is(input, select, textarea):invalid'), open: all(':is(details, dialog)[open], :popover-open'),
    hover: all(':hover').at(-1) ?? '', aim: all(':target'), scroll: Math.round(scrollY), width: innerWidth,
    coarse: matchMedia('(pointer: coarse)').matches, dark: matchMedia('(prefers-color-scheme: dark)').matches, ran: document.documentElement.getAttribute('data-ran') ?? '',
  }
}

/** Pages by their names, and the one to begin with. `pages` is asked anew each time. */
export async function open(from, pages, start, frame) {
  const page = await from.open(), events = [], asked = []
  let began = performance.now()
  const note = (what, more = '') => { events.push({ ms: Math.round((performance.now() - began) * 10) / 10, what, more }) }
  const clear = () => { events.length = 0; asked.length = 0; began = performance.now() }
  for (const method of HEARD) page.on(method, p => { note(method.slice(method.indexOf('.') + 1), [p.url, p.frame?.url, p.reason, p.disposition, p.navigationType, p.windowName && `named ${p.windowName}`, p.mode, p.targetInfo?.type].filter(Boolean).join(' ').replaceAll(HERE, '')) })
  const loads = new Set()
  page.on('Page.lifecycleEvent', ({ name, loaderId }) => { if (name === 'load') loads.add(loaderId); if (['init', 'commit', 'load'].includes(name)) note(`lifecycle ${name}`, String(loaderId).slice(0, 5)) })
  page.on('Fetch.requestPaused', ({ requestId, request, resourceType }) => {
    const url = new URL(request.url), name = url.origin === new URL(HERE).origin && /^\/([a-z][a-z\d]*(?:-[a-z\d]+)*)\.html$/.exec(url.pathname)?.[1], html = resourceType === 'Document' && name ? pages.get(name) : undefined
    const line = `${request.method} ${request.url.replace(HERE, '')} ${resourceType}`
    if (!request.url.endsWith('favicon.ico')) { asked.push(`${html === undefined ? 'refused' : 'given'} ${line}`); note('asked', line) }
    void (html === undefined
      ? page.call('Fetch.failRequest', { requestId, errorReason: resourceType === 'Document' ? 'Aborted' : 'BlockedByClient' })
      : page.call('Fetch.fulfillRequest', { requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: 'text/html; charset=utf-8' }, { name: 'Content-Security-Policy', value: POLICY }], body: Buffer.from(html).toString('base64') })).catch(() => undefined)
  })
  await page.call('Page.enable')
  await page.call('Fetch.enable', { patterns: [{ urlPattern: '*' }] })
  await page.call('Page.setLifecycleEventsEnabled', { enabled: true })
  await emulate(page, frame)
  const { loaderId, errorText } = await page.call('Page.navigate', { url: `${HERE}${start}.html` })
  if (errorText) throw new Error(`${start} did not open: ${errorText}`)
  while (!loads.has(loaderId)) await page.once('Page.lifecycleEvent')

  const mouse = (type, x, y, more = {}) => page.call('Input.dispatchMouseEvent', { type, x, y, ...more })
  const ways = {
    async mouse(x, y) {
      await mouse('mouseMoved', x, y)
      await mouse('mousePressed', x, y, { button: 'left', buttons: 1, clickCount: 1 })
      await mouse('mouseReleased', x, y, { button: 'left', buttons: 0, clickCount: 1 })
    },
    async touch(x, y) {
      await page.call('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] })
      await page.call('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] })
    },
    async tap(x, y) { await page.call('Input.synthesizeTapGesture', { x: Math.round(x), y: Math.round(y), gestureSourceType: 'touch' }) },
  }
  const state = () => page.run(standing)
  return {
    page, events, asked, state, note, clear, call: page.call, loads,
    spot: selector => page.run(spotOf, selector),
    /** Presses in the middle of the first box of an element, and waits as long as it is told to. */
    async press(selector, { by = 'mouse', wait = 500, anyway = false } = {}) {
      const spot = await page.run(spotOf, selector)
      if (spot.none || (!spot.own && !anyway)) return { spot, pressed: false }
      clear()
      const done = await within(5000, ways[by](spot.x, spot.y))
      note('— the press is answered', done === HUNG ? 'NOT WITHIN 5 s' : '')
      // One round trip more: what the press set going in the page was told before this is.
      const round = await within(5000, page.call('Runtime.evaluate', { expression: '0' }).catch(problem => String(problem)))
      note('— a round trip', round === HUNG ? 'NOT WITHIN 5 s' : typeof round === 'string' ? round : '')
      if (wait) await pause(wait)
      return { spot, pressed: true, told: [...events], asked: [...asked] }
    },
    /** Lets go of the place that was pressed last, so that nothing is under a pointer. */
    leave: () => mouse('mouseMoved', -1, -1),
    async key(key, code = key, text) {
      await page.call('Input.dispatchKeyEvent', { type: text ? 'keyDown' : 'rawKeyDown', key, code, windowsVirtualKeyCode: { Enter: 13, Tab: 9, Escape: 27, Delete: 46, ArrowDown: 40 }[key] ?? 0, ...(text ? { text } : {}) })
      await page.call('Input.dispatchKeyEvent', { type: 'keyUp', key, code })
    },
    /** Puts the focus on a field, chooses all that stands in it, and writes over that. */
    async fill(selector, text) {
      const { result } = await page.call('Runtime.evaluate', { expression: `document.querySelector(${JSON.stringify(selector)})` })
      const focus = await page.call('DOM.focus', { objectId: result.objectId }).then(() => '', problem => problem.message)
      await page.run(() => { document.execCommand('selectAll') })
      await page.call('Input.insertText', { text })
      return focus
    },
    /** The whole of the page as the engine takes it, or only what a screen shows. */
    async shot(whole = true) {
      const { width, height } = await page.run(() => ({ width: innerWidth, height: Math.max(innerHeight, document.documentElement.scrollHeight) }))
      const { data } = await page.call('Page.captureScreenshot', { format: 'png', ...(whole ? { captureBeyondViewport: true, clip: { x: 0, y: 0, width, height: Math.min(height, 4000), scale: 1 } } : {}) })
      return Buffer.from(data, 'base64')
    },
    settle: () => page.run(rest),
    close: () => page.close(),
  }
}

export const tell = events => events.map(({ ms, what, more }) => `${ms} ${what}${more ? ` (${more})` : ''}`).join('\n      ')
