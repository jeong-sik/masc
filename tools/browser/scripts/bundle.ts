// Makes masc-browser one file that Node runs without node_modules. The
// installers put it beside masc (scripts/build-masc-browser.sh).
//
//   node tools/browser/scripts/bundle.ts [file]
import { build } from 'esbuild'
import { chmod, mkdir, readFile, readdir, rename, writeFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = fileURLToPath(new URL('..', import.meta.url)), target = resolve(process.argv[2] ?? join(here, 'dist', 'masc-browser'))
const { engines } = JSON.parse(await readFile(join(here, 'package.json'), 'utf8')) as { engines: { node: string } }
const [, major, minor] = /^>=(\d+)\.(\d+)$/.exec(engines.node) ?? []
if (major === undefined || minor === undefined) throw new Error(`the package names its Node.js as ${engines.node}`)

const { outputFiles: [output], metafile } = await build({
  absWorkingDir: here, entryPoints: ['./cli.ts'], outfile: target,
  bundle: true, platform: 'node', target: 'node22', write: false, metafile: true, legalComments: 'none',
  // The file has no extension, so the package.json of any folder above the one
  // it is installed in says whether Node reads it as CommonJS or as a module.
  // It has nothing that only one of them knows, and makes its own `require`.
  format: 'iife',
  // A Node that is too old is told of here, before it meets what it lacks.
  banner: { js: `(() => { const [major, minor] = process.versions.node.split('.').map(Number);
if (major < ${major} || (major === ${major} && minor < ${minor})) { console.error('masc-browser needs Node.js ${major}.${minor} or newer, and this is ' + process.version); process.exit(1) }
const __filename = process.argv[1], require = process.getBuiltinModule('node:module').createRequire(__filename), __dirname = require('node:path').dirname(__filename);` },
  footer: { js: '})()' },
  // Functions that run in a page are sent there as text, so nothing is renamed.
  minifyWhitespace: true,
  plugins: [{
    // playwright-core looks these two up in its folder when it starts. With the
    // paths written out, esbuild carries them in the file.
    name: 'files-of-playwright-core',
    setup: ({ onLoad }) => {
      onLoad({ filter: /\/playwright-core\/lib\/coreBundle\.js$/ }, async ({ path }) => {
        let contents = await readFile(path, 'utf8')
        for (const file of ['package.json', 'browsers.json']) {
          const [lookup, ...more] = contents.match(new RegExp(`require\\(\\w+\\.default\\.join\\(packageRoot, "${file}"\\)\\)`, 'g')) ?? []
          if (lookup === undefined || more.length) throw new Error(`playwright-core looks up ${file} in another way now`)
          contents = contents.replace(lookup, `require("../${file}")`)
        }
        return { contents }
      })
    },
  }],
})
if (output === undefined) throw new Error('esbuild wrote nothing')

const PACKAGE = /^.*\/node_modules\/(?:@[^/]+\/)?[^/]+(?=\/)/
const used = Object.values(metafile.outputs).flatMap(({ inputs }) => Object.entries(inputs)).filter(([, { bytesInOutput }]) => bytesInOutput > 0).map(([input]) => resolve(here, input))
const packages = new Set(used.flatMap(file => PACKAGE.exec(file)?.[0] ?? []))
// playwright-core carries other packages, whose notices lie beside its files.
const notices = await Promise.all([...packages].sort().map(async folder => {
  const { name, version, license } = JSON.parse(await readFile(join(folder, 'package.json'), 'utf8')) as { name: string; version: string; license: string }
  const files = (await readdir(folder, { recursive: true })).filter(file => !file.includes('node_modules') && /(^|\/|\.)(licen[cs]e|notice|thirdpartynotices)(\.(md|txt))?$/i.test(file)).sort()
  if (!files.length) throw new Error(`${name} has no notice file`)
  const texts = await Promise.all(files.map(async file => `${file}\n\n${(await readFile(join(folder, file), 'utf8')).trim()}`))
  return `${name} ${version} (${license})\nhttps://www.npmjs.com/package/${name}/v/${version}\n\n${texts.join('\n\n')}`
}))
const program = `${output.text}/*\n${notices.join(`\n\n${'-'.repeat(72)}\n\n`).replaceAll('*/', '* /')}\n*/\n`

await mkdir(dirname(target), { recursive: true })
await writeFile(`${target}.new`, program)
await chmod(`${target}.new`, 0o755)
await rename(`${target}.new`, target)
