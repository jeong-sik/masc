// Finds a Chromium to draw with: the one that was named, the newest headless
// shell or Chromium that Playwright has put here, or an installed Chrome.
import { access, readdir } from 'node:fs/promises'
import { homedir, platform } from 'node:os'
import { join } from 'node:path'

const there = (path: string) => access(path).then(() => true, () => false)

function shells(cache: string, entry: string): string[] {
  const shell = join(cache, entry)
  if (entry.startsWith('chromium_headless_shell-')) return ['mac-arm64', 'mac-x64', 'linux64', 'linux-arm64', 'mac', 'linux'].flatMap(p =>
    [join(shell, `chrome-headless-shell-${p}`, 'chrome-headless-shell'), join(shell, `chrome-${p}`, 'headless_shell')])
  return [join(shell, 'chrome-linux64', 'chrome'), join(shell, 'chrome-linux', 'chrome')]
}

export async function findBrowser(named: string | undefined): Promise<string | undefined> {
  if (named) return (await there(named)) ? named : undefined
  const cache = process.env['PLAYWRIGHT_BROWSERS_PATH'] || (platform() === 'darwin' ? join(homedir(), 'Library/Caches/ms-playwright') : join(homedir(), '.cache/ms-playwright'))
  const build = (name: string) => Number(name.split('-').at(-1))
  const entries = (await readdir(cache).catch(() => [])).filter(n => /^chromium(_headless_shell)?-\d+$/.test(n))
    .sort((a, b) => Number(b.startsWith('chromium_headless')) - Number(a.startsWith('chromium_headless')) || build(b) - build(a))
  const candidates = [
    ...entries.flatMap(e => shells(cache, e)),
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser',
  ]
  for (const path of candidates) if (await there(path)) return path
  return undefined
}
