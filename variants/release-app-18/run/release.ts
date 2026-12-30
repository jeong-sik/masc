// Two designs as somebody gets them: made by the program that the add-on runs, and unpacked by the tar of the system.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { decided } from '../test/decided.ts'
import { start } from '../test/program.ts'

const TYPES: Readonly<Record<string, string>> = { jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp', svg: 'image/svg+xml' }
const FOUNDATION = `foundation oven-note "What came out of the oven today"
screen = 390px..1440px
colour
  paper = #faf3e6 | dark: #1d1410
  ink = #2b1a10 | dark: #f4e8d6
  crust = #b06c34
type
  text.face = "Noto Sans KR", sans-serif
space
  gap = 28px..40px`
const DESIGNS = [
  { name: 'oven-note', foundation: FOUNDATION, html: readFileSync('run/photos.html', 'utf8').replace('#faf3e6', 'var(--paper)').replaceAll('#2b1a10;', 'var(--ink);'), pictures: readdirSync('run/photos').map(file => ({ name: file, type: TYPES[file.split('.').at(-1)!]!, data: readFileSync(join('run/photos', file)) })) },
  { name: 'slow-bread', foundation: undefined, html: readFileSync('scripts/planted/tasteful-bakery.html', 'utf8'), pictures: [] },
]
const out = '/tmp/released'
test('releases', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  for (const { name, foundation, html, pictures } of DESIGNS) {
    const draft = {
      lang: 'ko', ...(foundation ? { foundation: await told({ ask: 'read', text: foundation }) } : {}), order: foundation ? [...decided(foundation).values.keys()] : [], sheet: await kept.put(html), parts: [],
      pictures: await Promise.all(pictures.map(async ({ name: file, type, data }) => ({ name: file, type, bytes: await kept.put(data) }))),
    }
    console.log(name, 'fonts that are missing:', JSON.stringify((await told({ ask: 'fonts', draft })).missing))
    const { page, frames } = await told({ ask: 'draw', draft, frames: ['390', '390 dark', '1440'], brief: '' }), from = performance.now()
    const { tar, bytes, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name, version: '1.0.0', story: [] })
    console.log(name, `${files.length} files, ${(bytes / 1e6).toFixed(1)} MB, in ${Math.round(performance.now() - from)}ms`)
    for (const one of lost) console.log('   lost', JSON.stringify(one))
    writeFileSync(join(out, `${name}.tar`), (await drawn.get(tar))!)
    writeFileSync(join(out, `${name}.390.webp`), (await drawn.get(frames[0]!.picture))!)
    execFileSync('tar', ['-xf', join(out, `${name}.tar`), '-C', out])
    console.log(execFileSync('node', ['verify.mjs'], { cwd: join(out, name) }).toString().trim().split('\n').at(-1))
  }
})
