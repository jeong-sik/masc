// ONLYOFFICE Docs in a container for a browser test, set up as an operator of
// masc does, and what a person does in its spreadsheet.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHmac, timingSafeEqual } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

export const START_MS = 240_000
export const OPEN_MS = 90_000
export const SAVE_MS = 60_000

export const root = fileURLToPath(new URL('../../', import.meta.url))
const image = (await readFile(`${root}scripts/harness/excel/onlyoffice.sh`, 'utf8')).match(/^image="([^"]+)"$/m)[1]
const ours = `${root}assets/excel-editor`
export const HOST_PAGE = '/web-apps/apps/api/documents/masc.html'
/** The editor reads masc's settings, which let it call no address that masc did not sign. */
export const MASC_SETTINGS = ['--volume', `${ours}/local-production-linux.json:/etc/onlyoffice/documentserver/local-production-linux.json:ro`]

export const docker = (...args) => execFileSync('docker', args, { encoding: 'utf8' }).trim()

/** From inside, `masc.internal` is the machine that runs the container. */
export function startEditor(secret, ...settings) {
  const id = docker('run', '--detach', '--memory', '4g', '--publish', '127.0.0.1::80', '--add-host', 'masc.internal:host-gateway',
    '--env', `JWT_SECRET=${secret}`, '--env', 'PLUGINS_ENABLED=false', '--env', 'ALLOW_PRIVATE_IP_ADDRESS=true',
    '--volume', `${ours}/masc.html:/var/www/onlyoffice/documentserver${HOST_PAGE}:ro`,
    '--volume', `${ours}/start.sh:/start.sh:ro`, ...settings, '--entrypoint', 'bash', image, '/start.sh')
  try {
    return { id, where: `http://${docker('port', id, '80/tcp').split('\n')[0]}` }
  } catch (error) {
    try { docker('rm', '--force', '--volumes', id) }
    catch (cleanupError) { console.error('remove editor after port lookup failed', cleanupError) }
    throw error
  }
}

/** Set up as the guide sets it up: no network, and the two sockets of masc in `sockets`. */
export const startEditorWithoutNetwork = (secret, sockets) => docker('run', '--detach', '--memory', '4g', '--network', 'none',
  '--env', `JWT_SECRET=${secret}`, '--env', 'PLUGINS_ENABLED=false', '--env', 'ALLOW_PRIVATE_IP_ADDRESS=true',
  '--volume', `${ours}:/masc:ro`, '--volume', `${sockets}:/run/masc`, '--entrypoint', 'bash', image, '/masc/start.sh')

export async function until(what, limit, ready) {
  for (const end = Date.now() + limit; Date.now() < end; await new Promise(next => setTimeout(next, 1_000))) {
    if (await ready()) return
  }
  throw new Error(`Waited too long: ${what}`)
}

export const editorStarts = ({ where }) => until('an editor to start', START_MS,
  () => fetch(`${where}/healthcheck`).then(async answer => (await answer.text()) === 'true', () => false))

/** Another number later means that the editor restarted, which drops what is open in it. */
export const serverProcess = ({ id }) => docker('exec', id, 'supervisorctl', 'pid', 'ds:docservice')

/** masc and the editor sign what they tell each other with one secret. */
export function signer(secret) {
  const encoded = value => Buffer.from(JSON.stringify(value)).toString('base64url')
  const signature = text => createHmac('sha256', secret).update(text).digest()
  const signed = (payload) => {
    const text = `${encoded({ alg: 'HS256', typ: 'JWT' })}.${encoded(payload)}`
    return `${text}.${signature(text).toString('base64url')}`
  }
  /** What the editor's server signed: a `payload`, which the configuration that a browser holds does not have. */
  function said(request) {
    const [head = '', body = '', proof = ''] = (request.headers.authorization ?? '').replace(/^Bearer /, '').split('.')
    const [given, right] = [Buffer.from(proof, 'base64url'), signature(`${head}.${body}`)]
    if (given.length !== right.length || !timingSafeEqual(given, right)) return null
    return JSON.parse(Buffer.from(body, 'base64url')).payload ?? null
  }
  return { signed, said }
}

/** The file at the path that the message names, always from the editor that we know. */
export async function fetchFrom({ where }, named) {
  const { protocol, pathname, search } = new URL(named), address = new URL(where)
  assert.match(protocol, /^https?:$/)
  Object.assign(address, { pathname, search })
  const answer = await fetch(address, { redirect: 'error' })
  assert.equal(answer.status, 200)
  return Buffer.from(await answer.arrayBuffer())
}

export const spreadsheet = view => view.frames().find(frame => frame.url().includes('/spreadsheeteditor/'))

/** The change that `workbook_kept.py` is told of as `Z1=1`. */
export async function typeOneInZ1(view) {
  const sheet = spreadsheet(view)
  await sheet.locator('#ce-cell-name').fill('Z1')
  await sheet.locator('#ce-cell-name').press('Enter')
  await sheet.locator('#ce-cell-content').click()
  await view.keyboard.type('1')
  await view.keyboard.press('Enter')
}

/** What `workbook_kept.py` says of two files. */
export const report = (...args) => execFileSync('python3', ['-I', `${root}assets/document-renderer/workbook_kept.py`, ...args], { encoding: 'utf8' })
export const compared = (before, after) => report('--nothing-lost', before, after, 'Z1=1')
