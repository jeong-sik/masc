// src/__generated__/persisted-documents.json holds the text of every operation
// an artifact beside it holds, under the id the artifact gives it. `vite build`
// ships the file (dev/persisted-documents-plugin.ts), and the server looks a
// document id up in it.
//
// relay-compiler adds a text to the file when it compiles an operation and
// never takes one out, does not start without the file, and its --validate
// does not read it. So `pnpm relay` runs this twice: with --create before the
// compiler, for a tree that lost the file, and after it to write the file from
// the artifacts. `pnpm relay:check` runs it with --check: it fails when the
// committed file is not the one the artifacts give.
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs'

const generated = new URL('../src/__generated__/', import.meta.url)
const file = new URL('persisted-documents.json', generated)
// Only an operation's artifact has a kind, and it names its id in a comment.
const OPERATION_KIND = /^ {4}"operationKind": "/m
const REQUEST_ID = /^\/\/ @relayRequestID ([0-9a-f]{64})$/m
const REQUEST_TEXT = /^ {4}"text": ("(?:[^"\\]|\\.)*")$/m

function fail(message) {
  console.error(message)
  process.exit(1)
}

if (process.argv.includes('--create')) {
  if (!existsSync(file)) writeFileSync(file, '{}\n')
  process.exit(0)
}

const documents = []
for (const name of readdirSync(generated)) {
  if (!name.endsWith('.graphql.ts')) continue
  const artifact = readFileSync(new URL(name, generated), 'utf8')
  if (!OPERATION_KIND.test(artifact)) continue
  const id = artifact.match(REQUEST_ID)?.[1]
  if (id === undefined) fail(`${name}: the artifact names no request id`)
  const text = artifact.match(REQUEST_TEXT)?.[1]
  if (text === undefined) fail(`${name}: the artifact holds no request text`)
  const document = JSON.parse(text)
  if (createHash('sha256').update(document).digest('hex') !== id) {
    fail(`${name}: the SHA-256 of the request text is not the id ${id}`)
  }
  documents.push([id, document])
}
documents.sort(([a], [b]) => (a < b ? -1 : 1))
// The compiler's own format: sorted keys, two-space indent, a final newline.
const written = `${JSON.stringify(Object.fromEntries(documents), null, 2)}\n`

if (!process.argv.includes('--check')) {
  writeFileSync(file, written)
} else if (readFileSync(file, 'utf8') !== written) {
  fail('persisted-documents.json is not what the artifacts beside it hold. Run `pnpm relay`.')
}
