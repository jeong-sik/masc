// Makes masc-browser one file that Node runs without node_modules. The
// installers put it beside masc (scripts/build-masc-browser.sh).
//
//   node tools/browser/scripts/bundle.ts [file]
import { build } from 'esbuild'
import { chmod, mkdir, readFile, readdir, realpath, rename, writeFile } from 'node:fs/promises'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = fileURLToPath(new URL('..', import.meta.url)), target = resolve(process.argv[2] ?? join(here, 'dist', 'masc-browser'))
const sdk = await realpath(join(here, 'node_modules/ego-browser-v2'))
const { engines, dependencies } = JSON.parse(await readFile(join(here, 'package.json'), 'utf8')) as { engines: { node: string }; dependencies: Record<string, string> }
const [, major, minor] = /^>=(\d+)\.(\d+)$/.exec(engines.node) ?? []
if (major === undefined || minor === undefined) throw new Error(`the package names its Node.js as ${engines.node}`)

/** Puts `mine` where the SDK has `theirs`, which it has once. */
function swap(contents: string, theirs: string, mine: string): string {
  const [before, after, more] = contents.split(theirs)
  if (before === undefined || after === undefined || more !== undefined) throw new Error(`the SDK no longer has this once: ${theirs}`)
  return before + mine + after
}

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
  // The SDK reads which file it is, to find its settings beside it and to tell
  // whether it was started as a program. In this file it is neither.
  define: { 'import.meta.url': '"file:///masc-browser/sdk/index.js"' },
  plugins: [{
    name: 'ego-sdk',
    setup: ({ onResolve, onLoad }) => {
      const theirs = (file: string) => join(sdk, 'src', file), ours = (file: string) => join(here, 'src', file)
      const names = new Map([['ego-sdk', theirs('index.ts')], ['ego-sdk/clipboard', theirs('clipboard.ts')], ['ego-sdk/snapshot-result', theirs('snapshot-result.ts')]])
      onResolve({ filter: /^ego-sdk(\/|$)/ }, ({ path }) => { const file = names.get(path); if (file === undefined) throw new Error(`the SDK is not known as ${path}`); return { path: file } })
      // Two of its parts are this program's own (src/clipboard.ts and src/refs.ts).
      onResolve({ filter: /^\.\/(clipboard|snapshot-result)\.js$/ }, ({ path, importer }) => importer === theirs('page-model.ts') ? { path: ours(path === './clipboard.js' ? 'clipboard.ts' : 'refs.ts') } : null)
      // It waits here at its top for its own command line, which this file does
      // not have, and a bundle of this format cannot wait at its top.
      onLoad({ filter: /\/src\/index\.ts$/ }, async ({ path }) => ({
        contents: swap(await readFile(path, 'utf8'), 'process.exitCode = await runMain();', 'throw new Error("the SDK is not a program here");'), loader: 'ts' }))
      // A selector that asks for text goes to the page whole (src/text-selector.ts).
      onLoad({ filter: /\/src\/element-resolver\.ts$/ }, async ({ path }) => {
        const PARSE = '  const text = parseTerminalCssText(trimmed);'
        const read = swap(await readFile(path, 'utf8'), PARSE, `  if (readTextSelector(trimmed)) return { kind: "css", selector: trimmed, raw };\n${PARSE}`)
        return { contents: `import { QUERY, readTextSelector } from ${JSON.stringify(ours('text-selector.ts'))};\n${swap(read, 'root.querySelectorAll(selector)', '${QUERY}(root, selector)')}`, loader: 'ts' }
      })
    },
  }],
})
if (output === undefined) throw new Error('esbuild wrote nothing')

const PACKAGE = /^.*\/node_modules\/(?:@[^/]+\/)?[^/]+(?=\/)/
const used = Object.values(metafile.outputs).flatMap(({ inputs }) => Object.entries(inputs)).filter(([, { bytesInOutput }]) => bytesInOutput > 0).map(([input]) => resolve(here, input))
const packages = new Set(used.flatMap(file => PACKAGE.exec(file)?.[0] ?? []))
const taken = new Set<string>()
/** Where a package comes from: npm, or a commit on GitHub that package.json names. */
function sourceOf(name: string, version: string): string {
  const named = dependencies[name]
  if (named === undefined || /^[\d^~]/.test(named)) return `https://www.npmjs.com/package/${name}/v/${version}`
  const [, repository, commit, path] = /^github:([^#]+)#([0-9a-f]{40})&path:(\/.+)$/.exec(named) ?? []
  if (repository === undefined) throw new Error(`the source of ${name} is not known: ${named}`)
  return `https://github.com/${repository}/tree/${commit}${path}`
}
// One whose package leaves its notice out has it in `licenses` here.
const notices = await Promise.all([...packages].sort().map(async folder => {
  const { name, version, license } = JSON.parse(await readFile(join(folder, 'package.json'), 'utf8')) as { name: string; version: string; license: string }
  const files = (await readdir(folder, { recursive: true })).filter(file => !file.includes('node_modules') && /(^|\/|\.)(licen[cs]e|notice|thirdpartynotices)(\.(md|txt))?$/i.test(file)).sort()
  const found = files.length > 0 ? files.map(file => join(folder, file)) : [join(here, 'licenses', `${name}.txt`)]
  const texts = await Promise.all(found.map(async file => `${relative(files.length > 0 ? folder : here, file)}\n\n${(await readFile(file, 'utf8')).trim()}`))
  taken.add(name)
  return `${name} ${version} (${license})\n${sourceOf(name, version)}\n\n${texts.join('\n\n')}`
}))
for (const name of Object.keys(dependencies)) if (!taken.has(name)) throw new Error(`the bundle has no notice of ${name}`)
const program = `${output.text}/*\n${notices.join(`\n\n${'-'.repeat(72)}\n\n`).replaceAll('*/', '* /')}\n*/\n`

await mkdir(dirname(target), { recursive: true })
await writeFile(`${target}.new`, program)
await chmod(`${target}.new`, 0o755)
await rename(`${target}.new`, target)
