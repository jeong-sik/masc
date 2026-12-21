// Keeps in src/__generated__/persisted-documents.json only the documents an
// artifact beside it names (`pnpm relay` runs this after relay-compiler).
// The compiler adds the text of each operation it persists and never takes
// one out, so the file would otherwise keep documents no artifact names any
// more, and the bundle would ship them. An artifact whose id the file lacks
// stops the run: the compiler persists an operation only when its artifact
// changes, so such a file was edited by hand. The output keeps the
// compiler's format: sorted keys, two-space indent, a final newline.
import { readFileSync, readdirSync, writeFileSync } from 'node:fs'

const generated = new URL('../src/__generated__/', import.meta.url)
const file = new URL('persisted-documents.json', generated)
const REQUEST_ID = /^\/\/ @relayRequestID ([0-9a-f]{64})$/m

const documents = JSON.parse(readFileSync(file, 'utf8'))
const named = new Map()
for (const name of readdirSync(generated).sort()) {
  if (!name.endsWith('.graphql.ts')) continue
  const match = readFileSync(new URL(name, generated), 'utf8').match(REQUEST_ID)
  if (match) named.set(match[1], name)
}
const missing = [...named].filter(([id]) => typeof documents[id] !== 'string')
if (missing.length > 0) {
  for (const [id, name] of missing) console.error(`${name}: persisted-documents.json has no text for ${id}`)
  process.exit(1)
}
const kept = Object.fromEntries([...named.keys()].sort().map(id => [id, documents[id]]))
const removed = Object.keys(documents).length - named.size
writeFileSync(file, `${JSON.stringify(kept, null, 2)}\n`)
if (removed > 0) console.log(`persisted-documents.json: removed ${removed} documents no artifact names`)
