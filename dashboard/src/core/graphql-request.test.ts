import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import rosterQuery from '../__generated__/KeepersApiRosterQuery.graphql'
import documents from '../__generated__/persisted-documents.json'
import {
  buildGraphqlGetPath,
  documentSource,
  graphqlDocument,
  graphqlPostBody,
  persistedDocumentId,
} from './graphql-request'

const texts: Readonly<Record<string, string>> = documents
const generated = resolve(__dirname, '../__generated__')
const REQUEST_ID = /^\/\/ @relayRequestID ([0-9a-f]{64})$/m

// Hive's persistedDocumentHash (usage report JSON schema, quoted in RFC
// the-registry-knows-who-reads-each-field §3.5 「보내기」).
const HIVE_DOCUMENT_ID = /^[a-zA-Z0-9_-]{1,64}~[a-zA-Z0-9._-]{1,64}~([A-Za-z]|[0-9]|_){1,128}$/

const sha256 = (text: string) => createHash('sha256').update(text, 'utf8').digest('hex')
const bundleHash = sha256('a bundle')

function artifactIds(): string[] {
  return readdirSync(generated)
    .filter(name => name.endsWith('.graphql.ts'))
    .flatMap(name => readFileSync(join(generated, name), 'utf8').match(REQUEST_ID)?.[1] ?? [])
}

describe('persisted documents', () => {
  it('holds under each id the text whose SHA-256 the id is', () => {
    const entries = Object.entries(texts)
    expect(entries.length).toBeGreaterThan(0)
    for (const [id, text] of entries) expect(sha256(text), id).toBe(id)
  })

  // relay:check does not read this file, and relay-compiler never takes an
  // entry out of it (scripts/prune-persisted-documents.mjs).
  it('holds exactly the operations the artifacts name', () => {
    expect(Object.keys(texts).sort()).toEqual(artifactIds().sort())
  })

  it('names every operation by an id in the form Hive takes', () => {
    for (const id of artifactIds()) expect(persistedDocumentId(bundleHash, id)).toMatch(HIVE_DOCUMENT_ID)
  })
})

describe('graphqlDocument', () => {
  it('names a document by id in a build', () => {
    const named = graphqlDocument(rosterQuery.params, { kind: 'bundle', bundleHash })
    const documentId = `masc-dashboard~${bundleHash}~${rosterQuery.params.id}`
    expect(named).toEqual({ ok: true, value: { kind: 'id', documentId } })
    if (!named.ok) return

    const path = new URL(buildGraphqlGetPath(named.value, { name: 'a' }, 'KeepersApiRosterQuery'), 'http://x')
    expect(path.searchParams.get('documentId')).toBe(documentId)
    expect(path.searchParams.has('query')).toBe(false)
    expect(graphqlPostBody(named.value, {}, 'KeepersApiRosterQuery')).toEqual({
      documentId,
      variables: {},
      operationName: 'KeepersApiRosterQuery',
    })
  })

  it('sends the text from the source tree without a bundle', async () => {
    const source = await documentSource()
    expect(source).toEqual({ ok: true, value: { kind: 'texts', texts } })
    if (!source.ok) return
    const id = rosterQuery.params.id
    if (id === null) throw new Error('KeepersApiRosterQuery has no id')
    const sent = graphqlDocument(rosterQuery.params, source.value)
    expect(sent).toEqual({ ok: true, value: { kind: 'text', text: texts[id] } })
    expect(graphqlDocument(rosterQuery.params, { kind: 'texts', texts: {} }).ok).toBe(false)
  })
})
