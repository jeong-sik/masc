// Build the browser entry from the sources used to fingerprint this add-on.
// The running host only needs its existing Studio module and stylesheet routes.
import { build } from 'esbuild'
import { mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const target = join(dirname(fileURLToPath(import.meta.url)), 'studio-web', 'studio.mjs')
const source = resolve(process.argv[2])
const result = await build({
  absWorkingDir: dirname(source), entryPoints: [source], bundle: true, format: 'esm', platform: 'browser', target: 'es2022', write: false,
})
const stage = await mkdtemp(join(dirname(target), '.studio-bundle-'))
try {
  const built = join(stage, 'studio.mjs')
  await writeFile(built, result.outputFiles[0].contents)
  await rename(built, target)
} finally {
  await rm(stage, { recursive: true, force: true })
}
