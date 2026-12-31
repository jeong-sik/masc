// The page in touched.html as somebody gets it: made by the program that the add-on runs, and unpacked by the tar of the system.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { test } from 'node:test'
import { start } from '../test/program.ts'

const out = '/tmp/released'
test('release', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  const draft = { lang: 'ko', order: [], sheet: await kept.put(readFileSync('run/touched.html', 'utf8')), parts: await Promise.all(readdirSync('run/touched').map(async file => ({ name: basename(file, '.html'), text: await kept.put(readFileSync(join('run/touched', file), 'utf8')) }))), pictures: [] }
  console.log('fonts that are missing:', JSON.stringify((await told({ ask: 'fonts', draft })).missing))
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' })
  const { tar, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name: 'touched', version: '1.0.0', story: [] })
  console.log(files.length, 'files')
  for (const one of lost) console.log('   lost', JSON.stringify(one))
  writeFileSync(join(out, 'touched.tar'), (await drawn.get(tar))!)
  writeFileSync(join(out, 'touched.390.webp'), (await drawn.get(frames[0]!.picture))!)
  execFileSync('tar', ['-xf', join(out, 'touched.tar'), '-C', out])
})
