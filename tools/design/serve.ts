// The engine as a program that the add-on keeps running. It reads one question
// a line on its input and writes one answer a line on its output, by
// src/protocol.ts, and nothing else there. It ends when its input ends, and
// takes its browser with it.
//
//   node tools/design/serve.ts
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { clearProfiles } from './src/eyes/browser.ts'
import { openFetcher } from './src/fetch.ts'
import { openFonts } from './src/fonts.ts'
import { type Hello, PROTOCOL } from './src/protocol.ts'
import { openAnswers } from './src/serve/answers.ts'
import { openEyes } from './src/serve/browser.ts'
import { openBytes } from './src/serve/bytes.ts'
import { engineId } from './src/serve/engine.ts'
import { openLine, type Studio } from './src/serve/line.ts'
import { Refused, refuse } from './src/serve/refused.ts'

const ending = new AbortController()

async function open({ protocol, kept, drawn, fonts: folder, browser }: Hello): Promise<Studio> {
  if (protocol !== PROTOCOL) refuse('bad_question', `this program speaks protocol ${PROTOCOL}, and not ${protocol}; the two sides are of different builds`)
  await clearProfiles()
  const engine = await engineId(fileURLToPath(new URL('.', import.meta.url))), eyes = openEyes(browser, ending.signal, () => ending.abort()), fonts = openFonts(folder)
  const answers = openAnswers({ bytes: openBytes(kept, drawn), eyes, fonts, fetcher: openFetcher(fonts) })
  // Without a browser every question that needs none has an answer all the same.
  const seen = await eyes.look().then(version => ({ browser: version }), (problem: unknown) => { if (problem instanceof Refused) return { none: problem.say.join('\n') }; throw problem })
  return { hello: { engine, ...seen }, answers }
}

const answer = openLine(open, line => { process.stdout.write(`${line}\n`) })
const pending = new Set<Promise<void>>()
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity })
ending.signal.addEventListener('abort', () => {
  lines.close()
  process.stdin.pause()
  if (typeof process.stdin.unref === 'function') process.stdin.unref()
}, { once: true })
for await (const line of lines) {
  if (ending.signal.aborted) break
  if (!line.trim()) continue
  const work: Promise<void> = answer(line).finally(() => { pending.delete(work) })
  pending.add(work)
}
ending.abort()
await Promise.allSettled(pending)
