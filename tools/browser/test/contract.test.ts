// What masc relies on when it drives a browser. See program.ts for running the
// same checks against ego.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { type Socket, createServer } from 'node:net'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { over, reach } from '../src/client.ts'
import type { Fields } from '../src/errors.ts'
import { findChromium } from '../src/place.ts'
import type { Message } from '../src/protocol.ts'
import { lines } from '../src/wire.ts'
import { type Program, type Site, program, site } from './program.ts'
import type { Page } from './sdk.ts'

let browser: Program, pages: Site
const SPACE = `masc contract ${process.pid}`
/** What the page /look saw of the browser it was in, by the word after its question mark. */
const looks = new Map<string, unknown>()
const button = (id: string, script = '', more = '') => `<button id="${id}" onclick="${script}" ${more}>${id}</button>`

/** The same pages as another site, which another process draws. */
const abroad = () => pages.at.replace('127.0.0.1', 'localhost')
/** The host of each request that came to a page which counts them. */
const reached: string[] = []
/** Longer than a snapshot waits for a frame. */
const BUSY_MS = 9_000

before(async () => {
  browser = await program()
  pages = await site({
    '/form': `<title>Form</title><h1>Sign up</h1><label>Name <input id="name"></label><select id="size"><option value="s">Small<option value="l">Large</select>
      ${button('save', "document.title = 'saved ' + document.querySelector('#name').value + ' ' + document.querySelector('#size').value")}
      <p class="row">first row ${button('one', "document.title = 'one'")}</p><p class="row">second row ${button('two', "document.title = 'two'")}</p>
      <a href="/next">Go on</a><iframe src="/inside" width="300" height="80"></iframe><div style="height:3000px"></div>${button('far')}`,
    '/inside': button('inner', "parent.document.title = 'inner'"),
    '/frames': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>frames</title><iframe title="abroad" src="${abroad()}/told" width="300" height="80"></iframe>
      <script>addEventListener('message', event => { document.title = event.data })</script>`) },
    '/told': button('told', "parent.postMessage('told by the frame', '*')"),
    '/parts': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>parts</title><iframe src="${abroad()}/crowd" width="300" height="80"></iframe><p>beside</p>${button('mine')}<button role="unheard">odd</button>`) },
    '/crowd': Array.from({ length: 400 }, (_, place) => button(`theirs${place}`)).join(''),
    '/hung': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>hung</title><p>around it</p>${button('outer')}<iframe src="${abroad()}/busy" width="300" height="80"></iframe>`) },
    '/busy': `<p>busy</p><script>addEventListener('load', () => { setTimeout(() => { for (const until = Date.now() + ${BUSY_MS}; Date.now() < until;); }, 50) })</script>`,
    '/next': '<title>Next</title><h1>Next page</h1>',
    '/linked': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>linked</title><p>First <a href="/next">go on</a>, then <a href="https://example.com/a?b=1">away</a>, <a href="#part">below</a> or <a href="#/route">by a route</a>.</p>
      <p style="display:none">not drawn</p><p style="visibility:hidden">held back <a href="/hidden">too</a></p><a href="/icon" aria-label="Settings"><svg width="9" height="9"></svg></a>
      <pre>if so:\n  indent</pre><table><tr><td>Lee</td><td><a href="/lee">open</a></td></tr></table><div id="host"></div>
      <iframe src="${abroad()}/secret?for=you" width="300" height="80"></iframe><script>document.querySelector('#host').attachShadow({ mode: 'open' }).innerHTML = '<p>in a shadow</p>'</script>`) },
    '/secret': '<p>words of another site</p>',
    '/sends': (_, response) => { response.writeHead(302, { location: `${abroad()}/reached?for=you` }).end() },
    '/sends-on': (_, response) => { response.writeHead(302, { location: '/sends' }).end() },
    '/drifts': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>drifts</title><p>still here</p><script>setTimeout(() => { location.href = '${abroad()}/reached' }, 200)</script>`) },
    '/posts': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>posts</title><form method="post" action="${abroad()}/reached"></form><script>document.forms[0].submit()</script>`) },
    '/pops': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>pops</title><script>window.open('${abroad()}/reached')</script>`) },
    '/sends-home': (_, response) => { response.writeHead(302, { location: `${abroad()}/worker/home` }).end() },
    '/embeds': (_, response) => { response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>embeds</title><iframe src="${abroad()}/reached" width="300" height="80"></iframe>`) },
    '/reached': ({ headers }, response) => { reached.push(String(headers.host)); response.setHeader('content-type', 'text/html'); response.end('<title>reached</title>') },
    '/worker/home': ({ headers }, response) => { reached.push(String(headers.host)); response.setHeader('content-type', 'text/html'); response.end(`<!doctype html><title>starting</title><script>
      navigator.serviceWorker.register('/worker/worker.js').then(() => navigator.serviceWorker.ready).then(() => { document.title = 'serves' })</script>`) },
    '/worker/worker.js': (_, response) => { response.setHeader('content-type', 'text/javascript'); response.end(`addEventListener('fetch', event => { event.respondWith(fetch('/reached').then(() => new Response('<title>from the worker</title>', { headers: { 'content-type': 'text/html' } }))) })`) },
    '/moves': '<title>moves</title><p>before it moves</p><script>setTimeout(() => { location.replace("/next") }, 150)</script>',
    '/rows': `<title>untouched</title><table>${['Lee', 'Kim', 'Park'].map(name => `<tr><td>${name}</td><td><button onclick="document.title = '${name}'">open</button></td></tr>`).join('')}</table>`,
    '/works': `<title>works</title>${button('more', "fetch('/late').then(answer => answer.text()).then(text => { document.title = text })")}<script>
      new Worker(URL.createObjectURL(new Blob(['onmessage = () => {}'], { type: 'text/javascript' }))); new Worker('/worker.js'); new SharedWorker('/worker.js')</script>`,
    '/worker.js': (_, response) => { response.setHeader('content-type', 'text/javascript'); response.end('onmessage = () => {}') },
    '/late': (_, response) => { setTimeout(() => { response.end('came late') }, 800) },
    '/covered': `<title>untouched</title>${button('under', "document.title = 'pressed'", 'style="position:absolute;left:0;top:0"')}
      <div id="veil" style="position:absolute;inset:0;background:#eee"></div>`,
    '/way': `<title>untouched</title><style>#menu, button { position: absolute } #list { display: none; position: absolute; left: 0; top: 100%; width: 500px; height: 400px; background: #ddd } #menu:hover #list { display: block }</style>
      <div style="height:3000px"></div><div style="position:absolute;left:0;top:700px">${button('start', '', 'style="left:300px;top:40px"')}<div id="menu" style="left:250px;top:70px;width:300px;height:180px">menu<div id="list"></div></div>
      ${button('end', "document.title = 'pressed'", 'style="left:350px;top:430px"')}</div><script>
      scrollTo(0, 700)
      window.trail = []; addEventListener('pointermove', event => { for (const { clientX: x, clientY: y } of event.getCoalescedEvents()) trail.push({ x, y, open: getComputedStyle(document.querySelector('#list')).display === 'block' }) }, true)</script>`,
    '/redraws': `<title>untouched</title>${button('start', '', 'style="position:absolute;left:10px;top:10px"')}
      <button id="end" style="position:absolute;left:400px;top:300px" onclick="document.title = 'pressed'" onmouseenter="this.innerHTML = '<b>over</b>'" onmouseleave="this.innerHTML = '<b>away</b>'"><b>away</b></button>`,
    '/leaves': `<title>leaves</title>${button('start', '', `style="position:absolute;left:10px;top:10px" onmouseleave="location.href = '/arrived'"`)}`,
    '/arrived': `<title>arrived</title>${button('all', "document.title = 'pressed'", 'style="position:absolute;inset:0;width:100%;height:100%"')}`,
    '/asks': `<title>untouched</title>${button('start', '', `style="position:absolute;left:10px;top:10px" onmouseleave="if (!window.asked) { window.asked = true; prompt('On the way?') }"`)}
      ${button('end', "document.title = 'pressed'", 'style="position:absolute;left:560px;top:330px"')}`,
    '/popup': `${button('open', "window.open('/next')")}<a id="blank" target="_blank" href="/file">file</a>`,
    '/dialog': `<title>before</title>${button('ask', "document.title = String(prompt('Your name?', 'nobody'))")}`,
    '/files': `<input id="one" type="file" onchange="document.title = this.files[0].name"><button id="pick" onclick="document.querySelector('#one').click()">pick</button><a id="get" href="/file">get</a>`,
    '/file': (_, response) => { response.writeHead(200, { 'content-type': 'application/octet-stream', 'content-disposition': 'attachment; filename="report.bin"' }).end(Buffer.from([0, 1, 2, 255])) },
    '/stuck': (_, response) => { response.writeHead(200, { 'content-type': 'text/html' }).write('<title>half</title><p>half a page') },
    '/keys': `<title></title><input id="box" autofocus><div id="rich" contenteditable></div><script>
      window.seen = []; for (const kind of ['keydown', 'paste']) addEventListener(kind, event => seen.push(kind === 'paste' ? 'paste ' + event.clipboardData.getData('text/plain') : event.key + ' ' + event.isTrusted), true)</script>`,
    '/seen': `<title>seen</title><script>
      window.seen = { webdriver: navigator.webdriver, own: Object.getOwnPropertyNames(navigator),
        left: Object.getOwnPropertyNames(window).filter(name => /playwright|puppeteer|webdriver|^__pw|^cdc_/i.test(name)) }</script>`,
    '/look': `<title>look</title><script type="module">
      const gl = document.createElement('canvas').getContext('webgl'), info = gl?.getExtension('WEBGL_debug_renderer_info')
      await fetch('/looked' + location.search, { method: 'POST', body: JSON.stringify({ webdriver: navigator.webdriver, userAgent: navigator.userAgent,
        brands: navigator.userAgentData.brands, platform: navigator.userAgentData.platform, languages: navigator.languages, plugins: [...navigator.plugins].map(plugin => plugin.name),
        chrome: Object.keys(window.chrome ?? {}), navigator: Object.getOwnPropertyNames(navigator), window: Object.getOwnPropertyNames(window).sort(),
        console: console.debug.toString(), notifications: (await navigator.permissions.query({ name: 'notifications' })).state, renderer: info ? gl.getParameter(info.UNMASKED_RENDERER_WEBGL) : null }) })
      document.title = 'looked'</script>`,
    '/looked': (request, response) => {
      let body = ''
      request.setEncoding('utf8').on('data', (chunk: string) => { body += chunk }).on('end', () => { looks.set((request.url ?? '').split('?')[1] ?? '', JSON.parse(body)); response.end() })
    },
    '/cookie': (request, response) => { response.setHeader('content-type', 'text/html'); response.setHeader('set-cookie', 'session=kept; Max-Age=3600; Path=/'); response.end(`<title>${request.headers.cookie ?? 'signed out'}</title>`) },
  })
})
after(async () => {
  try {
    await browser.script(async ({ listTaskSpaces, claimTaskSpace, taskSpace }, name) => {
      const row = (await listTaskSpaces() as { name: string; ownership: string }[]).find(space => space.name === name)
      if (row) await (row.ownership === 'user' ? await claimTaskSpace(name) : await taskSpace(name)).finish({ keep: [] })
    }, SPACE)
  } finally { pages.close(); await browser.end() }
})

/** Opens the path in the space's first page, and leaves nothing else open there. */
const visit = <A, T>(path: string, body: (page: Page, argument: A) => Promise<T>, argument: A) =>
  browser.script(new Function('sdk', '{name, url, argument}', `return (async () => {
    const task = await sdk.taskSpace(name)
    const open = (await task.tabs()).filter(tab => tab.label)
    const page = open[0]?.page ?? await task.newPage()
    for (const { page } of open.slice(1)) await page.close()
    await page.dismissDialog()
    await page.goto(url)
    return (${body.toString()})(page, argument)
  })()`) as never, { name: SPACE, url: pages.at + path, argument }) as Promise<T>

test('a space, its pages and their labels are there for the next script', async () => {
  const first = await browser.script(async ({ taskSpace }, { name, at }) => {
    const task = await taskSpace(name), page = await task.newPage(), second = await task.newPage()
    await page.goto(`${at}/form`); await second.goto(`${at}/next`)
    const title = (await task.tabs()).find(tab => tab.label === second.label)?.title
    return { id: task.spaceId, ownership: task.ownership, labels: [page.label, second.label], target: second.targetId, openedBy: page.openedBy, title }
  }, { name: SPACE, at: pages.at })
  assert.equal(first.ownership, 'agent')
  assert.equal(first.openedBy, 'agent')
  assert.equal(first.title, 'Next')
  assert.notEqual(first.labels[0], first.labels[1])
  const later = await browser.script(async ({ taskSpace }, { id, label }) => {
    const task = await taskSpace(id), page = task.page(label), rows = await task.tabs() as unknown as { label: string; title: string; targetId: string }[]
    const mine = rows.find(row => row.label === label)
    await page.close()
    return { name: task.name, title: await task.tabs().then(() => mine?.title), target: mine?.targetId, left: (await task.tabs()).length, before: rows.length }
  }, { id: first.id, label: first.labels[1] ?? '' })
  // The empty page that a space starts with is a tab here, and makes way for the first that is used.
  assert.deepEqual(later, { name: SPACE, title: 'Next', target: first.target, left: later.before - 1, before: browser.own ? 2 : 3 })
})

test('a snapshot shows what is in sight and its refs can be pressed', async () => {
  const seen = await visit('/form', async page => {
    const view = String(await page.snapshot()), whole = String(await page.snapshot({ scope: 'full_page' }))
    const ref = /@\d+(?= role:button\[name="save"\])/.exec(view)?.[0] ?? '', inner = /@\d+(?= role:button\[name="inner"\])/.exec(view)?.[0] ?? ''
    await page.fill('#name', 'Kim')
    await page.selectOption('#size', 'l')
    await page.click(ref)
    const saved = await page.title()
    await page.click(inner)
    return { view, whole, saved, inner: await page.title() }
  }, null)
  assert.equal(seen.saved, 'saved Kim l')
  assert.equal(seen.inner, 'inner')
  assert.match(seen.whole, /name="far"/)
  assert.doesNotMatch(seen.view, /name="far"/)
})

test('a frame of another site is read and pressed as well', async () => {
  const seen = await visit('/frames', async page => {
    const view = String(await page.snapshot())
    await page.click(/@\d+(?= role:button\[name="told"\])/.exec(view)?.[0] ?? '')
    await page.waitForFunction("document.title !== 'frames'")
    return { view, title: await page.title() }
  }, null)
  assert.match(seen.view, /iframe "abroad" @\d+/)
  assert.equal(seen.title, 'told by the frame')
})

test('a part of a page is read from the page itself, whatever a frame of another site numbers the same', async () => {
  const { whole, part } = await visit('/parts', async page => {
    const whole = String(await page.snapshot({ scope: 'full_page' })), ref = /@\d+(?= role:button\[name="mine"\])/.exec(whole)?.[0]
    return { whole, part: ref === undefined ? 'no ref' : String(await page.snapshot({ scope: 'subtree', root: ref })) }
  }, null)
  assert.match(whole, /theirs399/)
  assert.match(part, /mine/)
  assert.doesNotMatch(part, /theirs/)
  // A role that no browser knows leaves the element what it is.
  assert.match(whole, /@\d+ role:button\[name="odd"\]/)
})

test('a frame that does not answer is left out of the page', async () => {
  const read = await visit('/hung', async page => {
    await new Promise(done => setTimeout(done, 300))
    return String(await page.snapshot({ scope: 'full_page' }))
  }, null)
  assert.match(read, /around it/)
  assert.match(read, /outer/)
})

test('every form of target finds its element, also in a frame', async () => {
  const titles = await visit('/form', async page => {
    const seen: unknown[] = []
    for (const target of ['role:button[name="two"]', 'button:has-text("one")', 'xpath=//button[@id="two"]', 'loc=css:#one', 'text=two', '.row button >> nth=0', 'role:button[name="inner"]']) {
      await page.click(target)
      seen.push(await page.title())
    }
    await page.click('href:/next')
    await page.waitForURL('**/next')
    return [...seen, await page.title()]
  }, null)
  assert.deepEqual(titles, ['two', 'one', 'two', 'one', 'two', 'one', 'inner', 'Next'])
})

test('a target that cannot be pressed is refused, and says whether trying again can help', async () => {
  const refused = await visit('/covered', async (page, at) => {
    // At the end of the time the SDK names its own last request when that was still under way. That one can be tried again as well.
    const tried = async (target: string) => { try { await page.click(target, { timeout: 300 }); return 'pressed' } catch (error) { const { name, kind } = error as { name: string; kind?: string }; return name === 'CdpRequestTimeoutError' ? 'ElementResolutionError transient' : `${name} ${kind}` } }
    const covered = await tried('#under'), title = await page.title()
    await page.goto(`${at}/form`)
    return { covered, title, missing: await tried('#nowhere'), many: await tried('.row'), stale: await tried('@999') }
  }, pages.at)
  assert.deepEqual(refused, { covered: 'ElementResolutionError transient', title: 'untouched', missing: 'ElementResolutionError transient',
    many: 'ElementResolutionError permanent', stale: 'ElementResolutionError permanent' })
})

test('the mouse passes what lies between, and what opens on its way does not keep it from the target', async t => {
  if (!browser.own) { t.skip('ego lite sets the mouse down on the target'); return }
  const seen = await visit('/way', async page => {
    await page.click('#start')
    await page.evaluate('trail.splice(0).length')
    await page.click('#end')
    return { title: await page.title(), trail: await page.evaluate('trail') as { x: number; y: number; open: boolean }[] }
  }, null)
  const down = seen.trail.filter(({ y }) => y > 60 && y < 425), told = JSON.stringify(seen.trail)
  assert.equal(seen.title, 'pressed', told)
  assert.ok(down.length > 2 && down.every(({ y }, place) => place === 0 || y > (down[place - 1]?.y ?? 0)), `not a way down from one to the other: ${told}`)
  assert.ok(down.some(({ open }) => open), `the menu on the way did not open: ${told}`)
})

test('a button that draws itself anew under the mouse is pressed', async () => {
  assert.equal(await visit('/redraws', async page => { await page.click('#start'); await page.click('#end'); return page.title() }, null), 'pressed')
})

test('the mouse is not set down in a page that came while it moved', async t => {
  if (!browser.own) { t.skip('ego lite sets the mouse down on the target'); return }
  const seen = await visit('/leaves', async (page, url) => {
    await page.click('#start')
    const pressed = await page.mouse.click(560, 330).then(() => true, () => false)
    await page.waitForURL(url)
    await page.waitForLoadState()
    return { pressed, title: await page.title() }
  }, `${pages.at}/arrived`)
  assert.deepEqual(seen, { pressed: false, title: 'arrived' })
})

test('a dialog that opens on the way of the mouse keeps it from the target until it is answered', async t => {
  if (!browser.own) { t.skip('ego lite sets the mouse down on the target'); return }
  const seen = await visit('/asks', async page => {
    await page.click('#start')
    const receipt = await page.click('#end')
    await page.dismissDialog()
    const title = await page.title()
    await page.click('#end')
    return { receipt, title, after: await page.title() }
  }, null) as { receipt: { dialog?: { message: string } }; title: string; after: string }
  assert.deepEqual([seen.receipt.dialog?.message, seen.title, seen.after], ['On the way?', 'untouched', 'pressed'])
})

test('a press names the popup that it opened', async () => {
  const seen = await visit('/popup', async page => {
    const [popup, receipt] = await Promise.all([page.waitForEvent('popup', { timeout: 10_000 }), page.click('#open')])
    return { receipt, label: (popup as { label?: string }).label }
  }, null) as { receipt: { popups: { label: string; targetId: string }[] }; label?: string }
  const [popup, ...more] = seen.receipt.popups
  assert.deepEqual([popup?.label, typeof popup?.targetId, more], [seen.label, 'string', []])
})

test('a download that opens a tab of its own reaches the page that was pressed', async t => {
  if (!browser.own) { t.skip('ego lite does not tell the page of it'); return }
  assert.equal(await visit('/popup', async page => {
    const [download] = await Promise.all([page.waitForEvent('download', { timeout: 10_000 }), page.click('#blank')])
    return (download as { suggestedFilename(): string }).suggestedFilename()
  }, null), 'report.bin')
})

test('a dialog cuts a press short, stops the page and is answered', async () => {
  const seen = await visit('/dialog', async page => {
    const receipt = await page.click('#ask'), info = await page.info(), hover = await page.hover('#ask')
    const blocked = await page.evaluate('1').then(() => null, (error: { code?: string; dialog?: { type?: string } }) => ({ code: error.code, type: error.dialog?.type }))
    return { receipt, info, hover, blocked, answered: await page.acceptDialog('Kim'), title: await page.title(), again: await page.acceptDialog() }
  }, null) as { receipt: { dialog: { type: string; message: string; defaultPrompt: string } }; info: unknown; hover: unknown; blocked: unknown; answered: boolean; title: string; again: boolean }
  const { type, message, defaultPrompt } = seen.receipt.dialog
  assert.deepEqual({ type, message, defaultPrompt }, { type: 'prompt', message: 'Your name?', defaultPrompt: 'nobody' })
  assert.deepEqual([seen.info, seen.hover], [seen.receipt, seen.receipt])
  assert.deepEqual(seen.blocked, { code: 'EGO_PAGE_DIALOG_OPENED', type: 'prompt' })
  assert.deepEqual([seen.answered, seen.title, seen.again], [true, 'Kim', false])
})

test('a dialog that a script left open is there for the next one', async t => {
  const name = `${SPACE} left`
  const opened = await browser.script(async ({ taskSpace }, { name, url }) => {
    const page = await (await taskSpace(name)).newPage()
    await page.goto(url)
    return { label: page.label, receipt: await page.click('#ask') }
  }, { name, url: `${pages.at}/dialog` }) as { label: string; receipt: { dialog: { message: string } } }
  assert.equal(opened.receipt.dialog.message, 'Your name?')
  const next = await browser.script(async ({ taskSpace }, { name, label, own }) => {
    const task = await taskSpace(name), page = task.page(label), at = performance.now()
    const told = async (work: Promise<unknown>) => (await work as { dialog?: { message?: string } } | undefined)?.dialog?.message
    // ego lite waits here for a page that does not answer, and refuses the press after 15 seconds.
    const steps = own ? [await told(page.info()), await told(page.click('#ask')), await told(page.press('#ask', 'a')), await told(page.mouse.click(5, 5)), await told(page.keyboard.press('a'))] : []
    const took = performance.now() - at
    const answered = await page.acceptDialog('Lee'), title = await page.title(), after = await told(page.click('#ask'))
    await page.dismissDialog()
    await task.finish({ keep: [] })
    return { steps, took, answered, title, after }
  }, { name, label: opened.label, own: browser.own })
  assert.deepEqual([next.answered, next.title, next.after], [true, 'Lee', 'Your name?'])
  if (!browser.own) { t.diagnostic('only the answer: ego lite does not tell the next script of the dialog'); return }
  assert.deepEqual(next.steps, Array(5).fill('Your name?'))
  assert.ok(next.took < 2_000, `a page with a dialog kept the script for ${Math.round(next.took)}ms`)
})

test('files go into a page and come out of it', async () => {
  const up = join(browser.folder, 'up.txt'), other = join(browser.folder, 'other.txt'), down = join(browser.folder, 'down.bin'), fetched = join(browser.folder, 'deep/fetched.bin')
  await writeFile(up, 'up')
  await writeFile(other, 'other')
  const seen = await visit('/files', async (page, { up, other, down, fetched }) => {
    await page.setInputFiles('#one', up)
    const set = await page.title()
    const [chooser] = await Promise.all([page.waitForFileChooser({ timeout: 10_000 }), page.click('#pick')])
    await chooser.setFiles([other])
    const [download] = await Promise.all([page.waitForEvent('download', { timeout: 10_000 }), page.click('#get')])
    const file = download as unknown as { saveAs(path: string): Promise<void>; failure(): Promise<string | null> }
    await file.saveAs(down)
    const answer = await page.fetch('/file', { saveAs: fetched }) as { ok: boolean; savedPath: string; body?: string }
    return { set, chosen: await page.title(), multiple: chooser.isMultiple(), failure: await file.failure(), answer: [answer.ok, answer.savedPath, answer.body ?? null] }
  }, { up, other, down, fetched })
  assert.deepEqual(seen, { set: 'up.txt', chosen: 'other.txt', multiple: false, failure: null, answer: [true, fetched, null] })
  for (const file of [down, fetched]) assert.deepEqual([...await readFile(file)], [0, 1, 2, 255])
})

test('keys are real, text comes in and a paste carries its content', async () => {
  const seen = await visit('/keys', async page => {
    await page.focus('#box')
    const typed = await page.keyboard.type('ab'), receipt = await page.keyboard.press('Tab')
    await page.keyboard.insertText('한글')
    await page.keyboard.paste(' 붙임')
    return { typed: typed === undefined, receipt, box: await page.evaluate("document.querySelector('#box').value"), rich: await page.evaluate("document.querySelector('#rich').textContent"), events: await page.evaluate('seen') }
  }, null) as { typed: boolean; receipt: unknown; box: string; rich: string; events: string[] }
  assert.deepEqual([seen.typed, seen.receipt, seen.box], [true, {}, 'ab'])
  assert.equal(seen.rich.replaceAll('\u00a0', ' '), '한글 붙임')
  assert.ok(seen.events.includes('a true') && seen.events.includes('paste  붙임'), seen.events.join(', '))
})

test('a site is not told that a program drives the browser', async () => {
  // The page looks by itself, before a script asks it for anything.
  assert.deepEqual(await visit('/seen', async page => page.evaluate('window.seen'), null), { webdriver: false, own: [], left: [] })
})

test('a site cannot tell by its console that a program listens', async t => {
  // A program that listens to the console has every value of it written out, which a page sees by the clock.
  const seen = await visit('/next', async page => {
    const time = () => page.evaluate(`(() => {
      const big = Array.from({ length: 60 }, (_, row) => Object.fromEntries(Array.from({ length: 40 }, (_, cell) => ['cell' + cell, 'value ' + row + ' ' + cell]))), times = []
      for (let turn = 0; turn < 20; turn++) { const start = performance.now(); for (let line = 0; line < 20; line++) console.table(big); times.push(performance.now() - start) }
      return Math.min(...times)
    })()`)
    const quiet = await time()
    await page.cdp('Runtime.enable')
    const hidden = await time()
    await page.cdp('egoAutomated.disable')
    const heard = await time()
    await page.cdp('egoAutomated.enable')
    const again = await time()
    return { quiet, hidden, heard, again }
  }, null)
  const said = JSON.stringify(seen)
  t.diagnostic(`ms as a Keeper leaves the page, with Runtime on, with nothing hidden, and hidden again: ${said}`)
  for (const time of [seen.quiet, seen.hidden, seen.again] as number[]) assert.ok(Number(seen.heard) > 1 && Number(seen.heard) > 5 * time, said)
})

test('scripts at work at the same time keep to their own pages', async () => {
  const work = (name: string, path: string) => browser.script(async ({ taskSpace }, { name, at, path }) => {
    const task = await taskSpace(name), page = await task.newPage()
    await page.goto(`${at}/form`)
    await page.events()
    const seen: unknown[] = []
    for (const id of ['one', 'two', 'one', 'two']) { await page.click(`#${id}`); seen.push(await page.title()) }
    await page.evaluate(`fetch('${path}').then(answer => answer.status)`)
    const asked = (await page.events() as { method: string; params: { request?: { url: string } } }[]).flatMap(event => event.method === 'Network.requestWillBeSent' ? [new URL(event.params.request?.url ?? '').pathname] : [])
    await task.finish({ keep: [] })
    return { seen, asked }
  }, { name, at: pages.at, path })
  const seen = ['one', 'two', 'one', 'two']
  assert.deepEqual(await Promise.all([work(`${SPACE} left`, '/left'), work(`${SPACE} right`, '/right')]), [{ seen, asked: ['/left'] }, { seen, asked: ['/right'] }])
})

test('a site sees the browser that the person signed in with', async t => {
  if (!browser.own || !browser.shown) { t.skip('compares the window of a Keeper with an ordinary one'); return }
  await visit('/look?keeper', async page => { await page.waitForFunction("document.title === 'looked'") }, null)
  // As `masc-browser login` starts it, on a profile of its own.
  const person = spawn(await findChromium(), [`--user-data-dir=${join(browser.folder, 'person')}`, '--no-first-run', '--no-default-browser-check', `${pages.at}/look?person`], { stdio: 'ignore' })
  const ended = new Promise(resolve => { person.once('exit', resolve) })
  try {
    for (let tries = 0; !looks.has('person') && tries < 300; tries++) await pause(100)
  } finally { person.kill(); await ended }
  assert.ok(looks.has('person'), 'the ordinary window did not open the page')
  assert.deepEqual(looks.get('keeper'), looks.get('person'))
})

test('a border marks the page that a script works in and an arrow its mouse, also when a person zoomed it, and neither is in a picture that the script takes', async t => {
  if (!browser.own || !browser.shown) { t.skip('looks at the window of a Keeper'); return }
  const look = async (page: Page, at: string) => {
    const places = { mouse: [200, 150], before: [400, 260] }
    /** What a picture has of the signs: the sides with the colour of the border, and the places of the mouse that an arrow of it points to. */
    const signs = (data: unknown) => page.evaluate(`(async () => {
      const image = new Image()
      image.src = 'data:image/png;base64,${String(data)}'
      await image.decode()
      const { width, height } = image, look = new OffscreenCanvas(width, height).getContext('2d')
      look.drawImage(image, 0, 0)
      const marked = (...part) => { const { data } = look.getImageData(...part); for (let i = 0; i < data.length; i += 4) if (data[i] > 200 && data[i + 1] > 80 && data[i + 1] < 180 && data[i + 2] < 90) return true; return false }
      const near = ([x, y], gap) => marked(...[x + gap, y + gap].map(place => Math.round(place * width / innerWidth)), 1, 1)
      const pointed = place => near(place, 7) && !near(place, -3)
      const x = Math.floor(width / 2), y = Math.floor(height / 2)
      return [...Object.entries({ left: [0, y, 8, 1], right: [width - 8, y, 8, 1], bottom: [x, height - 8, 1, 8] }).filter(([, part]) => marked(...part)), ...(near([innerWidth / 2, 4], 0) ? [['top']] : []),
        ...Object.entries(${JSON.stringify(places)}).filter(([, place]) => pointed(place))].map(([sign]) => sign).join(' ')
    })()`)
    const sides = 'left right bottom top'
    /** What the window shows, which is not what a picture of the script shows: waits for what is wanted, and says the last it saw. */
    const window = async (wanted = `${sides} mouse`) => {
      let last: unknown = 'no frame'
      await page.events()
      await page.cdp('Page.startScreencast', { format: 'png' })
      for (let tries = 0; tries < 60 && last !== wanted; tries++) {
        await new Promise(resolve => { setTimeout(resolve, 100) })
        for (const { method, params } of await page.events() as { method: string; params: { data: string; sessionId: number } }[]) if (method === 'Page.screencastFrame') {
          last = await signs(params.data)
          await page.cdp('Page.screencastFrameAck', { sessionId: params.sessionId })
        }
      }
      await page.cdp('Page.stopScreencast')
      return last
    }
    const picture = async () => signs((await page.cdp('Page.captureScreenshot', { format: 'png' }) as { data: string }).data)
    for (const [x, y] of [places.before, places.mouse] as [number, number][]) await page.mouse.move(x, y)
    const first = await window(), taken = await picture(), after = await window()
    await page.goto(`${at}/arrived`)
    const moved = await window()
    // The button is as large as the page, so this presses the part of it that the bar covers.
    await page.mouse.click(200, 4)
    const pressed = await page.title()
    // Something comes over the target while the mouse is on its way, and stays: the mouse leaves the page.
    await page.evaluate(`document.body.insertAdjacentHTML('beforeend', '<div id="over" style="position:fixed;inset:0;display:none"></div>'); addEventListener('mousemove', ({ clientX }) => { if (clientX > 210) over.style.display = 'block' })`)
    const refused = await page.mouse.move(400, 260).then(() => false, () => true), gone = await window(sides)
    await page.evaluate('over.remove()')
    await page.mouse.move(200, 150)
    await page.cdp('Emulation.setDeviceMetricsOverride', { width: 0, height: 0, deviceScaleFactor: 2, mobile: false })
    return { first, taken, after, moved, pressed, refused, gone, dense: await window(), takenDense: await picture() }
  }
  const sides = 'left right bottom top', all = `${sides} mouse`, expected = { first: all, taken: '', after: all, moved: all, pressed: 'pressed', refused: true, gone: sides, dense: all, takenDense: '' }
  assert.deepEqual(await visit('/next', look, pages.at), expected)
  const { ask, close } = await tags(SPACE)
  /** Chrome keeps it for the site. */
  const zoom = (factor: number) => ask(`chrome.tabGroups.query({ title: ${JSON.stringify(SPACE)} }).then(([group]) => chrome.tabs.query({ groupId: group.id })).then(async ([tab]) => { await chrome.tabs.setZoom(tab.id, ${factor}); return chrome.tabs.getZoom(tab.id) })`)
  try {
    assert.equal(await zoom(1.5), 1.5)
    assert.deepEqual(await visit('/next', look, pages.at), expected)
  } finally {
    // 0 is what it was.
    await zoom(0)
    await close()
  }
})

/** The colours of the tab groups that have the name, read where the browser makes them. Works in a space of its own, on this process's own line to the browser. */
async function tags(name: string): Promise<{ until: (wanted: string) => Promise<unknown>; now: () => Promise<unknown>; ask: (expression: string) => Promise<unknown>; send: (method: string, params: Fields, sessionId?: string) => Promise<Fields>; close: () => Promise<void> }> {
  const line = over(await reach(join(browser.folder, 'home', 's')) ?? assert.fail('no browser runs'))
  const waiting = new Map<number, (answer: Message) => void>()
  line.hear(told => { if ('cdp' in told) waiting.get(told.cdp.id ?? 0)?.(told.cdp) })
  const send = (method: string, params: Fields, sessionId?: string) => new Promise<Fields>((resolve, reject) => {
    const id = waiting.size + 1
    waiting.set(id, ({ result, error }) => { if (error) reject(new Error(`${method}: ${error.message}`)); else resolve(result ?? {}) })
    line.speak(JSON.stringify({ id, method, params, ...(sessionId === undefined ? {} : { sessionId }) }))
  })
  const { id } = await line.call('createTaskSpace', [`${name} looks on`]) as { id: number }
  await line.call('useTaskSpace', [id])
  const { targetInfos } = await send('Target.getTargets', {}) as unknown as { targetInfos: { targetId: string; type: string; url: string }[] }
  const worker = targetInfos.find(({ type, url }) => type === 'service_worker' && url.startsWith('chrome-extension://') && url.endsWith('/worker.js')) ?? assert.fail('the extension does not run')
  const sessionId = String((await send('Target.attachToTarget', { targetId: worker.targetId, flatten: true }))['sessionId'])
  const ask = async (expression: string) => ((await send('Runtime.evaluate', { awaitPromise: true, returnByValue: true, expression }, sessionId))['result'] as Fields)['value']
  const now = () => ask(`chrome.tabGroups.query({ title: ${JSON.stringify(name)} }).then(groups => groups.map(({ color }) => color).join(' '))`)
  return {
    now, ask, send,
    until: async wanted => { let seen: unknown; for (let tries = 0; tries < 150 && seen !== wanted; tries++) { seen = await now(); await pause(100) } return seen },
    close: async () => { await line.call('closeTaskSpace', []); line.close() },
  }
}

test('the tabs of a space are one group with its name, in another colour from the first command on until a person has them', async t => {
  if (!browser.own || !browser.shown) { t.skip('looks at the windows of the Keepers'); return }
  const name = `${SPACE} named`, { until, send, close } = await tags(name)
  try {
    const working = browser.script(async ({ taskSpace }, { name, at }) => {
      const task = await taskSpace(name), page = await task.newPage(), second = await task.newPage()
      await second.goto(`${at}/form`)
      await page.goto(`${at}/next`)
      await page.waitForFunction('window.finish')
    }, { name, at: pages.at }).catch((error: unknown) => error)
    assert.equal(await until('orange'), 'orange')
    await browser.script(async ({ taskSpace }, name) => {
      const waits = (await (await taskSpace(name)).tabs()).find(tab => tab.label)?.page
      // What is said to the page it comes from is gone with that.
      await waits?.waitForFunction("document.title === 'Next'")
      await waits?.evaluate('window.finish = true')
    }, name)
    assert.equal(await working, undefined)
    await browser.script(async ({ taskSpace }, name) => { await (await taskSpace(name)).handOff() }, name)
    assert.equal(await until('grey'), 'grey')
    await assert.rejects(send('Extensions.loadUnpacked', { path: browser.folder }), /not for scripts/)
    await browser.script(async ({ takeOverTaskSpace }, name) => { await (await takeOverTaskSpace(name)).finish({ keep: [] }) }, name)
    assert.equal(await until(''), '')
  } finally { await close() }
})

test('spaces are tabs of one window, and scripts work in all of them at once', async t => {
  if (!browser.own) { t.skip('looks at the window of the Keepers'); return }
  const names = [`${SPACE} left`, `${SPACE} right`]
  const seen = await Promise.all(names.map(name => browser.script(async ({ taskSpace }, { name, at }) => {
    const page = await (await taskSpace(name)).newPage()
    await page.goto(`${at}/form`)
    // A tab that rests behind another draws none of these, and the script would not come past them.
    const drawnMs = Number(await page.evaluate('new Promise(done => { const from = performance.now(); let left = 10; const next = () => { if (left-- > 0) requestAnimationFrame(next); else done(performance.now() - from) }; next() })'))
    await page.fill('#name', name)
    const from = performance.now()
    await page.click('#one')
    const clickMs = performance.now() - from, { windowId } = await page.cdp('Browser.getWindowForTarget', {}) as { windowId: number }
    return { windowId, drawnMs, clickMs, state: await page.evaluate('document.visibilityState'), typed: await page.evaluate("document.querySelector('#name').value"), title: await page.title() }
  }, { name, at: pages.at })))
  t.diagnostic(`at once: ${seen.map(({ drawnMs, clickMs }) => `ten frames in ${Math.round(drawnMs)}ms, a click in ${Math.round(clickMs)}ms`).join('; ')}`)
  assert.equal(new Set(seen.map(({ windowId }) => windowId)).size, 1)
  assert.deepEqual(seen.map(({ state, typed, title }) => ({ state, typed, title })), names.map(typed => ({ state: 'visible', typed, title: 'one' })))
  await browser.script(async ({ taskSpace }, names) => { for (const name of names) await (await taskSpace(name)).finish({ keep: [] }) }, names)
})

test('a tab that a script makes a page open does not come before the one a person looks at', async t => {
  if (!browser.own || !browser.shown) { t.skip('looks at the window of the Keepers'); return }
  const name = `${SPACE} opens`, { ask, close } = await tags(name), front = () => ask("chrome.tabs.query({ active: true, windowType: 'normal' }).then(tabs => tabs.map(({ id }) => id).join(' '))")
  try {
    const before = await front()
    const opened = await browser.script(async ({ taskSpace }, { name, at }) => {
      const page = await (await taskSpace(name)).newPage()
      await page.goto(`${at}/popup`)
      const [popup] = await Promise.all([page.waitForEvent('popup', { timeout: 10_000 }), page.click('#open')]) as [Page, unknown]
      await popup.waitForFunction("document.title === 'Next'")
      return popup.title()
    }, { name, at: pages.at })
    assert.equal(opened, 'Next')
    let seen = await front()
    for (let tries = 0; tries < 50 && seen !== before; tries++) { await pause(100); seen = await front() }
    assert.equal(seen, before)
    await browser.script(async ({ taskSpace }, name) => { await (await taskSpace(name)).finish({ keep: [] }) }, name)
  } finally { await close() }
})

test('the pages that a person has rest behind one another, as their tabs do', async t => {
  if (!browser.own || !browser.shown) { t.skip('looks at the window of the Keepers'); return }
  const names = [`${SPACE} first`, `${SPACE} second`], { send, close } = await tags(SPACE)
  try {
    const kept = await browser.script(async ({ taskSpace }, { names, at }) => {
      const pages: string[] = []
      for (const name of names) {
        const task = await taskSpace(name), page = await task.newPage()
        await page.goto(`${at}/next`)
        pages.push(page.targetId)
        await task.finish({ keep: [page.label] })
      }
      return pages
    }, { names, at: pages.at })
    const sessions = await Promise.all(kept.map(async targetId => String((await send('Target.attachToTarget', { targetId, flatten: true }))['sessionId'])))
    const shown = async () => (await Promise.all(sessions.map(sessionId => send('Runtime.evaluate', { returnByValue: true, expression: 'document.visibilityState' }, sessionId)))).filter(({ result }) => (result as Fields)['value'] === 'visible').length
    let seen = await shown()
    for (let tries = 0; tries < 50 && seen > 1; tries++) { await pause(100); seen = await shown() }
    assert.ok(seen <= 1, 'a window shows one tab, and both are told that they are shown')
  } finally {
    await browser.script(async ({ claimTaskSpace }, names) => { for (const name of names) await (await claimTaskSpace(name)).finish({ keep: [] }) }, names)
    await close()
  }
})

test('a window stays marked while its Keeper thinks of the next command, for a minute, and while a command waits for longer', async t => {
  if (!browser.own || !browser.shown) { t.skip('looks at the windows of the Keepers'); return }
  // As masc has them: a process of each Keeper that stays between its commands.
  const waits = await keeper(`${SPACE} waits`, 'w'), thinks = await keeper(`${SPACE} thinks`, 't')
  try {
    for (const { task, run } of [waits, thinks])
      assert.deepEqual(await run(`${task}, page = await task.newPage()\nawait page.goto(${JSON.stringify(`${pages.at}/next`)})\nconsole.log('there')`), ['there'])
    // It waits for longer than the mark outlasts a command, and sends nothing meanwhile.
    const slow = waits.run(`${waits.page}\nawait page.title()\nawait new Promise(resolve => { setTimeout(resolve, 80_000) })\nconsole.log('waited')`)
    assert.deepEqual(await thinks.run(`${thinks.page}\nconsole.log(await page.title())`), ['Next'])
    assert.equal(await thinks.sign.until('orange'), 'orange')
    await pause(50_000)
    assert.equal(await thinks.sign.now(), 'orange')
    await pause(5_000)
    assert.equal(await thinks.sign.until('grey'), 'grey')
    assert.equal(await waits.sign.now(), 'orange')
    assert.deepEqual(await slow, ['waited'])
    for (const { task, run, leave, session } of [waits, thinks]) {
      assert.deepEqual(await run(`${task}\nawait task.finish({ keep: [] })\nconsole.log('done')`), ['done'])
      leave()
      assert.equal((await session).code, 0)
    }
  } finally { for (const { stop, sign } of [waits, thinks]) { stop(); await sign.close() } }
})
/** The process that takes the commands of one Keeper, what they start with, and the colour of its space's name. */
async function keeper(name: string, socket: string) {
  const sign = await tags(name), task = `const task = await taskSpace(${JSON.stringify(name)})`
  return { ...await commands(socket), sign, task, page: `${task}, { page } = (await task.tabs()).find(tab => tab.label)` }
}

test('a page that does not finish says that it was reached', async () => {
  const seen = await visit('/next', async (page, at) => {
    const error = await page.goto(`${at}/stuck`, { timeout: 1500 }).then(() => ({}), (error: Record<string, unknown>) => error) as Record<string, unknown>
    // The error has the address only if the page answers at once, so the page is asked itself.
    return { code: error['code'], timeoutMs: error['timeoutMs'], committed: error['committed'], waitUntil: error['waitUntil'], there: (await page.info() as { url?: string }).url }
  }, pages.at)
  assert.deepEqual(seen, { code: 'EGO_NAVIGATION_TIMEOUT', timeoutMs: 1500, committed: true, waitUntil: 'load', there: `${pages.at}/stuck` })
})

test('requests of the page are among its events, once', async () => {
  const seen = await visit('/next', async page => {
    await page.events()
    await page.evaluate("fetch('/file').then(answer => answer.arrayBuffer()).then(() => 1)")
    const paths = (events: unknown) => (events as { method: string; params: { request?: { url: string } }; sessionId: string }[]).flatMap(event => event.method === 'Network.requestWillBeSent' && event.sessionId !== '' ? [new URL(event.params.request?.url ?? '').pathname] : [])
    return { first: paths(await page.events()), second: paths(await page.events()) }
  }, null)
  assert.deepEqual(seen, { first: ['/file'], second: [] })
})

test('a finished space goes to the person with what it keeps, and can be claimed back', async () => {
  const name = `${SPACE} kept`
  const seen = await browser.script(async ({ taskSpace, claimTaskSpace, listTaskSpaces }, { name, at }) => {
    const task = await taskSpace(name), kept = await task.newPage(), closed = await task.newPage()
    await kept.goto(`${at}/next`)
    const receipt = await task.finish({ keep: [kept.label ?? ''] })
    const row = (await listTaskSpaces() as { name: string; ownership: string }[]).find(space => space.name === name)
    const refused = await taskSpace(name).then(() => false, () => true)
    const back = await claimTaskSpace(name), title = await back.page(kept.label ?? '').title(), end = await back.finish({ keep: [] })
    return { id: task.spaceId, labels: [kept.label, closed.label], receipt, ownership: row?.ownership, refused, back: back.ownership, title, end, gone: !(await listTaskSpaces() as { name: string }[]).some(space => space.name === name) }
  }, { name, at: pages.at })
  const { id, labels: [kept, closed] } = seen
  assert.deepEqual(seen.receipt, { spaceId: id, closedSpace: false, keptManagedLabels: [kept], closedManagedLabels: [closed], preservedUnmanagedCount: 0 })
  assert.deepEqual(seen.end, { spaceId: id, closedSpace: true, keptManagedLabels: [], closedManagedLabels: [kept], preservedUnmanagedCount: 0 })
  assert.deepEqual([seen.ownership, seen.refused, seen.back, seen.title, seen.gone], ['user', true, 'agent', 'Next', true])
})

test('a space that a person has is theirs until it is taken back', async t => {
  await visit('/form', async () => null, null)
  const owner = () => browser.script(async ({ listTaskSpaces }, name) => (await listTaskSpaces() as { name: string; ownership: string }[]).find(space => space.name === name)?.ownership, SPACE)
  const press = () => browser.command('nodejs', '-e', `const [first] = await (await taskSpace(${JSON.stringify(SPACE)})).tabs(); await first.page.click('#one')`)
  const title = () => browser.script(async ({ taskSpace }, name) => await (await (await taskSpace(name)).tabs())[0]?.page.title(), SPACE)
  const { handed, kept } = await browser.script(async ({ taskSpace }, name) => {
    const task = await taskSpace(name), handed = await task.handOff().then(() => true, () => false)
    return { handed, kept: handed && await task.waitForControl({ timeout: 300, interval: 100 }).then(() => false, () => true) }
  }, SPACE)
  t.diagnostic(browser.shown ? 'in a window' : 'without a window there is nothing to hand over')
  assert.deepEqual([handed, kept], [browser.shown, browser.shown])
  if (!handed) { assert.equal(await owner(), 'agent'); return }
  assert.equal(await owner(), 'agentDelegatedToUser')
  // Such a script ends there, with what is to be said to the person.
  const { output } = await press()
  assert.notEqual(output.trim(), '')
  assert.equal(await owner(), 'agentDelegatedToUser')
  await browser.script(async ({ takeOverTaskSpace }, name) => { await (await takeOverTaskSpace(name)).waitForControl({ timeout: 300 }); return null }, SPACE)
  assert.deepEqual([await owner(), await title()], ['agent', 'Form'])
  await press()
  assert.equal(await title(), 'one')
})

test('sign-ins and spaces outlive the browser, and no port is open to drive it', async t => {
  if (!browser.own) { t.skip('ends only the browser of this test'); return }
  assert.equal(await visit('/cookie', async page => { await page.reload(); return page.title() }, null), 'session=kept')
  assert.ok(!(await readdir(join(browser.folder, 'home/profile'))).includes('DevToolsActivePort'))
  const label = await browser.script(async ({ taskSpace }, { name, url }) => {
    const task = await taskSpace(name), page = await task.newPage()
    await page.goto(url)
    await page.close()
    return (await task.tabs())[0]?.label
  }, { name: SPACE, url: `${pages.at}/next` })
  const empty = `${SPACE} empty`
  await browser.script(async ({ taskSpace }, name) => { await taskSpace(name) }, empty)
  await browser.command('quit')
  const again = await browser.script(async ({ taskSpace }, name) => {
    const task = await taskSpace(name), tabs = await task.tabs(), [tab] = tabs
    await tab?.page.waitForLoadState()
    return { tabs: tabs.length, url: tab?.url, title: await tab?.page.title(), label: tab?.label }
  }, SPACE)
  assert.deepEqual(again, { tabs: 1, url: `${pages.at}/cookie`, title: 'session=kept', label })
  // A space whose page was never used has nothing to open again, and goes on.
  assert.equal(await browser.script(async ({ taskSpace }, { name, url }) => {
    const task = await taskSpace(name), page = await task.newPage()
    await page.goto(url)
    const title = await page.title()
    await task.finish({ keep: [] })
    return title
  }, { name: empty, url: `${pages.at}/next` }), 'Next')
})

test('the numbers of spaces are of one count until the folder is made anew', async t => {
  if (!browser.own) { t.skip('ego lite counts from 1 each time it starts'); return }
  const asked = (): Promise<unknown> => browser.script(async () => {
    const { ego } = globalThis as unknown as { ego: Record<symbol, () => Promise<unknown>> }
    return ego[Symbol.for('masc-browser.numbering')]?.()
  }, null)
  const first = await asked()
  assert.ok(typeof first === 'string' && first !== '')
  await browser.command('quit')
  assert.equal(await asked(), first)
  await browser.command('quit')
  const file = join(browser.folder, 'home/task-spaces.json'), kept = await readFile(file)
  await rm(file)
  const anew = await asked()
  // Told once, it is the one of the next start too, with no space made in between.
  await browser.command('quit')
  assert.equal(await asked(), anew)
  assert.notEqual(anew, first)
  await browser.command('quit')
  await writeFile(file, kept)
})

test('a process that does not take `quit` is told of, and not waited for', async t => {
  if (!browser.own) { t.skip('ego lite has no command to end it'); return }
  await browser.command('quit')
  const refuses = createServer(socket => { socket.on('data', () => { socket.write(`${JSON.stringify({ id: 1, ok: false, error: { message: 'what is quit?', code: 'EGO_OPERATION_FAILED' } })}\n`) }).on('error', () => undefined) })
  await new Promise<void>(resolve => { refuses.listen(join(browser.folder, 'home', 's'), resolve) })
  try {
    const { code, output } = await browser.command('quit')
    assert.equal(code, 1)
    assert.match(output, /what is quit\?/)
  } finally { await new Promise(resolve => { refuses.close(resolve) }) }
})

test('the process that serves commands leaves with its browser, after it has answered', async t => {
  if (!browser.own) { t.skip('ends only the browser of this test'); return }
  const { run, session, stop } = await commands()
  try {
    assert.deepEqual(await run('console.log(typeof (await listTaskSpaces()).length)'), ['number'])
    const cut = run(`try { await (await (await taskSpace(${JSON.stringify(SPACE)})).newPage()).waitForFunction('window.never') } catch { console.log('told') }`)
    await pause(1000)
    await browser.command('quit')
    assert.deepEqual(await cut, ['told'])
    assert.equal((await session).code, 0)
  } finally { stop() }
})

test('a browser goes on starting when the script that started it is stopped', async t => {
  if (!browser.own) { t.skip('ends only the browser of this test'); return }
  await browser.command('quit')
  await browser.interrupt()
  const names = await browser.script(async ({ listTaskSpaces }) => (await listTaskSpaces() as { name: string }[]).map(space => space.name), null)
  assert.ok(names.includes(SPACE))
})

test('a browser that is stopped as it starts leaves nothing that holds the profile', async t => {
  if (!browser.own) { t.skip('ends only the browser of this test'); return }
  assert.ok(await browser.abandon())
})

test('an update reaches the browser that runs, and not while someone is at work in it', async t => {
  if (!browser.upgrade) { t.skip('replaces only the program of this test'); return }
  // A page that was opened again no longer has what a script left in it.
  const mark = (value: string) => visit('/next', (page, value) => page.evaluate(`window.mark = ${JSON.stringify(value)}`), value)
  const look = () => browser.script(async ({ taskSpace }, name) => {
    const page = (await (await taskSpace(name)).tabs())[0]?.page
    await page?.waitForLoadState()
    return { title: await page?.title(), mark: await page?.evaluate('window.mark ?? null') }
  }, SPACE)
  const tell = (what: string) => browser.script(async ({ taskSpace }, { name, what }) => (await (await taskSpace(name)).tabs())[0]?.page.evaluate(what), { name: SPACE, what })
  await mark('of the first')
  assert.deepEqual(await look(), { title: 'Next', mark: 'of the first' })
  const long = browser.script(async ({ taskSpace }, name) => {
    const page = (await (await taskSpace(name)).tabs())[0]?.page
    await page?.evaluate('window.started = true')
    await page?.waitForFunction('window.finish')
    return page?.evaluate('window.mark')
  }, SPACE)
  for (let tries = 0; !await tell('window.started ?? false'); tries++) assert.ok(tries < 50, 'the script did not start')
  await browser.upgrade()
  await tell('window.finish = true')
  assert.equal(await long, 'of the first', 'a script at work keeps its browser')
  if (browser.shown) {
    // The hand-over itself is asked for by a script of the new build.
    assert.equal((await look()).mark, null)
    await mark('of a person')
    await browser.script(async ({ taskSpace }, name) => { await (await taskSpace(name)).handOff(); return null }, SPACE)
    await browser.upgrade()
    assert.equal(await browser.script(async ({ takeOverTaskSpace }, name) => (await (await takeOverTaskSpace(name)).tabs())[0]?.page.evaluate('window.mark ?? null'), SPACE), 'of a person')
  }
  assert.deepEqual(await look(), { title: 'Next', mark: null })
  await mark('of the last')
  browser.use('copy')
  assert.equal((await look()).mark, 'of the last', 'an older program elsewhere leaves the browser as it is')
  browser.use('installed')
  assert.equal((await look()).mark, 'of the last')
})

test('a text narrows a selector at any place in it', async () => {
  const selectors = ['tr:has-text("kim") button', 'tr:has-text("open"):has-text("Park") > td:text-is("Park") + td button',
    // ego lite takes no list.
    ...(browser.own ? ['h6, tr:has-text("Lee") button'] : [])]
  const titles = await visit('/rows', async (page, selectors) => {
    const titles: string[] = []
    for (const selector of selectors) { await page.click(selector); titles.push(String(await page.title())) }
    return titles
  }, selectors)
  assert.deepEqual(titles, ['Kim', 'Park', 'Lee'].slice(0, selectors.length))
})

/** The process that serves the commands of a connection, as lib/browser_addon_live_ego.ml starts it. */
async function commands(name = 'c') {
  const path = join(browser.folder, name), server = createServer()
  await new Promise<void>(resolve => { server.listen(path, resolve) })
  const connected = new Promise<Socket>(resolve => { server.once('connection', resolve) })
  const loop = await readFile(new URL('../../../assets/browser/ego-session.js', import.meta.url), 'utf8')
  const session = browser.command('nodejs', '-e', `const net = await import("node:net");\nconst socket = net.createConnection(${JSON.stringify(path)});\n${loop}`)
  const socket = await Promise.race([connected, session.then(({ output }) => assert.fail(`the process ended before it connected: ${output}`))])
  let id = 0, answered: (said: string[]) => void = () => undefined
  lines(socket, line => { answered((JSON.parse(line) as { lines: string[] }).lines) })
  return {
    run: (script: string) => new Promise<string[]>((resolve, reject) => {
      answered = resolve
      session.then(({ output }) => { reject(new Error(`the process ended before it answered: ${output}`)) }, reject)
      socket.write(JSON.stringify({ id: ++id, script, leftMs: null }) + '\n')
    }),
    leave: () => { socket.end() },
    session,
    stop: () => { socket.destroy(); server.close() },
  }
}

/** The reading of a document with its links, as the server sends it to a page. */
async function linkedRead(cap: number): Promise<string> {
  const { pageCall, inPage, asset } = await served()
  return new Function('fn', 'input', `${pageCall}\nreturn pageCall(fn, input)`)(inPage(await asset('page-linked-text.js')), JSON.stringify(cap)) as string
}
interface Read { url: string; title: string; text: string; chars: number; truncated: boolean }

test('a page is read with the addresses of its links, and without the words of a frame', async () => {
  const read = (cap: number) => linkedRead(cap).then(call => visit('/linked', async (page, call: string) => {
    await new Promise(done => setTimeout(done, 300))
    return JSON.parse((await page.evaluate(call) as { answer: string }).answer) as Read
  }, call))
  const { url, title, text, truncated } = await read(5000)
  assert.equal(url, `${pages.at}/linked`)
  assert.equal(title, 'linked')
  assert.deepEqual(text.split('\n'), ['First go on (/next), then away (https://example.com/a?b=1), below or by a route (/linked#/route).', 'Settings (/icon)', 'if so:', '  indent',
    'Lee | open (/lee) |', 'in a shadow', `[frame: ${abroad()}/secret?for=you]`])
  assert.equal(truncated, false)
  const cut = await read(8)
  assert.deepEqual([cut.text, cut.truncated, cut.chars], ['First go', true, [...text].length])
})

test('what is read of a page that moves on is of the document whose address comes with it', async () => {
  const reads = await visit('/moves', async (page, call: string) => {
    const reads: Read[] = []
    for (const until = Date.now() + 1_000; Date.now() < until;) {
      // The document can go away under a call. Then nothing was read.
      try { reads.push(JSON.parse((await page.evaluate(call) as { answer: string }).answer) as Read) } catch { /* the next one reads */ }
    }
    return reads
  }, await linkedRead(5000))
  assert.ok(reads.some(({ url }) => url === `${pages.at}/next`), 'the page was not read where it went')
  for (const { url, text } of reads) assert.equal(text, url === `${pages.at}/next` ? 'Next page' : 'before it moves')
})

/** What comes of a path in a page that is kept to this site: where it wanted to go instead, what it shows then, and the requests that came for it. */
async function keptAt(path: string): Promise<{ left: string | null; title: string; came: string[] }> {
  reached.length = 0
  const seen = await browser.script(async ({ taskSpace }, { name, url, hosts }) => {
    const { ego } = globalThis as unknown as { ego: Record<symbol, (...args: unknown[]) => Promise<unknown>> }
    const task = await taskSpace(name), page = await task.newPage()
    await ego[Symbol.for('masc-browser.keep-to-hosts')]?.(page.targetId, hosts)
    try {
      await page.goto(url).catch(() => undefined)
      await new Promise(done => setTimeout(done, 800))
      return { left: await ego[Symbol.for('masc-browser.left-for')]?.(page.targetId) as string | null, title: String(await page.title()) }
    } finally { await page.close() }
  }, { name: SPACE, url: pages.at + path, hosts: ['127.0.0.1'] })
  return { ...seen, came: [...reached] }
}

test('a page that is kept to its site sends nothing to another one', async t => {
  if (!browser.own) { t.skip('ego lite does not keep a page to hosts'); return }
  // Without that it does, or this would say nothing.
  reached.length = 0
  await visit('/sends', async () => undefined, null)
  assert.deepEqual(reached, [new URL(abroad()).host])
  for (const path of ['/sends', '/sends-on', '/drifts', '/posts']) {
    const { left, came } = await keptAt(path)
    assert.deepEqual({ path, left, came }, { path, left: 'localhost', came: [] })
  }
  assert.deepEqual((await keptAt('/pops')).came, [], 'a window that it opened by itself')
  const own = await keptAt('/next')
  assert.deepEqual([own.left, own.title], [null, 'Next'])
  // What it shows in a frame is not kept to its site.
  const embeds = await keptAt('/embeds')
  assert.deepEqual([embeds.left, embeds.title, embeds.came], [null, 'embeds', [new URL(abroad()).host]])
})

test('a worker that another site left in the browser is not asked by a page that is kept to its own', async t => {
  if (!browser.own) { t.skip('ego lite does not keep a page to hosts'); return }
  await visit('/sends-home', async page => {
    for (let tries = 0; tries < 100 && await page.title() !== 'serves'; tries++) await new Promise(done => setTimeout(done, 50))
    if (await page.title() !== 'serves') throw new Error('the worker did not start')
  }, null)
  // It answers for its site now.
  assert.equal(await visit('/sends-home', page => page.title(), null), 'from the worker')
  const { left, came } = await keptAt('/sends-home')
  assert.deepEqual({ left, came }, { left: 'localhost', came: [] })
})

interface Ran { completed: { index: number; receipt?: unknown; landed?: { outcome: string } }[]; failure?: { index: number } }
/** The scripts of assets/browser are the ones that the server embeds. The
 *  frame around them is lib/browser_ego_peer.ml's, taken from its source. */
async function served() {
  const root = new URL('../../../', import.meta.url), asset = (name: string) => readFile(new URL(`assets/browser/${name}`, root), 'utf8')
  const peer = await readFile(new URL('lib/browser_ego_peer.ml', root), 'utf8')
  const pageCall = JSON.parse(/let page_call =\n\s+("(?:[^"\\]|\\.)*")/.exec(peer)?.[1] ?? '""') as string
  const scene = await asset('scene.js')
  const inPage = (body: string) => `function(args) { ${scene}\nreturn JSON.stringify((function(){arguments[0]=JSON.parse(arguments[0]);\n${body}}).call(null,args)); }`
  return { asset, pageCall, inPage }
}
/** Runs the steps on the page as the server does. `pictures` says where the picture of a step goes. */
async function workflow(path: string, steps: { method: string; [field: string]: unknown }[], pictures: Record<number, string> = {}): Promise<Ran> {
  const { asset, pageCall, inPage } = await served()
  const request = {
    tabId: 1, maxChars: 2000, snapshotScope: 'viewport', cursor: 'c', steps, expectedUrl: pages.at + path, pictures,
    captureState: inPage("return {url:location.href,title:document.title,viewport:browserScene({mode:'viewport'})};"),
    watch: { page: inPage(await asset('page-watch.js')), windowMs: 500, everyMs: 100 },
    inputReceiptContract: { declaredMembers: ['popups', 'dialog'], popupMembers: ['label', 'targetId'], requiredPopupStringMembers: ['label', 'targetId'] },
  }
  const parts = [await asset('ego-native-error.js'), `const mascNetworkRules = ${JSON.stringify({ requests: 200, pathBytes: 500, headerNames: 64, egoBuffer: 10_000, redacted: 'REDACTED' })};`,
    await asset('ego-page-events.js'), pageCall, await asset('ego-page-watch.js'), await asset('ego-snapshot.js'), await asset('ego-workflow.js')]
  const run = new Function('page', 'request', `return (async () => { ${parts.join('\n')}
    const task = await taskSpace(request.space)
    return nativeWorkflow(task.page(page.label), {...request, label: page.label}, task, () => {})
  })()`)
  return visit(path, run as never, { ...request, space: SPACE })
}

test('what masc sends a workflow runs as it is', async () => {
  const pictures = join(browser.folder, 'pictures')
  await mkdir(pictures, { recursive: true })
  const answer = await workflow('/form', [
    { method: 'screenshot' }, { method: 'fill', selector: '#name', text: 'Lee' }, { method: 'click', selector: 'role:button[name="save"]' },
    { method: 'waitForQuiet', milliseconds: 5000 }, { method: 'title' }, { method: 'evaluate', source: 'innerWidth' },
    { method: 'click', selector: 'text=Go on' }, { method: 'waitForURL', url: '**/next' }, { method: 'url' }, { method: 'click', selector: '#nowhere', options: { timeout: 200 } },
  ], { 0: join(pictures, '0.png') })
  const done = (index: number) => answer.completed.find(step => step.index === index)
  assert.deepEqual(answer.completed.map(step => step.index), [0, 1, 2, 3, 4, 5, 6, 7, 8], JSON.stringify(answer.failure))
  assert.equal(done(2)?.landed?.outcome, 'clicked')
  assert.equal(done(4)?.receipt, 'saved Lee s')
  assert.equal(done(8)?.receipt, `${pages.at}/next`)
  // One point of the picture is one CSS pixel, so a place in it can be pressed.
  assert.equal((await readFile(join(pictures, '0.png'))).readUInt32BE(16), done(5)?.receipt)
})

test('a page with workers comes to rest once its answer is there', async () => {
  const { completed, failure } = await workflow('/works', [{ method: 'click', selector: '#more' }, { method: 'waitForQuiet', milliseconds: 5000 }, { method: 'title' }])
  assert.equal((completed[1]?.receipt as { quiet: boolean } | undefined)?.quiet, true, JSON.stringify({ completed, failure }))
  assert.equal(completed[2]?.receipt, 'came late')
})

test('masc types with real keys and reads the console, and the page does not see it listen', async () => {
  const root = new URL('../../../', import.meta.url), asset = (name: string) => readFile(new URL(`assets/browser/${name}`, root), 'utf8')
  // What lib/browser_ego_native_window.ml and lib/browser_ego_console.ml write before the scripts.
  const contract = { markerMembers: ['commandId', 'nonce', 'bound'], pageMembers: ['spaceId', 'label', 'targetId', 'openedBy'],
    eventPolicies: [['Runtime.bindingCalled', 'binding'], ['Runtime.executionContextCreated', 'context_created'], ['Runtime.executionContextsCleared', 'contexts_cleared'], ['Page.frameNavigated', 'nested_frame']].map(([method, kind]) => ({ method, kind })) }
  const parts = [`const mascNetworkRules = ${JSON.stringify({ requests: 200, pathBytes: 500, headerNames: 64, egoBuffer: 10_000, redacted: 'REDACTED' })}, mascConsoleRules = ${JSON.stringify({ entries: 50, textBytes: 2000, answerUnits: 20_000 })};`,
    await asset('ego-page-events.js'), await asset('ego-type-window.js'), await asset('ego-console.js')]
  const run = new Function('page', 'contract', `return (async () => { ${parts.join('\n')}
    const task = await taskSpace(${JSON.stringify(SPACE)}), self = { spaceId: task.spaceId, label: page.label, targetId: page.targetId, openedBy: page.openedBy }
    await page.click('#name')
    // A value that counts how often somebody looks into it.
    await page.evaluate("document.querySelector('#name').addEventListener('input', event => { console.log('typed ' + event.target.value); console.log({ get seen() { globalThis.looked = (globalThis.looked ?? 0) + 1; return 1 } }) })")
    const slot = { index: 0, nonce: 'n', worldName: 'masc.native.window.n', bindingName: '__mascNativeWindow_n' }
    const typed = await nativeTypeWindow(task, page, { contract, commandId: 'c', generation: 'g', sourcePage: self, slots: [slot] }, 0, 'Lee', undefined, self, self)
    const looked = await page.evaluate('globalThis.looked ?? 0')
    const read = await mascConsoleRead(page, error => error.message)
    return { status: typed.status, error: typed.error?.message, phase: typed.capture.phase, cleanup: typed.capture.cleanup.kind, looked, value: await page.evaluate("document.querySelector('#name').value"),
      lines: read.value?.entries.map(entry => entry.text).filter(text => text.startsWith('typed')), failure: read.error, restored: read.value?.hiding.restored }
  })()`)
  assert.deepEqual(await visit('/form', run as never, contract), { status: 'completed', phase: 'captured', cleanup: 'returned', looked: 0, value: 'Lee', lines: ['typed L', 'typed Le', 'typed Lee'], restored: true })
})
