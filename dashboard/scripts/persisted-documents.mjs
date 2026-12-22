// Ask Relay to persist every operation into an empty file. That removes
// deleted operations without parsing generated TypeScript or trusting a
// previous build. Even --validate writes this file when --repersist is set.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import compiler from 'relay-compiler'
import project from '../package.json' with { type: 'json' }

const root = resolve(import.meta.dirname, '..')
const { relay } = project
const output = resolve(root, relay.persistConfig.file)
const artifactDirectory = resolve(root, relay.artifactDirectory)
const checking = process.argv.includes('--check')

function compile(directory) {
  const file = join(directory, 'documents.json')
  const config = join(directory, 'relay.config.json')
  writeFileSync(file, '{}\n')
  // A single-project config resolves paths relative to its own location.
  writeFileSync(config, JSON.stringify({
    ...relay,
    src: resolve(root, relay.src),
    schema: resolve(root, relay.schema),
    artifactDirectory,
    persistConfig: { ...relay.persistConfig, file },
  }))
  execFileSync(compiler, [config, '--noWatchman', '--repersist', ...(checking ? ['--validate'] : [])],
    { cwd: root, stdio: 'inherit' })

  const bytes = readFileSync(file)
  // The server accepts only SHA-256 ids of the UTF-8 operation text.
  for (const [id, text] of Object.entries(JSON.parse(bytes.toString('utf8')))) {
    if (createHash('sha256').update(text).digest('hex') !== id) {
      throw new Error(`Relay wrote an incompatible persisted document id ${id}`)
    }
  }
  if (existsSync(output) && readFileSync(output).equals(bytes)) return
  if (checking) throw new Error(`${relay.persistConfig.file} is out of date. Run pnpm relay.`)
  renameSync(file, output)
}

// Checks also work in read-only checkouts. During generation stage beside
// the destination so that a completed manifest can be published atomically.
if (!checking) {
  mkdirSync(artifactDirectory, { recursive: true })
  mkdirSync(dirname(output), { recursive: true })
}
const directory = mkdtempSync(join(checking ? tmpdir() : dirname(output), '.relay-'))
try {
  compile(directory)
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
} finally {
  rmSync(directory, { recursive: true, force: true })
}
