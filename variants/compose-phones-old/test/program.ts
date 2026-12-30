// The add-on's side of the line, for tests: starts the engine and asks it.
import { spawn } from 'node:child_process'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { TestContext } from 'node:test'
import { fileURLToPath } from 'node:url'
import { type Answer, type Answers, type Ask, type Question, PROTOCOL } from '../src/protocol.ts'
import { findBrowser } from '../src/find-browser.ts'
import type { FontStore } from '../src/fonts.ts'
import { linesOf } from '../src/serve/input.ts'
import { openStore } from '../src/store.ts'

export const sources = fileURLToPath(new URL('../serve.ts', import.meta.url))
export const browser = await findBrowser(undefined)
/** Tests that draw are passed over on a machine without a Chromium, and say so. */
export const drawing = { skip: browser ? false : 'there is no Chromium on this machine' }
/** For drawings that are set in whatever the machine has. */
export const noFonts: FontStore = { wear: async () => ({ cuts: [], unfetched: [], lacking: [], unheld: [] }) }

type Asked<A extends Ask> = Extract<Question, { readonly ask: A }>

export async function start(t: TestContext, program = sources, env: NodeJS.ProcessEnv = process.env) {
  const folder = await mkdtemp(join(tmpdir(), 'design-test-')), kept = openStore(join(folder, 'kept')), drawn = openStore(join(folder, 'drawn'))
  const child = spawn(process.execPath, [program], { stdio: ['pipe', 'pipe', 'inherit'], env }), left = new AbortController()
  const ended = new Promise<number | null>(resolve => { child.once('exit', resolve) })
  t.after(async () => { child.stdin.end(); await ended; await rm(folder, { recursive: true, force: true }) })
  const waiting = new Map<number, (answer: Answer<Ask>) => void>(), strays: Answer<Ask>[] = []
  const hear = async () => {
    for await (const line of linesOf(child.stdout, AbortSignal.any([t.signal, left.signal]))) {
      const answer = JSON.parse(line) as Answer<Ask>, heard = waiting.get(answer.id)
      if (heard) { waiting.delete(answer.id); heard(answer) } else strays.push(answer)
    }
  }
  void hear()
  let last = 0
  const ask = <A extends Ask>(question: Asked<A>): Promise<Answer<A>> => {
    const id = ++last
    return new Promise(resolve => { waiting.set(id, resolve as (answer: Answer<Ask>) => void); child.stdin.write(`${JSON.stringify({ id, ...question })}\n`) })
  }
  /** The answer, where nothing else will do. */
  const told = async <A extends Ask>(question: Asked<A>): Promise<Answers[A]> => {
    const answer = await ask(question)
    if ('no' in answer) throw new Error(`${question.ask}: ${answer.no.why}: ${answer.no.say.join('\n')}`)
    return answer.ok
  }
  return {
    ask, told, kept, drawn, strays, ended, pid: child.pid!,
    write: (text: string) => { child.stdin.write(text) }, close: () => { child.stdin.end() },
    /** From now on nobody reads what it writes. */
    leave: () => { left.abort() },
    hello: (program = browser) => told({ ask: 'hello', protocol: PROTOCOL, kept: join(folder, 'kept'), drawn: join(folder, 'drawn'), fonts: join(folder, 'fonts'), ...(program ? { browser: program } : {}) }),
    draft: async (html: string) => ({ lang: 'ko', order: [], sheet: await kept.put(html), parts: [], pictures: [] }),
  }
}
