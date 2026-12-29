// Runs the board's own code for fetching pictures (design-line.ts, design-pictures.ts) from one checkout against a
// stand-in for the way there and back, the worker and the bandwidth. Nothing of the server or of a browser takes part.
import { createHash, randomBytes } from 'node:crypto'
import { existsSync } from 'node:fs'
import { registerHooks } from 'node:module'
import { fileURLToPath, pathToFileURL } from 'node:url'

// DEPS is a checkout whose dashboard has its packages installed.
const [label, root, deps = root] = process.argv.slice(2)
registerHooks({
  resolve(specifier, context, next) {
    if (specifier.startsWith('.') && context.parentURL) {
      const at = fileURLToPath(new URL(specifier, context.parentURL))
      for (const end of ['.ts', '/index.ts']) if (existsSync(at + end)) return next(pathToFileURL(at + end).href, context)
    } else if (context.parentURL?.includes('/dashboard/src/')) {
      return next(specifier, { ...context, parentURL: pathToFileURL(`${deps}/dashboard/package.json`).href })
    }
    return next(specifier, context)
  },
})
const src = (path) => import(pathToFileURL(`${root}/dashboard/src/${path}`).href)
const { openLine } = await src('workspaces/design-board/design-line.ts')
const { openShelf } = await src('workspaces/design-board/design-pictures.ts')
const { ok } = await src('lib/result.ts')

const sleep = (ms) => new Promise((done) => setTimeout(done, ms))
const PIECE = 786_432, TOGETHER = 524_288, SIZE = 43_000, WORKER_MS = 3

async function open({ count, rtt, mbps }) {
  const files = Array.from({ length: count }, () => randomBytes(SIZE))
  const shas = files.map((bytes) => createHash('sha256').update(bytes).digest('hex'))
  const kept = new Map(shas.map((sha, index) => [sha, files[index]]))
  const piece = (sha, from) => {
    const bytes = kept.get(sha), part = bytes.subarray(from, from + PIECE), next = from + part.length
    return { sha, type: 'image/webp', bytes: bytes.length, from, base64: part.toString('base64'), ...(next < bytes.length ? { next } : {}) }
  }
  const together = (asked) => {
    const given = []
    let taken = 0
    for (const { sha, from } of asked) {
      const one = piece(sha, from), size = (one.next ?? one.bytes) - from
      if (taken > 0 && taken + size > TOGETHER) break
      taken += size
      given.push(one)
    }
    return { pictures: given }
  }
  let requests = 0, worker = Promise.resolve(), pipe = Promise.resolve()
  const line = openLine(async (action) => {
    requests += 1
    await sleep(rtt / 2)
    await (worker = worker.then(() => sleep(WORKER_MS)))          // one call at a time
    const result = action.kind === 'picture' ? piece(action.sha, action.from ?? 0) : together(action.of)
    const bits = JSON.stringify(result).length * 8
    await (pipe = pipe.then(() => sleep(bits / (mbps * 1000))))   // one connection
    await sleep(rtt / 2)
    return ok({ status: 'confirmed', result })
  })
  const shelf = openShelf(line, async () => ({ url: 'blob:one' }))
  const began = performance.now()
  let first
  shelf.want(shas)
  for (;;) {
    const kinds = shas.map((sha) => shelf.picture(sha).value.kind)
    if (first === undefined && kinds.includes('here')) first = performance.now() - began
    if (kinds.includes('failed')) throw new Error('a picture failed')
    if (kinds.every((kind) => kind === 'here')) break
    await sleep(1)
  }
  return { requests, first, all: performance.now() - began }
}
const middle = (list) => list.toSorted((one, other) => one - other)[Math.floor(list.length / 2)]
for (const setting of [{ count: 12, rtt: 200, mbps: 50 }, { count: 40, rtt: 200, mbps: 50 }, { count: 12, rtt: 1, mbps: 10_000 }, { count: 40, rtt: 1, mbps: 10_000 }]) {
  const runs = []
  for (let i = 0; i < 3; i += 1) runs.push(await open(setting))
  console.log(label.padEnd(7), `${setting.count} pictures, ${setting.rtt} ms there and back`.padEnd(42),
    `requests ${runs[0].requests}`.padEnd(13), `first ${Math.round(middle(runs.map((run) => run.first)))} ms`.padEnd(15), `all ${Math.round(middle(runs.map((run) => run.all)))} ms`)
}
