// The functions a script finds: the task spaces, their pages, and the files
// they hand out. Each is a request to the process that holds the browser.
import type { Json } from './errors.ts'
import type { Place } from './wire.ts'

export type Call = (place: Place, method: string, args: unknown[]) => Promise<Json | undefined>
interface Face { spaceId: number; label?: string; targetId?: string; openedBy?: string }
interface Row extends Face { title: string; url: string; active: boolean }
type Fields = { [key: string]: Json | undefined }

/** Code for the page, as text. A function takes one argument, which is written into the text. */
function source(code: unknown, argument: unknown): string {
  if (typeof code !== 'function' && argument === undefined) return String(code)
  return `(${String(code)})(${argument === undefined ? '' : JSON.stringify(argument)})`
}

class Page {
  readonly spaceId: number
  readonly label?: string
  readonly targetId?: string
  readonly openedBy?: string
  readonly mouse
  readonly keyboard
  readonly #ask: (method: string, ...args: unknown[]) => Promise<Json | undefined>
  readonly #call: Call

  constructor(call: Call, face: Face) {
    this.spaceId = face.spaceId
    if (face.label !== undefined) this.label = face.label
    if (face.targetId !== undefined) this.targetId = face.targetId
    if (face.openedBy !== undefined) this.openedBy = face.openedBy
    this.#call = call
    const place: Place = { on: 'page', space: face.spaceId, ...(face.label === undefined ? {} : { label: face.label }), ...(face.targetId === undefined ? {} : { targetId: face.targetId }) }
    const ask = this.#ask = (method, ...args) => call(place, method, args)
    this.mouse = {
      click: (x: number, y: number, options?: unknown) => ask('mouse.click', x, y, options),
      move: (x: number, y: number, options?: unknown) => ask('mouse.move', x, y, options),
      down: (options?: unknown) => ask('mouse.down', options),
      up: (options?: unknown) => ask('mouse.up', options),
      wheel: (x: number, y: number) => ask('mouse.wheel', x, y),
    }
    this.keyboard = {
      press: (key: string, options?: unknown) => ask('keyboard.press', key, options),
      down: (key: string) => ask('keyboard.down', key),
      up: (key: string) => ask('keyboard.up', key),
      type: (text: string, options?: unknown) => ask('keyboard.type', text, options),
      insertText: (text: string) => ask('keyboard.insertText', text),
      paste: (content: unknown) => ask('keyboard.paste', content),
    }
  }
  url() { return this.#ask('url') }
  title() { return this.#ask('title') }
  info() { return this.#ask('info') }
  events() { return this.#ask('events') }
  cdp(method: string, params?: unknown) { return this.#ask('cdp', method, params) }
  evaluate(code: unknown, argument?: unknown) { return this.#ask('evaluate', source(code, argument)) }
  fetch(url: string, options?: unknown) { return this.#ask('fetch', url, options) }
  goto(url: string, options?: unknown) { return this.#ask('goto', url, options) }
  reload(options?: unknown) { return this.#ask('reload', options) }
  snapshot(options?: unknown) { return this.#ask('snapshot', options) }
  screenshot(options?: unknown) { return this.#ask('screenshot', options) }
  click(selector: string, options?: unknown) { return this.#ask('click', selector, options) }
  dblclick(selector: string, options?: unknown) { return this.#ask('dblclick', selector, options) }
  hover(selector: string, options?: unknown) { return this.#ask('hover', selector, options) }
  dragAndDrop(selector: string, destination: string, options?: unknown) { return this.#ask('dragAndDrop', selector, destination, options) }
  fill(selector: string, text: string, options?: unknown) { return this.#ask('fill', selector, text, options) }
  focus(selector: string, options?: unknown) { return this.#ask('focus', selector, options) }
  press(selector: string, key: string, options?: unknown) { return this.#ask('press', selector, key, options) }
  selectOption(selector: string, selection: unknown, options?: unknown) { return this.#ask('selectOption', selector, selection, options) }
  setInputFiles(selector: string, paths: string | string[], options?: unknown) { return this.#ask('setInputFiles', selector, paths, options) }
  acceptDialog(text?: string) { return this.#ask('acceptDialog', text) }
  dismissDialog() { return this.#ask('dismissDialog') }
  waitForTimeout(ms: number) { return this.#ask('waitForTimeout', ms) }
  waitForLoadState(state?: string, options?: unknown) { return this.#ask('waitForLoadState', state, options) }
  waitForURL(url: string | RegExp, options?: unknown) { return this.#ask('waitForURL', url instanceof RegExp ? { source: url.source, flags: url.flags } : url, options) }
  waitForSelector(selector: string, options?: unknown) { return this.#ask('waitForSelector', selector, options) }
  waitForFunction(code: unknown, argument?: unknown, options?: unknown) { return this.#ask('waitForFunction', source(code, argument), options) }
  close() { return this.#ask('close') }

  async waitForFileChooser(options?: unknown) {
    const { handle, multiple } = await this.#ask('waitForFileChooser', options) as { handle: number; multiple: boolean }
    return { isMultiple: () => multiple, setFiles: (paths: string | string[]) => this.#call({ on: 'handle', handle }, 'setFiles', [paths]) }
  }
  async waitForEvent(event: string, options?: unknown) {
    const got = await this.#ask('waitForEvent', event, options) as Fields
    if (event !== 'download') return new Page(this.#call, got as unknown as Face)
    const { handle, url, suggestedFilename } = got as { handle: number; url: string; suggestedFilename: string }
    const ask = (method: string, ...args: unknown[]) => this.#call({ on: 'handle', handle }, method, args)
    return {
      url: () => url, suggestedFilename: () => suggestedFilename,
      saveAs: (path: string) => ask('saveAs', path), path: () => ask('path'), failure: () => ask('failure'), cancel: () => ask('cancel'), delete: () => ask('delete'),
    }
  }
}

class TaskSpace {
  readonly spaceId: number
  readonly name: string
  /** Who had control when this handle was made. */
  readonly ownership: string
  readonly #user: Face | undefined
  readonly #call: Call
  readonly #ask: (method: string, ...args: unknown[]) => Promise<Json | undefined>

  constructor(call: Call, face: { spaceId: number; name: string; ownership: string; userPage?: Face }) {
    this.spaceId = face.spaceId
    this.name = face.name
    this.ownership = face.ownership
    this.#user = face.userPage
    this.#call = call
    this.#ask = (method, ...args) => call({ on: 'space', space: face.spaceId }, method, args)
  }
  page(label: string) { return new Page(this.#call, { spaceId: this.spaceId, label }) }
  userPage() { return this.#user === undefined ? undefined : new Page(this.#call, this.#user) }
  async tabs() {
    return (await this.#ask('tabs') as unknown as Row[]).map(({ spaceId, ...row }) => ({ ...row, page: new Page(this.#call, { ...row, spaceId }) }))
  }
  async pages() { return (await this.tabs()).filter(tab => tab.label !== undefined).map(tab => tab.page) }
  async newPage() { return new Page(this.#call, await this.#ask('newPage') as unknown as Face) }
  async adopt(page: Page, options?: unknown) { return new Page(this.#call, await this.#ask('adopt', page.targetId, options) as unknown as Face) }
  async release(label: string) { return new Page(this.#call, await this.#ask('release', label) as unknown as Face) }
  cdp(method: string, params?: unknown) { return this.#ask('cdp', method, params) }
  handOff() { return this.#ask('handOff') }
  waitForControl(options?: unknown) { return this.#ask('waitForControl', options) }
  finish(options?: { keep?: string[] | 'all' }) { return this.#ask('finish', options?.keep ?? []) }
}

/** What a script finds in its global scope. */
export type Sdk = ReturnType<typeof sdk>
export function sdk(call: Call) {
  const ask = (method: string, ...args: unknown[]) => call({ on: 'browser' }, method, args)
  const space = async (method: string, ...args: unknown[]) => new TaskSpace(call, await ask(method, ...args) as unknown as { spaceId: number; name: string; ownership: string; userPage?: Face })
  return {
    taskSpace: (which: string | number, options?: unknown) => space('taskSpace', which, options),
    claimTaskSpace: (which: string | number) => space('claimTaskSpace', which),
    takeOverTaskSpace: (which: string | number) => space('takeOverTaskSpace', which),
    listTaskSpaces: () => ask('listTaskSpaces'),
    profiles: () => ask('profiles'),
  }
}
