// Writes the engine as the design-studio package carries it: one program that
// Node runs without node_modules, the font cutter beside it, and the notices of
// the packages in them. dune carries this folder into masc, so it is made
// before dune (scripts/build-design-studio.sh). The same sources give the same
// bytes, and the add-on names its pictures by them.
//
//   node tools/design/scripts/bundle.ts [folder]
import { build } from 'esbuild'
import { versionString } from 'harfbuzzjs'
import { mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { screenTypes, subsetter } from '../src/assets.ts'

const here = fileURLToPath(new URL('..', import.meta.url)), target = resolve(process.argv[2] ?? join(here, '..', '..', 'addons', 'design-studio', 'engine'))
const cutter = fileURLToPath(subsetter)

const { outputFiles, metafile } = await build({
  absWorkingDir: here, entryPoints: { engine: './serve.ts' }, outdir: target, outExtension: { '.js': '.mjs' },
  bundle: true, platform: 'node', target: 'node22', format: 'esm', write: false, metafile: true, legalComments: 'none',
  // Functions that run in a page are sent there as text, so nothing may be
  // renamed after the fact or wrapped. That rules out minify and keepNames.
  plugins: [{
    name: 'files-beside-the-program',
    setup: ({ onLoad }) => { onLoad({ filter: /\/src\/assets\.ts$/ }, () => ({ contents: `export const subsetter = new URL('./${basename(cutter)}', import.meta.url), screenTypes = ${JSON.stringify(screenTypes)}` })) },
  }],
})

const PACKAGE = /^.*\/node_modules\/(?:@[^/]+\/)?[^/]+(?=\/)/
const used = Object.values(metafile.outputs).flatMap(o => Object.entries(o.inputs)).filter(([, { bytesInOutput }]) => bytesInOutput > 0).map(([input]) => resolve(here, input))
const packages = new Set([...used, cutter].flatMap(file => PACKAGE.exec(file)?.[0] ?? []))
const notices = await Promise.all([...packages].map(async folder => {
  const { name, version, license } = JSON.parse(await readFile(join(folder, 'package.json'), 'utf8')) as { name: string; version: string; license: string }
  const notice = (await readdir(folder)).find(file => /^licen[cs]e(\.(md|txt))?$/i.test(file))
  if (!notice) throw new Error(`${name} has no notice file`)
  return `${name} ${version} (${license})\nhttps://www.npmjs.com/package/${name}/v/${version}\n\n${(await readFile(join(folder, notice), 'utf8')).trim()}\n`
}))
// harfbuzzjs holds a compiled HarfBuzz without its notice, which asks to be in
// every copy. For another HarfBuzz this file is missing until its COPYING is added.
const harfbuzz = versionString()
notices.push(`HarfBuzz ${harfbuzz}, in ${basename(cutter)}\nhttps://github.com/harfbuzz/harfbuzz/tree/${harfbuzz}\n\n${(await readFile(join(here, 'notices', `harfbuzz-${harfbuzz}.txt`), 'utf8')).trim()}\n`)

// The folder is replaced as a whole, so that it never holds files of two builds.
await mkdir(target, { recursive: true })
const there = await readdir(target)
if (there.length && !there.includes('engine.mjs')) throw new Error(`${target} holds other things than an engine, and all of it would be deleted`)
const stage = await mkdtemp(join(dirname(target), '.engine-'))
try {
  for (const { path, contents } of outputFiles) await writeFile(join(stage, basename(path)), contents)
  await writeFile(join(stage, basename(cutter)), await readFile(cutter))
  await writeFile(join(stage, 'LICENSES.txt'), notices.sort().join(`\n${'-'.repeat(72)}\n\n`))
  await rm(target, { recursive: true, force: true })
  await rename(stage, target)
} finally { await rm(stage, { recursive: true, force: true }) }
