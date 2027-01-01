// The made-up order page with its parts as somebody gets it: made by the program that the add-on runs, and unpacked by the tar of the system.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { test } from 'node:test'
import { start } from '../test/program.ts'

const out = '/tmp/released', NAME = 'order-desk'
test('a release', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  const parts = await Promise.all(readdirSync(`scripts/phone/${NAME}`).filter(file => file.endsWith('.html')).map(async file => ({ name: basename(file, '.html'), text: await kept.put(readFileSync(join(`scripts/phone/${NAME}`, file), 'utf8')) })))
  const draft = { lang: 'ko', order: [], sheet: await kept.put(readFileSync(`scripts/phone/${NAME}.html`, 'utf8')), parts, pictures: [] }
  console.log('fonts that are missing:', JSON.stringify((await told({ ask: 'fonts', draft })).missing))
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' })
  const { tar, bytes, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name: NAME, version: '1.0.0', story: [] })
  console.log(`${files.length} files, ${(bytes / 1e6).toFixed(1)} MB`)
  for (const one of lost) console.log('   lost', JSON.stringify(one))
  writeFileSync(join(out, `${NAME}.tar`), (await drawn.get(tar))!)
  writeFileSync(join(out, `${NAME}.390.webp`), (await drawn.get(frames[0]!.picture))!)
  execFileSync('tar', ['-xf', join(out, `${NAME}.tar`), '-C', out])
  console.log(execFileSync('node', ['verify.mjs'], { cwd: join(out, NAME) }).toString().trim().split('\n').at(-1))
})
