// Edits an Excel file in ONLYOFFICE Docs the way masc will: the editor runs at
// another host than the page that shows it, gets one signed configuration, reads
// the file with a ticket for that file only, and hands the edited file back.
// This server stands in for masc.
//
//   node e2e/excel-editor.mjs <workbook.xlsx> <folder to save to>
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
const SAVED_WHILE_OPEN = 6

const [workbook, folder] = process.argv.slice(2).map(path => resolve(path))
if (!workbook || !folder) throw new Error('Give a workbook and a folder to save to')
await mkdir(folder, { recursive: true })
const original = await readFile(workbook)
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

const tickets = new Map() // ticket -> how often the editor read the file with it
const saves = []
let heard = () => {}
const masc = createServer(async (request, response) => {
  const [, kind, ticket] = new URL(request.url, 'http://masc').pathname.split('/')
  if (kind === '') {
    response.setHeader('set-cookie', 'masc_session=secret; HttpOnly; SameSite=Lax; Path=/')
    return response.setHeader('content-type', 'text/html').end('<!doctype html><title>masc</title><style>iframe { border: 0; width: 100%; height: 95vh }</style>')
  }
  if (said(request) === null || !tickets.has(ticket)) return response.writeHead(403).end()
  if (kind === 'documents') {
    tickets.set(ticket, tickets.get(ticket) + 1)
    return response.end(original)
  }
  request.resume()
  saves.push(said(request))
  response.setHeader('content-type', 'application/json').end('{"error":0}')
  heard()
})
await new Promise(done => masc.listen(0, '0.0.0.0', done))
const { port } = masc.address()

const docker = (...args) => execFileSync('docker', args, { encoding: 'utf8' }).trim()
const page = `${root}assets/excel-editor/masc.html`
const editor = docker('run', '--detach', '--memory', '4g', '--publish', '127.0.0.1::80', '--add-host', 'masc.internal:host-gateway',
  '--env', `JWT_SECRET=${secret}`, '--env', 'ALLOW_PRIVATE_IP_ADDRESS=true', '--env', 'PLUGINS_ENABLED=false',
  '--volume', `${page}:/var/www/onlyoffice/documentserver/web-apps/apps/api/documents/masc.html:ro`, image)

async function until(what, limit, ready) {
  for (const end = Date.now() + limit; Date.now() < end; await new Promise(next => setTimeout(next, 1_000))) {
    if (await ready()) return
  }
  throw new Error(`Waited too long: ${what}`)
}

/** Sends a configuration to the frame and returns what the frame says. */
async function open(view, address, config) {
  await view.evaluate(([src, configuration]) => {
    window.said = []
    window.addEventListener('message', ({ source, data }) => {
      window.said.push(data)
      if (data.kind === 'waiting') source.postMessage({ kind: 'open', config: configuration }, new URL(src).origin)
    })
    document.body.append(Object.assign(document.createElement('iframe'), { src }))
  }, [address, config])
  return kind => view.evaluate(wanted => window.said.filter(({ kind: of }) => of === wanted), kind)
}

function configuration(ticket) {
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

let browser
try {
  const where = `http://${docker('port', editor, '80/tcp').split('\n')[0]}`
  await until('the editor to start', START_MS, () => fetch(`${where}/healthcheck`).then(async answer => (await answer.text()) === 'true', () => false))
  browser = await playwright.chromium.launch({ channel: 'chrome' })
  const address = `${where}/web-apps/apps/api/documents/masc.html`

  // Cookies do not tell ports apart, so another port of the same host is not apart enough.
  for (const [host, told] of [['127.0.0.1', true], ['localhost', false]]) {
    const view = await browser.newPage()
    await view.goto(`http://${host}:${port}/`)
    const asked = view.waitForRequest(address)
    await open(view, address, configuration(randomUUID()))
    assert.equal(((await (await asked).allHeaders()).cookie ?? '').includes('masc_session'), told, `the login of ${host}`)
    await view.close()
  }

  const view = await browser.newPage({ viewport: { width: 1280, height: 800 } })
  try {
    await view.goto(`http://localhost:${port}/`)
    const forged = configuration('forged')
    tickets.set('forged', 0)
    const refused = await open(view, address, { ...forged, token: `${forged.token.slice(0, -4)}AAAA` })
    await until('the editor to refuse a forged configuration', OPEN_MS, async () => (await refused('error')).length > 0)
    assert.equal(tickets.get('forged'), 0, 'a forged configuration reads nothing')

    await view.goto(`http://localhost:${port}/`)
    const ticket = randomUUID()
    tickets.set(ticket, 0)
    const heardOf = await open(view, address, configuration(ticket))
    await until('the workbook to open', OPEN_MS, async () => (await heardOf('ready')).length > 0)
    const reached = await view.mainFrame().childFrames()[0].evaluate(() => {
      try { return window.parent.document.title } catch (error) { return error.name }
    })
    assert.equal(reached, 'SecurityError', 'the editor cannot reach into the dashboard')

    const sheet = view.frames().find(frame => frame.url().includes('/spreadsheeteditor/'))
    await sheet.locator('#ce-cell-name').fill('Z1')
    await sheet.locator('#ce-cell-name').press('Enter')
    await view.keyboard.type('1')
    await view.keyboard.press('Enter')
    await until('the edit to be noticed', SAVE_MS, async () => (await heardOf('changed')).some(({ detail }) => detail === true))
    await view.waitForTimeout(LOOK_MS)
    await view.screenshot({ path: `${folder}/editing.png` })
    const arrived = new Promise((done, late) => {
      heard = () => { if (saves.some(({ status }) => status === SAVED_WHILE_OPEN)) done() }
      setTimeout(late, SAVE_MS, new Error('The editor handed nothing back')).unref()
    })
    await view.keyboard.press('Control+s')
    await arrived
  } catch (error) {
    await view.screenshot({ path: `${folder}/failed.png` })
    console.error('the frame said', JSON.stringify(await view.evaluate(() => window.said)))
    throw error
  }

  // Take the file from the editor's own address, whatever host the message names.
  const { url } = saves.find(({ status }) => status === SAVED_WHILE_OPEN)
  const { pathname, search } = new URL(url)
  const answer = await fetch(where + pathname + search)
  assert.equal(answer.status, 200)
  const edited = `${folder}/${basename(workbook)}`
  await writeFile(edited, Buffer.from(await answer.arrayBuffer()))
  console.log(execFileSync('python3', ['-I', `${root}scripts/harness/excel/kept.py`, workbook, edited, 'Z1=1'], { encoding: 'utf8' }))
  assert.deepEqual(await readFile(workbook), original, 'the original stays as it was')
} catch (error) {
  console.error(docker('logs', '--tail', '40', editor))
  throw error
} finally {
  await browser?.close()
  docker('rm', '--force', '--volumes', editor)
  masc.close()
}
