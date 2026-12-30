// Runs scripts the way masc does: each in a process of its own, against a
// browser that goes on between them. The program can be masc's own browser or
// ego, so both answer the same checks:
//   pnpm test                               masc's own, without a window
//   node test/contract.test.ts --window     masc's own, on this screen
//   node test/contract.test.ts --built      the one file that is installed (add --window for this screen)
//   node test/contract.test.ts ego-browser  the ego that is installed here
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { copyFile, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { type RequestListener, createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import type { Sdk } from '../src/sdk.ts'

const CLI = fileURLToPath(new URL('../cli.ts', import.meta.url)), BUILT = fileURLToPath(new URL('../dist/masc-browser', import.meta.url))
const MARK = 'answer of the script '
const LIMIT_MS = 60_000

export interface Program {
  own: boolean
  /** A person could see it. */
  shown: boolean
  folder: string
  command: (...args: string[]) => Promise<{ code: number | null; output: string }>
  /** Starts the browser with a script, and stops that script before the browser is there. */
  interrupt: () => Promise<void>
  /** Ends the process that holds a browser before that browser has answered, and says whether the browser ended too. */
  abandon: () => Promise<boolean>
  /** Puts another build in the place of the installed file, as an install does. */
  upgrade: (() => Promise<void>) | undefined
  /** Which file runs the next scripts: the installed one, or a copy of the build before it that lies elsewhere. */
  use: (file: 'installed' | 'copy') => void
  /** Runs the function in a script's process. It sees the SDK and its one argument, and nothing of this file. */
  script: <A, T>(body: (sdk: Sdk, argument: A) => Promise<T>, argument: A) => Promise<T>
  end: () => Promise<void>
}

export async function program(): Promise<Program> {
  const { values: { window, built }, positionals: [named] } = parseArgs({ allowPositionals: true, options: { window: { type: 'boolean' }, built: { type: 'boolean' } } })
  const own = named === undefined, shown = !own || window === true
  // A short path: a Unix socket goes into it.
  const folder = await mkdtemp(join(tmpdir(), 'mb-')), installed = built ? join(folder, 'masc-browser') : CLI, copy = join(folder, 'copy')
  let cli = installed
  // Away from the sources, as where it is installed.
  if (built) for (const file of [installed, copy]) await copyFile(BUILT, file)
  const start = (...args: string[]) => {
    const [file, first] = own ? [process.execPath, [cli, '--home', join(folder, 'home'), ...(shown ? [] : ['--headless'])]] : [named, []]
    return spawn(file, [...first, ...args], { stdio: ['ignore', 'pipe', 'pipe'], timeout: LIMIT_MS })
  }
  const command = (...args: string[]) => new Promise<{ code: number | null; output: string }>((resolve, reject) => {
    const child = start(...args)
    let output = ''
    for (const stream of [child.stdout, child.stderr]) stream.setEncoding('utf8').on('data', (chunk: string) => { output += chunk })
    child.once('error', reject)
    child.once('close', code => { resolve({ code, output }) })
  })
  return {
    own, shown, folder, command,
    interrupt: async () => {
      const script = start('nodejs', '-e', ''), starting = join(folder, 'home', 'starting')
      for (let holder = script.pid; holder === script.pid; await pause(5)) {
        assert.equal(script.exitCode, null, 'the script ended before its browser was seen to start')
        holder = Number(await readFile(starting, 'utf8').catch(() => '')) || script.pid
      }
      script.kill('SIGKILL')
    },
    abandon: async () => {
      const silent = join(folder, 'silent'), at = join(folder, 'silent.pid')
      await writeFile(silent, `#!/bin/sh\necho $$ > '${at}'\nexec sleep 60\n`, { mode: 0o755 })
      const host = spawn(process.execPath, [cli, '--home', join(folder, 'other'), '--browser', silent, '--headless', 'host'], { stdio: 'ignore', timeout: LIMIT_MS })
      const ended = new Promise(resolve => { host.once('exit', resolve) })
      let pid = 0
      for (; pid === 0; await pause(20)) {
        assert.equal(host.exitCode, null, 'the process ended before its browser started')
        pid = Number(await readFile(at, 'utf8').catch(() => ''))
      }
      host.kill()
      await ended
      for (let tries = 0; tries < 100; tries++, await pause(20)) try { process.kill(pid, 0) } catch { return true }
      return false
    },
    upgrade: built ? async () => {
      await writeFile(`${installed}.new`, `${await readFile(installed, 'utf8')}// another build\n`, { mode: 0o755 })
      await rename(`${installed}.new`, installed)
    } : undefined,
    use: file => { cli = file === 'copy' ? copy : installed },
    script: async (body, argument) => {
      const names = ['taskSpace', 'claimTaskSpace', 'takeOverTaskSpace', 'listTaskSpaces', 'profiles']
      const { code, output } = await command('nodejs', '-e',
        // A variable is awaited, because `await (f)(x)` is also a call of a function named await, and ego's Node.js reads it so.
        `const answer = (${body.toString()})({${names.join(',')}}, ${JSON.stringify(argument)})\nconst value = await answer\nconsole.log(${JSON.stringify(MARK)} + JSON.stringify({value}))`)
      const answer = output.split('\n').find(line => line.startsWith(MARK))
      assert.ok(answer !== undefined, `the script gave no answer (exit ${code}):\n${output}`)
      return (JSON.parse(answer.slice(MARK.length)) as { value: never }).value
    },
    end: async () => {
      if (own) await command('quit')
      await rm(folder, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
    },
  }
}

export interface Site { at: string; close: () => void }
/** Serves the pages of a test on this machine. */
export async function site(pages: Record<string, string | RequestListener>): Promise<Site> {
  const server = createServer((request, response) => {
    const page = pages[new URL(request.url ?? '/', 'http://site').pathname]
    if (page === undefined) { response.writeHead(404).end(); return }
    if (typeof page === 'function') { page(request, response); return }
    response.setHeader('content-type', 'text/html; charset=utf-8')
    response.end(`<!doctype html><meta charset="utf-8">${page}`)
  })
  await new Promise<void>(resolve => { server.listen(0, '127.0.0.1', resolve) })
  return { at: `http://127.0.0.1:${(server.address() as AddressInfo).port}`, close: () => { server.close(); server.closeAllConnections() } }
}
