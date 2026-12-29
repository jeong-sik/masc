// Write the files of the music-studio package that run outside OCaml: the page
// for the browser, the two programs Node runs, and the notices of the packages
// in them. Each program stands without node_modules. dune carries this folder
// into masc, so it is made before dune (scripts/build-music-studio.sh).
//
//   node tools/alphatex/bundle-studio-package.mjs [folder]
import { build } from 'esbuild'
import { mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const target = resolve(process.argv[2] ?? join(here, '..', '..', 'addons', 'music-studio', 'studio'))
const common = { absWorkingDir: here, bundle: true, minify: true, format: 'esm', write: false, metafile: true, outdir: target, outExtension: { '.js': '.mjs' } }

const page = build({
  ...common, platform: 'browser', target: 'es2022',
  entryPoints: { studio: './studio-web/studio.mjs', 'playback-worker': './studio-web/playback-worker.mjs' },
})
const style = build({ ...common, entryPoints: { studio: './studio-web/studio.css' } })
const programs = build({
  ...common, platform: 'node', target: 'node22', splitting: true, chunkNames: 'part-[hash]',
  entryPoints: { 'studio-command': './studio-command-start.mjs', 'studio-action': './studio-action-start.mjs' },
  // Packages written with require ask for Node's own modules that way.
  banner: { js: "import { createRequire as requireFrom } from 'node:module'; const require = requireFrom(import.meta.url);" },
})
const results = await Promise.all([page, style, programs])
const files = results.flatMap(result => result.outputFiles)

const packages = new Set(results.flatMap(result => Object.values(result.metafile.outputs))
  .flatMap(output => Object.entries(output.inputs))
  .filter(([, { bytesInOutput }]) => bytesInOutput > 0)
  .flatMap(([input]) => resolve(here, input).match(/^.*\/node_modules\/(?:@[^/]+\/)?[^/]+(?=\/)/) ?? []))
const notices = await Promise.all([...packages].map(async folder => {
  const { name, version, license } = JSON.parse(await readFile(join(folder, 'package.json'), 'utf8'))
  const notice = (await readdir(folder)).find(file => /^licen[cs]e(\.(md|txt))?$/i.test(file))
  const text = notice ? await readFile(join(folder, notice), 'utf8') : 'The package has no notice file.\n'
  const change = name === '@coderline/alphatab'
    ? '\nStudio change to the package above (MPL-2.0):\n' + await readFile(join(here, 'alphatab-studio.patch'), 'utf8')
    : ''
  return `${name} ${version} (${license})\nhttps://www.npmjs.com/package/${name}/v/${version}\n\n${text.trim()}\n${change}`
}))
files.push({ path: 'LICENSES.txt', contents: notices.sort().join(`\n${'-'.repeat(72)}\n\n`) })

// A part's name changes with its contents, so the folder is replaced as a whole.
await mkdir(dirname(target), { recursive: true })
const stage = await mkdtemp(join(dirname(target), '.studio-'))
try {
  for (const file of files) await writeFile(join(stage, basename(file.path)), file.contents)
  await rm(target, { recursive: true, force: true })
  await rename(stage, target)
} finally {
  await rm(stage, { recursive: true, force: true })
}
