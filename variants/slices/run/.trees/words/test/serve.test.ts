import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { chmod, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { clearTimeout, setTimeout } from 'node:timers'
import { promisify } from 'node:util'
import { fileURLToPath } from 'node:url'
import { PROTOCOL } from '../src/protocol.ts'
import { openStore } from '../src/store.ts'
import { drawing, start } from './program.ts'

const PAGE = '<style>main{padding:24px}h1{font-size:40px;color:#264}</style><main><h1>느린빵</h1><day-card day="목">60개</day-card></main>'
const CARD = '<article><h2>{day}</h2><slot></slot><a href="#">예약하기</a></article>'
const marks = (html: string) => [...html.matchAll(/data-n/g)].length

test('every line is answered, also one that asks nothing', async t => {
  const { ask, write, strays, told, hello } = await start(t)
  assert.deepEqual(await ask({ ask: 'frames', frames: ['390'] }), { id: 1, no: { why: 'bad_question', say: ['say hello first'] } })
  const other = await ask({ ask: 'hello', protocol: PROTOCOL + 1, kept: '/', drawn: '/', fonts: '/' })
  assert.ok('no' in other && other.no.why === 'bad_question')
  await hello()
  write('not json\n[1]\n{"id":901,"ask":"paint"}\n{"id":902,"ask":"draw","draft":{}}\n')
  assert.deepEqual((await told({ ask: 'frames', frames: ['390', ' 1080x1350 ', '390 dark'] })).frames, ['390', '1080x1350', '390 dark'])
  assert.deepEqual(strays.map(a => [a.id, 'no' in a && a.no.why]), [[0, 'bad_question'], [0, 'bad_question'], [901, 'bad_question'], [902, 'bad_question']])
  // Some programs end a line at U+2028. In JSON it is a letter like any other.
  assert.equal((await told({ ask: 'read', text: 'foundation a\ncolour\n  ink = #222222 because 앞\u2028뒤' })).lines.length, 1)
})

test('an element is read where it was written, in the page or in the part that draws it', async t => {
  const { ask, told, hello, kept } = await start(t)
  await hello()
  const sheet = await kept.put(PAGE), parts = [{ name: 'day-card', text: await kept.put(CARD) }]
  assert.deepEqual(await told({ ask: 'element', sheet, parts, mark: 'e3' }), { text: '<day-card day="목">60개</day-card>' })
  assert.deepEqual(await told({ ask: 'element', sheet, parts, mark: 'e3/e2' }), { text: '<h2>{day}</h2>', in: 'day-card' })
  for (const mark of ['e9', 'e3/e9', 'e2/e1', '']) { const none = await ask({ ask: 'element', sheet, parts, mark }); assert.ok('no' in none && none.no.why === 'no_place', mark) }
})

test('an answer holds no half of a letter, whatever it was cut out of', async t => {
  const { ask, hello, kept } = await start(t)
  await hello()
  // The sixtieth unit, where what a refusal repeats is cut, is the first half of the bread.
  const old = `${'가'.repeat(59)}🍞`, answer = await ask({ ask: 'edit', sheet: await kept.put(PAGE), parts: [], edits: [{ old, new: '' }] })
  assert.ok('no' in answer && answer.no.why === 'not_applied')
  assert.ok(answer.no.say.every(line => line.isWellFormed()), answer.no.say.join())
})

test('without an edit the texts come back as they are, and every mark stands for itself', async t => {
  const { told, hello, kept } = await start(t)
  await hello()
  const same = await told({ ask: 'edit', sheet: await kept.put(PAGE), parts: [], edits: [] })
  assert.equal(same.sheet, PAGE)
  assert.deepEqual(same.marks, [['e1', 'e1'], ['e2', 'e2'], ['e3', 'e3']])
  assert.deepEqual(same.edited, [])
})

test('serve exits cleanly when the browser version changes instead of looping on an aborted signal', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-serve-ver-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const versionFile = join(folder, 'version.txt'), js = join(folder, 'stub.mjs'), stub = join(folder, 'stub')
  await writeFile(versionFile, 'Fake/1')
  await writeFile(js, `
import { createReadStream, createWriteStream, readFileSync } from 'node:fs'
const r = createReadStream('', { fd: 3 }), w = createWriteStream('', { fd: 4 })
let buf = ''
r.on('data', chunk => {
  buf += chunk.toString('utf8')
  for (let at = buf.indexOf('\\0'); at >= 0; at = buf.indexOf('\\0')) {
    const msg = JSON.parse(buf.slice(0, at))
    buf = buf.slice(at + 1)
    if (msg.method === 'Browser.getVersion') {
      const product = readFileSync(${JSON.stringify(versionFile)}, 'utf8').trim()
      w.write(JSON.stringify({ id: msg.id, result: { product } }) + '\\0')
    } else if (msg.method === 'Target.createBrowserContext') {
      process.exit(1)
    }
  }
})
`)
  await writeFile(stub, `#!/bin/sh\nexec "${process.execPath}" "${js}" "$@"\n`)
  await chmod(stub, 0o755)

  const { ask, ended } = await start(t)
  const hi = await ask({ ask: 'hello', protocol: PROTOCOL, kept: join(folder, 'k'), drawn: join(folder, 'd'), fonts: join(folder, 'f'), browser: stub })
  assert.ok('ok' in hi && hi.ok.browser === 'Fake/1')
  const sha = await openStore(join(folder, 'k')).put(Buffer.from('not-a-real-webp'))
  await writeFile(versionFile, 'Fake/2')
  // First beside kills V1 on Target.createBrowserContext; second sees V2, replies browser_ended, and exits without stdin EOF.
  const first = await ask({ ask: 'beside', cells: [{ label: 'a', picture: sha, width: 10, height: 10 }] })
  assert.ok('no' in first && first.no.why === 'browser_ended')
  const replaced = await ask({ ask: 'beside', cells: [{ label: 'a', picture: sha, width: 10, height: 10 }] })
  assert.ok('no' in replaced && replaced.no.why === 'browser_ended' && replaced.no.say.some(s => s.includes('was replaced')))
  let timer: ReturnType<typeof setTimeout> | undefined
  const code = await Promise.race([
    ended,
    new Promise<string>(resolve => { timer = setTimeout(() => resolve('timeout'), 5_000); timer.unref() }),
  ]).finally(() => { clearTimeout(timer) })
  assert.equal(code, 0, 'serve.ts must stop reading stdin and exit cleanly after browser version change')
})

test('the program that masc carries draws what the sources draw', { ...drawing, timeout: 300_000 }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-bundle-')); t.after(() => rm(folder, { recursive: true, force: true }))
  await promisify(execFile)(process.execPath, [fileURLToPath(new URL('../scripts/bundle.ts', import.meta.url)), join(folder, 'engine')])
  const [ours, carried] = await Promise.all([start(t), start(t, join(folder, 'engine', 'engine.mjs'))])
  const drawn = await Promise.all([ours, carried].map(async ({ hello, told, draft, kept, drawn }) => {
    const { engine, none } = await hello()
    assert.equal(none, undefined)
    const parts = [{ name: 'day-card', text: await kept.put(CARD) }], made = await told({ ask: 'draw', draft: { ...await draft(PAGE), parts }, frames: ['390', '1440'], brief: '' })
    assert.equal(marks((await drawn.get(made.page))!.toString('utf8')), 0, 'the page that leaves carries no marks of ours')
    return { engine, made }
  }))
  assert.notEqual(drawn[0]!.engine, drawn[1]!.engine)
  assert.deepEqual(drawn[1]!.made, drawn[0]!.made)
})
