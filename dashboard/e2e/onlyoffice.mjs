// ONLYOFFICE Docs in a container for a browser test, set up as an operator of
// masc does, and what a person does in its spreadsheet.
import { execFileSync } from 'node:child_process'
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
    '--volume', `${ours}/masc.html:/var/www/onlyoffice/documentserver${HOST_PAGE}:ro`, ...settings, image)
  try {
    return { id, where: `http://${docker('port', id, '80/tcp').split('\n')[0]}` }
  } catch (error) {
    try { docker('rm', '--force', '--volumes', id) }
    catch (cleanupError) { console.error('remove editor after port lookup failed', cleanupError) }
    throw error
  }
}

export async function until(what, limit, ready) {
  for (const end = Date.now() + limit; Date.now() < end; await new Promise(next => setTimeout(next, 1_000))) {
    if (await ready()) return
  }
  throw new Error(`Waited too long: ${what}`)
}

export const editorStarts = ({ where }) => until('an editor to start', START_MS,
  () => fetch(`${where}/healthcheck`).then(async answer => (await answer.text()) === 'true', () => false))

export const spreadsheet = view => view.frames().find(frame => frame.url().includes('/spreadsheeteditor/'))

/** The change that `kept.py` is told of as `Z1=1`. */
export async function typeOneInZ1(view) {
  const sheet = spreadsheet(view)
  await sheet.locator('#ce-cell-name').fill('Z1')
  await sheet.locator('#ce-cell-name').press('Enter')
  await sheet.locator('#ce-cell-content').click()
  await view.keyboard.type('1')
  await view.keyboard.press('Enter')
}

export const compared = (before, after) => execFileSync('python3',
  ['-I', `${root}scripts/harness/excel/kept.py`, '--nothing-lost', before, after, 'Z1=1'], { encoding: 'utf8' })
