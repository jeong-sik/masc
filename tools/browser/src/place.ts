// Where the browser keeps its files, and which program it is.
import { execFile } from 'node:child_process'
import { access, readdir } from 'node:fs/promises'
import { homedir, platform } from 'node:os'
import { join } from 'node:path'
import { promisify } from 'node:util'
import { SdkError } from './errors.ts'

export const home = (folder: string) => ({
  folder, socket: join(folder, 's'), starting: join(folder, 'starting'), profile: join(folder, 'profile'), spaces: join(folder, 'task-spaces.json'),
  /** Where the SDK writes down the pages of a space and puts downloads. */
  ledger: join(folder, 'sdk'),
  /** The extension that names the windows. */
  extension: join(folder, 'extension'),
})
export type Home = ReturnType<typeof home>

/** Less than the ten seconds that masc gives a version answer. */
const VERSION_MS = 8000

const there = (path: string) => access(path).then(() => true, () => false)

/** The Chromium that was named, an installed one, or the newest that Playwright put here. */
export async function findChromium(named?: string): Promise<string> {
  if (named !== undefined) {
    if (await there(named)) return named
    throw new SdkError(`no browser at ${named}`)
  }
  const mac = platform() === 'darwin'
  const installed = mac
    ? ['Google Chrome', 'Chromium', 'Google Chrome Canary'].map(name => `/Applications/${name}.app/Contents/MacOS/${name}`)
    : ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser']
  const cache = process.env['PLAYWRIGHT_BROWSERS_PATH'] || (mac ? join(homedir(), 'Library/Caches/ms-playwright') : join(homedir(), '.cache/ms-playwright'))
  const revision = (name: string) => Number(name.slice('chromium-'.length))
  const builds = (await readdir(cache).catch(() => [])).filter(name => /^chromium-\d+$/.test(name)).sort((a, b) => revision(b) - revision(a))
  const testing = 'Google Chrome for Testing'
  const downloaded = builds.flatMap(name => (mac
    ? ['chrome-mac-arm64', 'chrome-mac-x64', 'chrome-mac'].flatMap(folder => [join(folder, `${testing}.app/Contents/MacOS/${testing}`), join(folder, 'Chromium.app/Contents/MacOS/Chromium')])
    : ['chrome-linux64/chrome', 'chrome-linux/chrome']).map(path => join(cache, name, path)))
  for (const path of [...installed, ...downloaded]) if (await there(path)) return path
  throw new SdkError('no Chromium was found; name one with --browser')
}

/** The version of the program. An app of macOS has it in a file, which is read there: Chromium takes seconds to say it on a busy machine. */
export async function chromiumVersion(program: string): Promise<string> {
  const bundle = /^(.*\.app)\/Contents\/MacOS\/[^/]+$/.exec(program)?.[1]
  const [file, args] = bundle === undefined ? [program, ['--version']]
    : ['/usr/bin/plutil', ['-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', join(bundle, 'Contents/Info.plist')]]
  const { stdout } = await promisify(execFile)(file, args, { timeout: VERSION_MS })
  const version = /\d+(?:\.\d+)+/.exec(stdout)?.[0]
  if (version === undefined) throw new SdkError(`${program} named no version`)
  return version
}

/** Whether a window can be shown to a person here. */
export const hasScreen = () => platform() !== 'linux' || Boolean(process.env['DISPLAY'] || process.env['WAYLAND_DISPLAY'])
