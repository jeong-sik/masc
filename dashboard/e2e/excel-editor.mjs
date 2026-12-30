// Edits an Excel file in ONLYOFFICE Docs the way masc will: the editor runs at
// another host than the page that shows it, gets one signed configuration, reads
// the file with a ticket for that file only, and hands the edited file back.
// The editor may call no other address: one more editor, without masc's settings,
// shows that it would. This server stands in for masc.
//
//   node e2e/excel-editor.mjs <folder to save to> <workbook>...
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { basename, extname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import * as playwright from 'playwright'

const START_MS = 240_000
const OPEN_MS = 90_000
const SAVE_MS = 60_000
const LOOK_MS = 2_000
const OUTSIDE_MS = 15_000
const SAVED_WHILE_OPEN = 6

const [folder, ...workbooks] = process.argv.slice(2).map(path => resolve(path))
if (workbooks.length === 0) throw new Error('Give a folder to save to and a workbook')
await mkdir(folder, { recursive: true })
const root = fileURLToPath(new URL('../../', import.meta.url))
const image = (await readFile(`${root}scripts/harness/excel/onlyoffice.sh`, 'utf8')).match(/^image="([^"]+)"$/m)[1]

const secret = randomUUID() + randomUUID()
const encoded = value => Buffer.from(JSON.stringify(value)).toString('base64url')
const signature = text => createHmac('sha256', secret).update(text).digest()
const signed = (payload) => {
  const text = `${encoded({ alg: 'HS256', typ: 'JWT' })}.${encoded(payload)}`
  return `${text}.${signature(text).toString('base64url')}`
}
function said(request) {
  const [head = '', body = '', proof = ''] = (request.headers.authorization ?? '').replace(/^Bearer /, '').split('.')
  const [given, right] = [Buffer.from(proof, 'base64url'), signature(`${head}.${body}`)]
  if (given.length !== right.length || !timingSafeEqual(given, right)) return null
  return JSON.parse(Buffer.from(body, 'base64url')).payload
}

const tickets = new Map() // ticket -> its workbook, how often the editor read it, and what the editor handed back
const outside = new Set() // what an editor asked for without a ticket, by the name of the editor
function ticketFor(workbook) {
  const ticket = randomUUID()
  tickets.set(ticket, { workbook, reads: 0, saves: [] })
  return ticket
}
const masc = createServer(async (request, response) => {
  const [, kind, ticket] = new URL(request.url, 'http://masc').pathname.split('/')
  if (kind === '') {
    response.setHeader('set-cookie', 'masc_session=secret; HttpOnly; SameSite=Lax; Path=/')
    return response.setHeader('content-type', 'text/html').end('<!doctype html><title>masc</title><style>iframe { border: 0; width: 100%; height: 95vh }</style>')
  }
  if (kind === 'outside') {
    outside.add(ticket)
    return response.writeHead(404).end()
  }
  const [message, open] = [said(request), tickets.get(ticket)]
  if (message === null || open === undefined) return response.writeHead(403).end()
  if (kind === 'documents') {
    open.reads += 1
    return response.end(await readFile(open.workbook))
  }
  request.resume()
  open.saves.push(message)
  response.setHeader('content-type', 'application/json').end('{"error":0}')
})
await new Promise(done => masc.listen(0, '0.0.0.0', done))
const { port } = masc.address()

const docker = (...args) => execFileSync('docker', args, { encoding: 'utf8' }).trim()
const ours = `${root}assets/excel-editor`
const HOST_PAGE = '/web-apps/apps/api/documents/masc.html'
function start(...settings) {
  const id = docker('run', '--detach', '--memory', '4g', '--publish', '127.0.0.1::80', '--add-host', 'masc.internal:host-gateway',
    '--env', `JWT_SECRET=${secret}`, '--env', 'PLUGINS_ENABLED=false',
    '--volume', `${ours}/masc.html:/var/www/onlyoffice/documentserver${HOST_PAGE}:ro`, ...settings, image)
  return { id, where: `http://${docker('port', id, '80/tcp').split('\n')[0]}` }
}
const closed = start('--volume', `${ours}/local-production-linux.json:/etc/onlyoffice/documentserver/local-production-linux.json:ro`)
const free = start('--env', 'ALLOW_PRIVATE_IP_ADDRESS=true')

async function until(what, limit, ready) {
  for (const end = Date.now() + limit; Date.now() < end; await new Promise(next => setTimeout(next, 1_000))) {
    if (await ready()) return
  }
  throw new Error(`Waited too long: ${what}`)
}

/** Sends a configuration to the frame and returns what the frame says. */
async function open(view, { where }, config) {
  await view.goto(`http://localhost:${port}/`)
  await frame(view, where, config)
  return kind => view.evaluate(wanted => window.said.filter(({ kind: of }) => of === wanted), kind)
}

const frame = (view, where, config) => view.evaluate(([src, configuration]) => {
  window.said = []
  window.addEventListener('message', ({ source, data }) => {
    window.said.push(data)
    if (data.kind === 'waiting') source.postMessage({ kind: 'open', config: configuration }, new URL(src).origin)
  })
  document.body.append(Object.assign(document.createElement('iframe'), { src }))
}, [where + HOST_PAGE, config])

function configuration(ticket) {
  const { workbook } = tickets.get(ticket)
  const config = {
    documentType: 'cell',
    document: {
      fileType: extname(workbook).slice(1), key: randomUUID(), title: basename(workbook),
      url: `http://masc.internal:${port}/documents/${ticket}`,
      permissions: { edit: true, download: false },
    },
    editorConfig: {
      callbackUrl: `http://masc.internal:${port}/saves/${ticket}`, lang: 'ko', mode: 'edit', user: { id: 'member', name: 'Member' },
      customization: { forcesave: true, macros: false, plugins: false },
    },
  }
  return { ...config, token: signed(config) }
}

/** Cookies do not tell ports apart, so another port of the same host is not apart enough. */
async function loginStaysHome(view, workbook) {
  for (const [host, told] of [['127.0.0.1', true], ['localhost', false]]) {
    await view.goto(`http://${host}:${port}/`)
    const asked = view.waitForRequest(closed.where + HOST_PAGE)
    await frame(view, closed.where, configuration(ticketFor(workbook)))
    assert.equal(((await (await asked).allHeaders()).cookie ?? '').includes('masc_session'), told, `the login of ${host}`)
  }
}

async function forgedReadsNothing(view, workbook) {
  const ticket = ticketFor(workbook), forged = configuration(ticket)
  const heard = await open(view, closed, { ...forged, token: `${forged.token.slice(0, -4)}AAAA` })
  await until('the editor to refuse a forged configuration', OPEN_MS, async () => (await heard('error')).length > 0)
  assert.equal(tickets.get(ticket).reads, 0, 'a forged configuration reads nothing')
}

const spreadsheet = view => view.frames().find(frame => frame.url().includes('/spreadsheeteditor/'))

/** Puts a picture in by its address, as a person can, and waits for the editor to fetch it. */
async function askOutside(view, name) {
  await spreadsheet(view).evaluate(address => window.Asc.editor.asc_addImageDrawingObject([address]), `http://masc.internal:${port}/outside/${name}`)
  await until('a picture from outside', OUTSIDE_MS, () => outside.has(name)).catch(() => {})
  return outside.has(name)
}

async function edit(view, workbook) {
  const original = await readFile(workbook), ticket = ticketFor(workbook), { saves } = tickets.get(ticket)
  const heard = await open(view, closed, configuration(ticket))
  await until('the workbook to open', OPEN_MS, async () => (await heard('ready')).length > 0)
  const reached = await view.mainFrame().childFrames()[0].evaluate(() => {
    try { return window.parent.document.title } catch (error) { return error.name }
  })
  assert.equal(reached, 'SecurityError', 'the editor cannot reach into the dashboard')

  const sheet = spreadsheet(view)
  await sheet.locator('#ce-cell-name').fill('Z1')
  await sheet.locator('#ce-cell-name').press('Enter')
  await sheet.locator('#ce-cell-content').click()
  await view.keyboard.type('1')
  await view.keyboard.press('Enter')
  await until('the edit to be noticed', SAVE_MS, async () => (await heard('changed')).some(({ detail }) => detail === true))
  await view.waitForTimeout(LOOK_MS)
  await view.screenshot({ path: `${folder}/${basename(workbook)}.png` })
  await view.keyboard.press('Control+s')
  const saved = () => saves.find(({ status }) => status === SAVED_WHILE_OPEN)
  await until('the edited file', SAVE_MS, () => saved() !== undefined)

  // Take the file from the editor's own address, whatever host the message names.
  const { pathname, search } = new URL(saved().url)
  const answer = await fetch(closed.where + pathname + search)
  assert.equal(answer.status, 200)
  const edited = `${folder}/${basename(workbook)}`
  await writeFile(edited, Buffer.from(await answer.arrayBuffer()))
  console.log(`== ${basename(workbook)}\n${execFileSync('python3', ['-I', `${root}scripts/harness/excel/kept.py`, workbook, edited, 'Z1=1'], { encoding: 'utf8' })}`)
  assert.deepEqual(await readFile(workbook), original, 'the original stays as it was')
}

let browser, view
try {
  await Promise.all([closed, free].map(({ where }) => until('an editor to start', START_MS,
    () => fetch(`${where}/healthcheck`).then(async answer => (await answer.text()) === 'true', () => false))))
  browser = await playwright.chromium.launch({ channel: 'chrome' })
  view = await browser.newPage({ viewport: { width: 1280, height: 800 } })
  await loginStaysHome(view, workbooks[0])
  console.log('the login stays with the dashboard')
  await forgedReadsNothing(view, workbooks[0])
  console.log('a forged configuration reads nothing')
  for (const workbook of workbooks) await edit(view, workbook)
  assert.equal(await askOutside(view, 'closed'), false, 'the editor calls no address that masc did not sign')
  const heard = await open(view, free, configuration(ticketFor(workbooks[0])))
  await until('the workbook to open', OPEN_MS, async () => (await heard('ready')).length > 0)
  assert.equal(await askOutside(view, 'free'), true, 'without the settings the editor does call it')
  console.log('the editor calls no address that masc did not sign')
} catch (error) {
  await view?.screenshot({ path: `${folder}/failed.png` })
  console.error('the frame said', JSON.stringify(await view?.evaluate(() => window.said)), 'and asked outside', [...outside])
  console.error(docker('logs', '--tail', '40', closed.id))
  throw error
} finally {
  await browser?.close()
  docker('rm', '--force', '--volumes', closed.id, free.id)
  masc.close()
}
