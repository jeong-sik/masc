// Runs scripts the way masc does: each in a process of its own, against a
// browser that goes on between them. The program can be masc's own browser or
// ego, so both answer the same checks:
//   pnpm test                               masc's own, without a window
//   node test/contract.test.ts --window     masc's own, on this screen
//   node test/contract.test.ts ego-browser  the ego that is installed here
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { type RequestListener, createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import type { Sdk } from '../src/sdk.ts'

const CLI = fileURLToPath(new URL('../cli.ts', import.meta.url))
const MARK = 'answer of the script '
const LIMIT_MS = 60_000
const WINDOW = '--window'

export interface Program {
  own: boolean
  /** A person could see it. */
  shown: boolean
  folder: string
  command: (...args: string[]) => Promise<{ code: number | null; output: string }>
  /** Starts the browser with a script, and stops that script before the browser is there. */
  interrupt: () => Promise<void>
  /** Runs the function in a script's process. It sees the SDK and its one argument, and nothing of this file. */
  script: <A, T>(body: (sdk: Sdk, argument: A) => Promise<T>, argument: A) => Promise<T>
  end: () => Promise<void>
}

export async function program(named: string | undefined = process.argv[2]): Promise<Program> {
  const own = named === undefined || named === WINDOW, shown = named !== undefined
  // A short path: a Unix socket goes into it.
  const folder = await mkdtemp(join(tmpdir(), 'mb-'))
  const start = (...args: string[]) => {
    const [file, first] = own ? [process.execPath, [CLI, '--home', join(folder, 'home'), ...(shown ? [] : ['--headless'])]] : [named, []]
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
      for (let holder = script.pid; holder === script.pid; await pause(5)) holder = Number(await readFile(starting, 'utf8').catch(() => '')) || script.pid
      script.kill('SIGKILL')
    },
    script: async (body, argument) => {
      const names = ['taskSpace', 'claimTaskSpace', 'takeOverTaskSpace', 'listTaskSpaces', 'profiles']
      const { code, output } = await command('nodejs', '-e',
        `console.log(${JSON.stringify(MARK)} + JSON.stringify({value: await (${body.toString()})({${names.join(',')}}, ${JSON.stringify(argument)})}))`)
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
