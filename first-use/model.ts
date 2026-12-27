// The model of the walk: a small server on this machine that speaks what masc
// speaks to a provider, and answers with what stands in script.ts. Every request
// is kept, because it is what a Keeper really reads.
import { createHash } from 'node:crypto'
import { appendFileSync, writeFileSync } from 'node:fs'
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { found, requests, say } from './journal.ts'
import { type Answer, type Asked, fill, next, said, textOf } from './mind.ts'
import { SCENES } from './script.ts'

export const SERVICE = 'deepseek', MODEL = 'deepseek-flash'

// -- What is kept of a request. --

const size = (value: unknown): number => Buffer.byteLength(typeof value === 'string' ? value : JSON.stringify(value ?? ''))
const PICTURE = /data:image\/([a-z]+);base64,([A-Za-z0-9+/=]+)/g
const table = join(requests, 'sizes.tsv')
const HEAD = ['request', 'what', 'bytes', 'of them the system text', 'of them the tools', 'tools', 'of them the messages', 'messages', 'pictures', 'bytes of the pictures']
writeFileSync(table, `${HEAD.join('\t')}\n`)

let count = 0
const seen = new Set<string>()
function keep(body: string, asked: Asked, what: string): string {
  const number = String(++count).padStart(3, '0')
  let shown = 0, heavy = 0
  const short = body.replace(PICTURE, (_whole, kind: string, data: string) => {
    const bytes = Buffer.from(data, 'base64'), name = `${createHash('sha256').update(bytes).digest('hex').slice(0, 12)}.${kind}`
    if (!seen.has(name)) { seen.add(name); writeFileSync(join(requests, name), bytes) }
    shown++; heavy += data.length
    return `[the picture ${name}, ${bytes.length} bytes]`
  })
  writeFileSync(join(requests, `${number}-${what}.json`), JSON.stringify(JSON.parse(short), null, 1))
  const system = said(asked, 'system').reduce((sum, { content }) => sum + size(textOf(content)), 0)
  const others = (asked.messages ?? []).filter(message => message.role !== 'system')
  appendFileSync(table, `${[number, what, Buffer.byteLength(body), system, size(asked.tools ?? []), asked.tools?.length ?? 0, size(others), others.length, shown, heavy].join('\t')}\n`)
  return number
}

// -- The server. --

export interface Made { readonly scene: string; readonly id: string; readonly tool: string; readonly args: object; readonly at: number; back?: number; told?: string }
/** The calls of the Keeper, in order: when each was made, and when its answer came back with the next request. */
export const calls: Made[] = []
/** What the person said when a scene began, as the Keeper reads it. */
export const heard = new Map<string, string>()
export const jobs = new Map<string, number>()

const ends = new Map(SCENES.map(scene => [scene.name, Promise.withResolvers<void>()]))
/** Comes back when the Keeper has given its last word in this scene. */
export const over = (scene: string): Promise<void> => ends.get(scene)?.promise ?? Promise.reject(new Error(`there is no scene ${scene}`))
/** A scene that will not come any more, so that nobody waits for it. */
export const giveUp = (scene: string): void => { ends.get(scene)?.resolve() }

function answer(body: string): Answer {
  const asked = JSON.parse(body) as Asked, { response_format: form, tools = [] } = asked
  for (const { tool_call_id: id = '', content } of said(asked, 'tool')) {
    const made = calls.find(call => call.id === id && call.back === undefined)
    if (made) { made.back = performance.now(); made.told = textOf(content) }
  }
  if (tools.length === 0) {
    const name = form?.json_schema?.name ?? form?.type ?? 'a-question'
    jobs.set(name, (jobs.get(name) ?? 0) + 1)
    keep(body, asked, `job-${name.replaceAll(/[^\w-]+/g, '-')}`)
    const schema = form?.json_schema?.schema ?? {}
    return { say: form ? JSON.stringify(fill(schema)) : 'OK' }
  }
  const users = said(asked, 'user').map(({ content }) => textOf(content))
  const scene = SCENES.findLast(({ starts }) => users.some(text => text.includes(starts)))
  keep(body, asked, scene ? `keeper-${scene.name}` : 'keeper-else')
  if (!scene) return { say: '네, 알겠습니다.' }
  if (!heard.has(scene.name)) heard.set(scene.name, users.findLast(text => text.includes(scene.starts)) ?? '')
  const comes = next(asked, scene)
  if ('call' in comes) {
    if (!calls.some(({ id }) => id === comes.call.id)) calls.push({ scene: scene.name, id: comes.call.id, tool: comes.call.name, args: comes.call.args, at: performance.now() })
  } else {
    if (comes.lacks !== undefined) found(`the Keeper asked for a tool and is not offered it: ${comes.lacks}`)
    ends.get(scene.name)?.resolve()
  }
  return comes
}

function reply(comes: Answer, asked: Asked, response: ServerResponse): void {
  const calling = 'call' in comes ? [{ id: comes.call.id, type: 'function', function: { name: comes.call.name, arguments: JSON.stringify(comes.call.args) } }] : undefined
  const message = { role: 'assistant', content: 'say' in comes ? comes.say : null, ...(calling && { tool_calls: calling }) }
  const finish = calling ? 'tool_calls' : 'stop', usage = { prompt_tokens: 1000, completion_tokens: 50, total_tokens: 1050 }
  const head = { id: `stand-in-${count}`, model: MODEL, created: 0 }
  if (!asked.stream) {
    response.setHeader('content-type', 'application/json')
    response.end(JSON.stringify({ ...head, object: 'chat.completion', choices: [{ index: 0, message, finish_reason: finish }], usage }))
    return
  }
  const chunk = (delta: object, more: object) => response.write(`data: ${JSON.stringify({ ...head, object: 'chat.completion.chunk', choices: [{ index: 0, delta, ...more }] })}\n\n`)
  response.setHeader('content-type', 'text/event-stream')
  chunk({ ...message, ...(calling && { tool_calls: calling.map((call, index) => ({ index, ...call })) }) }, { finish_reason: null })
  response.write(`data: ${JSON.stringify({ ...head, object: 'chat.completion.chunk', choices: [{ index: 0, delta: {}, finish_reason: finish }], usage })}\n\n`)
  response.end('data: [DONE]\n\n')
}

const bodyOf = async (request: IncomingMessage): Promise<string> => {
  const pieces: Buffer[] = []
  for await (const piece of request) pieces.push(piece as Buffer)
  return Buffer.concat(pieces).toString()
}

const listens = createServer((request, response) => {
  void (async () => {
    if (request.method === 'GET') {
      response.setHeader('content-type', 'application/json')
      response.end(JSON.stringify({ object: 'list', data: [{ id: MODEL, object: 'model', context_length: 1048576, supported_parameters: ['tools'] }] }))
      return
    }
    const body = await bodyOf(request)
    reply(answer(body), JSON.parse(body) as Asked, response)
  })().catch((problem: unknown) => {
    say(`  X the stand-in for the model: ${String(problem)}`)
    if (!response.headersSent) response.statusCode = 500
    response.end()
  })
})
await new Promise<void>(done => { listens.listen(0, '127.0.0.1', done) })
export const address = `http://127.0.0.1:${(listens.address() as AddressInfo).port}/v1`
export function close(): void { listens.close(); listens.closeAllConnections() }
