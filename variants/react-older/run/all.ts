// The designs that the engine is tried on, and one with many attributes, as somebody gets them.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { test } from 'node:test'
import { start } from '../test/program.ts'

const out = '/tmp/all'
test('release', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  for (const folder of ['run/more', 'scripts/planted']) for (const file of readdirSync(folder).filter(one => one.endsWith('.html'))) {
    const name = basename(file, '.html'), draft = { lang: 'ko', order: [], sheet: await kept.put(readFileSync(join(folder, file), 'utf8')), parts: [], pictures: [] }
    try {
      const { page, frames } = await told({ ask: 'draw', draft, frames: ['1440'], brief: '' })
      const { tar, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name, story: [] })
      console.log(name, files.length, 'files', lost.length, 'lost')
      writeFileSync(join(out, `${name}.tar`), (await drawn.get(tar))!)
      execFileSync('tar', ['-xf', join(out, `${name}.tar`), '-C', out])
    } catch (problem) { console.log(name, 'STOPPED', String(problem).slice(0, 300)) }
  }
})
