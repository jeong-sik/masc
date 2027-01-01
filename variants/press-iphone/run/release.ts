// The pages as somebody gets them: made by the program that the add-on runs, and unpacked by the tar of the system.
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { test } from 'node:test'
import { start } from '../test/program.ts'

const out = '/tmp/released'
test('release', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  for (const file of readdirSync('run/pages')) {
    const name = basename(file, '.html'), of = join('run/parts', name), parts = existsSync(of) ? readdirSync(of) : []
    const draft = { lang: 'ko', order: [], sheet: await kept.put(readFileSync(join('run/pages', file), 'utf8')), parts: await Promise.all(parts.map(async part => ({ name: basename(part, '.html'), text: await kept.put(readFileSync(join(of, part), 'utf8')) }))), pictures: [] }
    console.log(name, 'fonts that are missing:', JSON.stringify((await told({ ask: 'fonts', draft })).missing))
    const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' })
    const { tar, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name, version: '1.0.0', story: [] })
    console.log(name, files.length, 'files')
    for (const one of lost) console.log('   lost', JSON.stringify(one))
    writeFileSync(join(out, `${name}.tar`), (await drawn.get(tar))!)
    writeFileSync(join(out, `${name}.390.webp`), (await drawn.get(frames[0]!.picture))!)
    execFileSync('tar', ['-xf', join(out, `${name}.tar`), '-C', out])
  }
})
