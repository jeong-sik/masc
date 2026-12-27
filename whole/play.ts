// One Keeper's call after another, as masc passes them on. What comes back is
// written down as it came, and what must never be otherwise is checked.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative, resolve } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { setTimeout as pause } from 'node:timers/promises'
import { isDeepStrictEqual, parseArgs } from 'node:util'
import { sizeOfWebp } from './pictures.ts'
import { running, staying, startWorker, under, type Worker } from './worker.ts'

const { values } = parseArgs({ options: { worker: { type: 'string' }, package: { type: 'string' }, out: { type: 'string' } } })
const needed = (name: 'worker' | 'package' | 'out') => {
  const path = values[name]
  if (!path) throw new Error('usage: node whole/host.ts --worker FILE --package FOLDER --out FOLDER')
  return resolve(path)
}
const program = needed('worker'), out = needed('out')
/** The package as it is installed, with the engine in it. */
export const carried = needed('package')
/** Everything that this run makes lies in here, but what somebody is to read. */
export const room = mkdtempSync(join(tmpdir(), 'design-whole-'))
export const shared = join(room, 'shared')
mkdirSync(out, { recursive: true })

const transcript = join(out, 'transcript.txt'), table = join(out, 'calls.tsv')
writeFileSync(table, 'call\tkeeper\ttool\tseconds\tbytes\tpictures\tpicture bytes\trefused\n')

// -- What is checked. --

const checks: { readonly what: string; readonly ok: boolean; readonly detail: string }[] = []
/** What is for somebody to judge: how long each answer took, and which ones show half of a letter as U+FFFD. */
const took: { readonly number: string; readonly seconds: number }[] = [], halved: string[] = []

export function check(what: string, ok: boolean, detail: unknown = ''): void {
  checks.push({ what, ok, detail: String(detail) })
  if (!ok) console.log(`  FAILED  ${what}${detail === '' ? '' : `\n          ${String(detail).replaceAll('\n', '\n          ')}`}`)
}

/** Prints what came of all of it, and says whether anything failed. */
export function summed(): boolean {
  const failed = checks.filter(c => !c.ok)
  writeFileSync(join(out, 'checks.txt'), checks.map(({ what, ok, detail }) => `${ok ? 'ok    ' : 'FAILED'}  ${what}${detail ? `  (${detail.replaceAll('\n', ' | ')})` : ''}\n`).join(''))
  console.log(`\n${checks.length - failed.length} of ${checks.length} checks are kept`)
  for (const { what, detail } of failed) console.log(`FAILED  ${what}${detail ? `: ${detail}` : ''}`)
  const SLOWEST = 12
  console.log(`the slowest: ${took.toSorted((a, b) => b.seconds - a.seconds).slice(0, SLOWEST).map(c => `${c.number} ${c.seconds.toFixed(1)} s`).join(', ')}`)
  console.log(`half of a letter is shown in: ${halved.join(', ') || 'none'}`)
  return failed.length > 0
}

/** One part of the play. When it breaks off, the next one is played all the same. */
export async function part(title: string, play: () => Promise<void>): Promise<void> {
  console.log(`\n## ${title}`)
  appendFileSync(transcript, `\n\n${'#'.repeat(100)}\n## ${title}\n`)
  if (worker?.isOver()) { check(`${title}: the worker is still there`, false); await begin() }
  try { await play() } catch (problem) { check(`${title}: is played to its end`, false, problem instanceof Error ? problem.stack : problem) }
}

// -- What a tool says that it takes. masc checks a call by it before it is sent. --

interface Schema { readonly [word: string]: unknown }
const SILENT = new Set(['description', 'title', '$schema'])

function misfits(schema: Schema, value: unknown, at: string): string[] {
  const object = typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Record<string, unknown> : undefined
  return Object.entries(schema).flatMap(([word, says]): string[] => {
    const wrong = (why: string) => [`${at} ${why}`]
    switch (word) {
      case 'type': {
        const is = object ? 'object' : Array.isArray(value) ? 'array' : value === null ? 'null' : typeof value
        return is === says || (says === 'integer' && Number.isSafeInteger(value)) ? [] : wrong(`is no ${String(says)}`)
      }
      case 'properties': return Object.entries(says as Record<string, Schema>).flatMap(([name, of]) => object && Object.hasOwn(object, name) ? misfits(of, object[name], `${at}.${name}`) : [])
      case 'required': return (says as string[]).filter(name => object && !Object.hasOwn(object, name)).map(name => `${at} has no ${name}`)
      case 'additionalProperties': return says === false && object ? Object.keys(object).filter(name => !Object.hasOwn((schema['properties'] ?? {}) as object, name)).map(name => `${at} has a ${name}`) : []
      case 'items': return Array.isArray(value) ? value.flatMap((item, i) => misfits(says as Schema, item, `${at}[${i}]`)) : []
      case 'minItems': return Array.isArray(value) && value.length < Number(says) ? wrong(`holds fewer than ${String(says)}`) : []
      case 'maxItems': return Array.isArray(value) && value.length > Number(says) ? wrong(`holds more than ${String(says)}`) : []
      case 'minLength': return typeof value === 'string' && [...value].length < Number(says) ? wrong(`is shorter than ${String(says)}`) : []
      case 'maxLength': return typeof value === 'string' && [...value].length > Number(says) ? wrong(`is longer than ${String(says)}`) : []
      case 'minimum': return typeof value === 'number' && value < Number(says) ? wrong(`is less than ${String(says)}`) : []
      case 'maximum': return typeof value === 'number' && value > Number(says) ? wrong(`is more than ${String(says)}`) : []
      case 'enum': return (says as unknown[]).includes(value) ? [] : wrong(`is none of ${JSON.stringify(says)}`)
      case 'const': return says === value ? [] : wrong(`is not ${JSON.stringify(says)}`)
      case 'oneOf': { const fits = (says as Schema[]).filter(one => !misfits(one, value, at).length).length; return fits === 1 ? [] : wrong(`fits ${fits} of its kinds`) }
      default: return SILENT.has(word) || word.startsWith('x-') ? [] : wrong(`is told in a word that this program does not know: ${word}`)
    }
  })
}

// -- The worker. --

interface Tool { readonly name: string; readonly inputSchema: Schema }
interface Content { readonly type: string; readonly text?: string; readonly data?: string; readonly mimeType?: string; readonly resource?: { readonly uri: string; readonly blob?: string } }
interface Result { readonly content?: readonly Content[]; readonly isError?: boolean; readonly structuredContent?: unknown; readonly _meta?: unknown }

export let worker: Worker
let tools = new Map<string, Schema>(), records = ''
/** The first workers have neither a board nor questions for people. */
export const offers = (tool: string): boolean => tools.has(tool)
/** Nor does every one take what a newer one takes. */
export const takes = (tool: string, args: object): boolean => { const schema = tools.get(tool); return !!schema && !misfits(schema, args, tool).length }

interface Begin { readonly state?: string; readonly options?: readonly string[]; readonly folder?: string; readonly env?: Readonly<Record<string, string>> }

/** Starts the worker, on the records that are there. */
export async function begin({ state = join(room, 'state'), options = ['--folder', shared], folder = carried, env = {} }: Begin = {}): Promise<void> {
  const from = performance.now()
  mkdirSync(state, { recursive: true })
  records = join(state, 'design-1.sqlite3')
  worker = startWorker(program, ['--state-dir', state, ...options], { folder, env, log: join(out, 'worker.log') })
  const { result: hello } = await worker.ask('initialize', { protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'whole', version: '1' } })
  worker.tell('notifications/initialized')
  const { result: list } = await worker.ask('tools/list', {})
  writeFileSync(join(out, 'tools.json'), JSON.stringify({ hello, list }, null, 2))
  tools = new Map((list as { readonly tools: readonly Tool[] }).tools.map(tool => [tool.name, tool.inputSchema]))
  console.log(`  the worker is there after ${((performance.now() - from) / 1000).toFixed(1)} s`)
}

/** Ends the worker as masc does, and sees to it that nothing of it stays. */
export async function end(): Promise<void> {
  if (worker.isOver()) return
  const all = under(worker.pid!), from = performance.now()
  worker.hangUp()
  const how = await Promise.race([worker.over, pause(20_000).then(() => 'it did not')])
  check('the worker ends by itself when its input ends', how === 'exit 0', `${how}, after ${((performance.now() - from) / 1000).toFixed(1)} s`)
  if (!worker.isOver()) process.kill(worker.pid!, 'SIGKILL')
  const still = await staying(all, 10)
  check('the worker leaves no program behind', !still.length, still.map(p => p.command.slice(0, 160)).join('\n'))
  check('the worker sends nothing but answers', !worker.odd.length, worker.odd.join('\n'))
}

// -- Calls. --

const MOST_BYTES = 12_000
/** A long text of a call is cut where somebody reads all of the calls. Each stands whole in a file of its own. */
const cut = (most: number) => (_name: string, value: unknown) => typeof value === 'string' && value.length > most ? `${value.slice(0, most).toWellFormed()}… (${value.length} in all)` : value

let calls = 0
const numbered = (name: string) => `${String(++calls).padStart(3, '0')}-${name}`
const entry = (head: string, ...parts: readonly string[]) => appendFileSync(transcript, `\n${'='.repeat(100)}\n${head}\n${parts.map(text => `${'-'.repeat(100)}\n${text}\n`).join('')}`)

export interface Told { readonly text: string; readonly pictures: readonly Buffer[]; /** Whole files that come along, such as the tar of a release. */ readonly files: readonly Buffer[]; readonly refused: boolean }

export async function call(name: string, keeper: string, tool: string, args: object): Promise<Told> {
  const number = numbered(name), schema = tools.get(tool)
  const odd = schema ? misfits(schema, args, 'the call') : [`there is no ${tool}`]
  check(`${number}: fits what ${tool} says that it takes`, !odd.length, odd.join('\n'))
  writeFileSync(join(out, `${number}.request.json`), JSON.stringify({ keeper, tool, arguments: args }, null, 2))
  const envelope = { tool, arguments: args, caller: { kind: 'keeper', name: keeper } }
  const { result, seconds } = await worker.ask('tools/call', { name: 'lane_call', arguments: envelope }).catch((problem: Error) => {
    entry(`${number}   ${keeper}, ${tool}`, JSON.stringify(args, cut(160)), `No answer: ${problem.message}`)
    throw problem
  })
  const { content = [], isError: refused = false, _meta } = result as Result
  const [first, ...more] = content, text = first?.text ?? '', bytes = Buffer.byteLength(text)
  const isPicture = (c: Content) => c.type === 'image' && c.mimeType === 'image/webp', files = more.flatMap(c => (c.type === 'resource' && c.resource?.blob !== undefined ? [Buffer.from(c.resource.blob, 'base64')] : []))
  check(`${number}: is one text, and WebP pictures and files after it`, first?.type === 'text' && more.filter(isPicture).length + files.length === more.length, content.map(c => c.type).join(', '))
  check(`${number}: has at most ${MOST_BYTES} bytes`, bytes > 0 && bytes <= MOST_BYTES, bytes)
  const pictures = more.filter(isPicture).map(c => Buffer.from(c.data ?? '', 'base64')), shown = pictures.map((picture, i) => {
    const file = `${number}-${i + 1}.webp`, size = sizeOfWebp(picture)
    writeFileSync(join(out, file), picture)
    check(`${number}: picture ${i + 1} is whole`, typeof size !== 'string', typeof size === 'string' ? size : '')
    return `[${file}: ${typeof size === 'string' ? size : `${size.width}x${size.height}px`}, ${Math.ceil(picture.length / 1024)} KB]`
  })
  writeFileSync(join(out, `${number}.txt`), text)
  took.push({ number, seconds })
  if (text.includes('\ufffd')) halved.push(number)
  const told = [keeper, tool, `${seconds.toFixed(1)} s`, `${bytes} bytes`, ...(pictures.length ? [`${pictures.length} pictures`] : []), ...files.map(file => `a file of ${file.length} bytes`), ...(refused ? ['refused'] : [])].join(', ')
  entry(`${number}   ${told}`, JSON.stringify(args, cut(160)), [text, ...shown, ...(_meta === undefined ? [] : [`[masc hears: ${JSON.stringify(_meta)}]`])].join('\n'))
  appendFileSync(table, [number, keeper, tool, seconds.toFixed(2), bytes, pictures.length, pictures.reduce((sum, p) => sum + p.length, 0), refused ? 'refused' : ''].join('\t') + '\n')
  console.log(`  ${number}: ${told}`)
  return { text, pictures, files, refused }
}

/** Some calls take longer than an answer waits. Then the Keeper sends the same call again, as it was told to. */
export async function patiently(name: string, keeper: string, tool: string, args: object): Promise<Told> {
  const MOST_CALLS = 10, LATER = /Send the same call again|The same call shows it later/
  for (let count = 1; ; count++) {
    const told = await call(count === 1 ? name : `${name}-${count}`, keeper, tool, args)
    if (!LATER.test(told.text) || count === MOST_CALLS) return told
  }
}

/** What masc asks for itself. */
export async function host<T>(tool: string, args: object): Promise<T> {
  const odd = misfits(tools.get(tool) ?? { missing: tool }, args, tool)
  if (odd.length) check(`${tool}: fits what it says that it takes`, false, odd.join('\n'))
  const { result } = await worker.ask('tools/call', { name: tool, arguments: args })
  const { structuredContent, isError, content = [] } = result as Result
  if (isError || structuredContent === undefined) throw new Error(`${tool}: ${content.map(c => c.text).join(' ')}`)
  return structuredContent as T
}

/** Writes down what masc was told, beside what the Keepers were. */
export function note(name: string, asked: string, answer: unknown): void {
  const number = numbered(name)
  writeFileSync(join(out, `${number}.json`), JSON.stringify(answer, null, 2))
  entry(`${number}   masc, ${asked}`, JSON.stringify(answer, cut(400), 2))
}

// -- What is kept, as the operator's board has it. --

export interface Shot { readonly frame: string; readonly width: number; readonly height: number; readonly picture: string; readonly glance: string }
export interface Draft { readonly n: number; readonly state: 'drawn' | 'drawing' | 'not_drawn'; readonly why?: string; readonly shots: readonly Shot[] }
export interface Pin { readonly id: number; readonly draft: number; readonly mark?: string; readonly on?: string }
export interface Design { readonly design: string; readonly drafts: readonly Draft[]; readonly pins: readonly Pin[]; readonly readers: readonly string[] }
export interface Operated<T> { readonly status: 'confirmed' | 'failed_before_effect'; readonly result: T & { readonly code?: string; readonly message?: string } }

export const operate = <T>(action: object): Promise<Operated<T>> => host<Operated<T>>('lane_operator', { action })

/** A picture or a release, as the operator gets it. */
export async function inPieces(sha: string): Promise<Buffer> {
  const pieces: Buffer[] = []
  for (let next: number | undefined = 0; next !== undefined;) {
    const { status, result }: Operated<{ readonly base64: string; readonly next?: number }> = await operate({ kind: 'picture', sha, from: next })
    if (status !== 'confirmed') throw new Error(`${sha}: ${result.message}`)
    pieces.push(Buffer.from(result.base64, 'base64'))
    next = result.next
  }
  return Buffer.concat(pieces)
}

// -- What went out. --

interface Released { readonly version: string; readonly draft: number; readonly tar: string }
/** What a release says of itself. */
interface About { readonly version: string; readonly story: readonly string[]; readonly files: Readonly<Record<string, { readonly sha256: string }>> }
export interface Out { readonly tar: Buffer; readonly files: ReadonlyMap<string, Buffer>; readonly about: About }

export const sha256 = (bytes: Buffer): string => createHash('sha256').update(bytes).digest('hex')

/** Gives a draft out, and opens what the operator can then take home with the tar of this machine. */
export async function goesOut(name: string, keeper: string, args: { readonly draft: string; readonly note?: string; readonly print?: object }): Promise<Out> {
  const { text, files: along, refused } = await patiently(name, keeper, 'design_release', args)
  const [, design = '', version] = /^(\S+)@(\d+\.\d+\.\d+) is out/.exec(text) ?? []
  if (refused || version === undefined) throw new Error(`${name}: ${text}`)
  const { result } = await operate<{ readonly releases: readonly Released[] }>({ kind: 'design', design })
  const kept = result.releases.find(release => release.version === version)
  if (!kept) throw new Error(`${name}: the operator has no ${design}@${version}`)
  const tar = await inPieces(kept.tar), folder = join(room, 'out', name)
  check(`${name}: whoever gives it out gets the file that the operator gets`, along.length === 1 && along[0]!.equals(tar), `${along.length} files`)
  mkdirSync(folder, { recursive: true })
  execFileSync('tar', ['-xf', '-', '-C', folder], { input: tar })
  check(`${name}: lies in a folder of its own`, readdirSync(folder).join() === design, readdirSync(folder).join())
  const paths = readdirSync(folder, { recursive: true, withFileTypes: true }).filter(entry => entry.isFile()).map(entry => join(entry.parentPath, entry.name))
  const files = new Map(paths.map(path => [relative(join(folder, design), path), readFileSync(path)]))
  const about = JSON.parse(files.get('release.json')?.toString() ?? '{}') as About, listed = Object.entries(about.files ?? {})
  const odd = [...listed.filter(([path, { sha256: sum }]) => { const file = files.get(path); return !file || sha256(file) !== sum }).map(([path]) => path), ...[...files.keys()].filter(path => path !== 'release.json' && !about.files?.[path])]
  check(`${name}: its list names each of its files as it is`, listed.length > 0 && !odd.length, odd.join(', '))
  check(`${name}: says its version itself`, about.version === version, about.version)
  return { tar, files, about }
}

/** The numbers of the drafts of each design, newest first, out of the tables themselves. */
function numbers(): Record<string, readonly number[]> {
  if (!existsSync(records)) return {}
  const db = new DatabaseSync(records, { readOnly: true })
  try {
    const rows = db.prepare('SELECT design, n FROM drafts ORDER BY design, n DESC').all() as unknown as readonly { readonly design: string; readonly n: number }[]
    return Object.fromEntries(Map.groupBy(rows, row => row.design).entries().map(([design, of]) => [design, of.map(row => row.n)]))
  } finally { db.close() }
}

export async function designCalled(name: string): Promise<Design | undefined> {
  const { status, result } = await operate<Design>({ kind: 'design', design: name })
  return status === 'confirmed' ? result : undefined
}
export const newest = async (design: string): Promise<number> => offers('lane_operator') ? (await designCalled(design))?.drafts[0]?.n ?? 0 : numbers()[design]?.[0] ?? 0

/** How many drafts each design has. */
async function everything(): Promise<Record<string, number>> {
  if (!offers('lane_operator')) return Object.fromEntries(Object.entries(numbers()).map(([design, of]) => [design, of.length]))
  const { result } = await operate<{ readonly designs: readonly { readonly design: string; readonly drafts: number }[] }>({ kind: 'board' })
  return Object.fromEntries(result.designs.map(d => [d.design, d.drafts]))
}

// -- Calls of which it is known what they keep. --

/**
 * A call that makes one draft of a design. Gives its number. A program that draws and is still starting can take
 * longer than a call waits. Then the call is refused and nothing is kept, and the Keeper sends it again, as it was
 * told to. A call that kept its draft is never sent again.
 */
export async function keeps(name: string, keeper: string, tool: string, args: object, design: string): Promise<number> {
  const MOST_CALLS = 10, before = await newest(design)
  let told = await call(name, keeper, tool, args)
  for (let count = 2; told.refused && told.text.includes('Send the same call again') && count <= MOST_CALLS; count++) told = await call(`${name}-${count}`, keeper, tool, args)
  const after = await newest(design)
  check(`${name}: makes one draft`, !told.refused && after === before + 1, `${before} before, ${after} after`)
  return after
}

/** A call that was made before, so that it makes nothing. */
export async function stays(name: string, keeper: string, tool: string, args: object): Promise<Told> {
  const before = await everything(), told = await call(name, keeper, tool, args), after = await everything()
  check(`${name}: is answered, and makes nothing`, !told.refused && isDeepStrictEqual(after, before), JSON.stringify({ before, after }))
  return told
}

/** A call that is wrong. It is refused, and nothing of it is kept. */
export async function refused(name: string, keeper: string, tool: string, args: object): Promise<Told> {
  const before = await everything(), told = await call(name, keeper, tool, args), after = await everything()
  check(`${name}: is refused, and keeps nothing`, told.refused && isDeepStrictEqual(after, before), JSON.stringify({ before, after }))
  return told
}

/** A drawing can take longer than an answer waits. Then the Keeper looks again, as it was told to. */
export async function drawn(name: string, keeper: string, design: string, n: number): Promise<void> {
  const MOST_LOOKS = 10
  for (let looks = 0; ; looks++) {
    if (!offers('lane_operator')) {
      const { pictures } = await call(`${name}-look-again`, keeper, 'design_look', { of: [`${design}/${n}`] })
      if (!pictures.length && looks < MOST_LOOKS) continue
      check(`${name}: ${design}/${n} is drawn`, pictures.length === 1)
      return
    }
    const found = (await designCalled(design))?.drafts.find(draft => draft.n === n)
    if (found?.state !== 'drawing' || looks === MOST_LOOKS) { check(`${name}: ${design}/${n} is drawn`, found?.state === 'drawn', `${found?.state}, ${found?.why ?? ''}`); return }
    await call(`${name}-look-again`, keeper, 'design_look', { of: [`${design}/${n}`] })
  }
}

/** Reads a text to its end, each time with the call that the last line of the answer names. */
export async function whole(name: string, keeper: string, args: { readonly of: string; readonly what: string }): Promise<string> {
  const pieces: Buffer[] = []
  for (let ask: { readonly from?: number } = args, from = 0, count = 1; ; count++) {
    const { text, refused } = await call(count === 1 ? name : `${name}-${count}`, keeper, 'design_read', ask)
    if (refused) throw new Error(`${name}: ${text}`)
    // The first line is a title.
    const lines = text.split('\n').slice(1), [, left, next] = /^(\d+) more bytes: design_read (\{.*\})$/.exec(lines.at(-1)!) ?? []
    if (next === undefined) { pieces.push(Buffer.from(lines.join('\n'))); return Buffer.concat(pieces).toString('utf8') }
    const piece = Buffer.from(lines.slice(0, -1).join('\n')), on = JSON.parse(next) as { readonly from: number }
    // A piece that ends with a line does not show the end of that line.
    const ends = on.from - from === piece.length + 1
    check(`${name}: piece ${count} ends where the next one begins`, ends || on.from - from === piece.length, `${from} to ${on.from}, ${piece.length} bytes shown, ${left} left`)
    pieces.push(piece, Buffer.from(ends ? '\n' : ''))
    ask = on
    from = on.from
  }
}

/** Whatever a Keeper sends, the engine lives on. */
export async function engineLives(name: string, play: () => Promise<unknown>): Promise<void> {
  const before = running(worker)?.engine.pid
  await play()
  const after = running(worker)?.engine.pid
  check(`${name}: the engine lives on`, before !== undefined && before === after, `${before} before, ${after} after`)
}
