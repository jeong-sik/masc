#!/usr/bin/env node
// masc's own browser on the command line. `--version` and `nodejs` answer as
// `ego-browser` does, so masc drives both through the same scripts.
import { spawn } from 'node:child_process'
import { mkdir } from 'node:fs/promises'
import { homedir, platform } from 'node:os'
import { join } from 'node:path'
import { text } from 'node:stream/consumers'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import manifest from './package.json' with { type: 'json' }
import { connect, over, reach } from './src/client.ts'
import { SdkError, reason } from './src/errors.ts'
import { chromiumVersion, findChromium, home } from './src/place.ts'
import { sdk } from './src/sdk.ts'

const USAGE = `masc-browser [--home DIR] [--browser PROGRAM] [--headless] COMMAND

  nodejs [-e SCRIPT]   run a script, from standard input without -e
  login [URL]          open the profile in an ordinary window, to sign in by hand
  quit                 close the browser and its process
  --version            the versions of this program, Chromium and Node.js`

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: { home: { type: 'string' }, browser: { type: 'string' }, headless: { type: 'boolean' }, eval: { type: 'string', short: 'e' }, version: { type: 'boolean' } },
})
// The server passes these variables on (lib/browser_addon_environment.ml), so a login from a shell finds the profile that the Keepers use.
const place = home(values.home ?? (platform() === 'darwin' ? join(homedir(), 'Library/Application Support/masc-browser') : join(process.env['XDG_DATA_HOME'] || join(homedir(), '.local/share'), 'masc-browser')))
const shared = ['--home', place.folder, ...(values.browser === undefined ? [] : ['--browser', values.browser]), ...(values.headless ? ['--headless'] : [])]
const host = [fileURLToPath(import.meta.url), ...shared, 'host']

async function run(script: string): Promise<void> {
  const { call, close } = await connect(place, host)
  Object.assign(globalThis, sdk(call))
  // A module of its own, so that a script can await and import at its top.
  try { await import(`data:text/javascript,${encodeURIComponent(script)}`) } finally { close() }
}

/** Signing in by hand, in a browser that no program drives. */
async function login(url: string): Promise<void> {
  const running = await reach(place.socket)
  running?.destroy()
  if (running) throw new SdkError('the browser runs on this profile; close it with `quit`, then sign in')
  await mkdir(place.folder, { recursive: true, mode: 0o700 })
  const child = spawn(await findChromium(values.browser), [`--user-data-dir=${place.profile}`, '--no-first-run', '--no-default-browser-check', url], { stdio: 'ignore' })
  await new Promise<void>((resolve, reject) => { child.once('exit', () => { resolve() }); child.once('error', reject) })
}

/** Returns once the process that held the browser is gone, so that the next script starts a new one. */
async function quit(): Promise<void> {
  const running = await reach(place.socket)
  if (running === undefined) { console.log('no browser runs'); return }
  const { call, ended } = over(running)
  void call({ on: 'browser' }, 'quit', []).catch(() => undefined)
  await ended
}

async function main(): Promise<void> {
  if (values.version) {
    console.log(`masc-browser ${manifest.version}\n  chromium ${await chromiumVersion(await findChromium(values.browser))}\n  node ${process.version}`)
    return
  }
  const [command, first] = positionals
  switch (command) {
    case 'nodejs': return run(values.eval ?? await text(process.stdin))
    case 'login': return login(first ?? 'about:blank')
    case 'quit': return quit()
    case 'host': return (await import('./src/host.ts')).serve(place, { headless: values.headless ?? false, ...(values.browser === undefined ? {} : { browser: values.browser }) }, () => {
      // The script that started this may be gone by now, and then nobody hears it.
      process.send?.({ ready: true }, () => undefined)
    })
    default: throw new SdkError(USAGE)
  }
}

try {
  await main()
  // Playwright leaves handles open in the process that held the browser.
  if (positionals[0] === 'host') process.exit(0)
} catch (error) {
  console.error(error instanceof SdkError ? error.message : error)
  if (process.send) process.send({ error: reason(error) }, () => { process.exit(1) }); else process.exitCode = 1
}
