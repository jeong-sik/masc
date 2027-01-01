// Pages as somebody gets them, for comparing the code that two versions of the engine write. Each has its parts in a folder of its name.
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import { test } from 'node:test'
import { start } from '../test/program.ts'

const out = '/tmp/out/code', pagesIn = (folder: string) => readdirSync(folder).filter(file => file.endsWith('.html')).map(file => join(folder, file))
test('release', async t => {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  mkdirSync(out, { recursive: true })
  for (const file of [...pagesIn('run/pages'), ...pagesIn('scripts/planted'), ...pagesIn('scripts/phone')]) {
    const name = basename(file, '.html'), folder = join(dirname(file), name)
    try {
      const parts = existsSync(folder) ? await Promise.all(readdirSync(folder).filter(one => one.endsWith('.html')).map(async one => ({ name: basename(one, '.html'), text: await kept.put(readFileSync(join(folder, one), 'utf8')) }))) : []
      const draft = { lang: 'ko', order: [], sheet: await kept.put(readFileSync(file, 'utf8')), parts, pictures: [] }
      const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' })
      const { tar, files, lost } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture }) => ({ frame, picture })), name, version: '1.0.0', story: [] })
      writeFileSync(join('/tmp', `${name}.tar`), (await drawn.get(tar))!)
      mkdirSync(join('/tmp/unpacked'), { recursive: true }); execFileSync('tar', ['-xf', join('/tmp', `${name}.tar`), '-C', '/tmp/unpacked'])
      for (const part of ['swift', 'compose', 'react-native', 'lib', 'components', 'screen.json', 'DESIGN.md']) if (existsSync(join('/tmp/unpacked', name, part))) cpSync(join('/tmp/unpacked', name, part), join(out, name, part), { recursive: true, filter: from => !/\.(png|webp|jpg|woff2|ttf|otf)$/.test(from) })
      console.log(name, files.length, 'files', lost.length, 'lost', parts.length, 'parts')
    } catch (problem) { console.log(name, 'STOPPED', String(problem).slice(0, 300)) }
  }
})
