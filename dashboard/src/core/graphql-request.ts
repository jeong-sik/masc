/**
 * The document and the shape of one GraphQL request the Dashboard sends (RFC
 * the-registry-knows-who-reads-each-field §3.5).
 *
 * A build names each document by id, `masc-dashboard~<bundle hash>~<hash>`:
 * the bundle hash is the SHA-256 of the persisted documents the build shipped
 * (dev/persisted-documents-plugin.ts), the hash Relay's id of the operation,
 * the SHA-256 of its text (persistConfig in package.json). `vite serve` and
 * the tests have no bundle hash and send the text, from the file in the source
 * tree: the server `pnpm dev` talks to does not know a document that so far
 * exists only in this working tree.
 */

import type { RequestParameters, Variables } from 'relay-runtime'
import documentTexts from '../__generated__/persisted-documents.json'
import { err, ok, type Result } from '../lib/result'
import { GRAPHQL_CLIENT_NAME } from './graphql-client'

/**
 * Maximum encoded GET `/graphql?...` path length before falling back to POST.
 * Over HTTP/1.1 the server reads each request line into `[transport]
 * h1_read_buffer_size` bytes (config/runtime.toml), so this path must fit
 * in it. HTTP/2 does not use that key.
 */
export const GRAPHQL_GET_URL_LIMIT = 7_500

export type GraphqlDocument =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'id'; readonly documentId: string }

/** Where the documents come from: a build's bundle, or the source tree's texts. */
export type DocumentSource =
  | { readonly kind: 'bundle'; readonly bundleHash: string }
  | { readonly kind: 'texts'; readonly texts: Readonly<Record<string, string>> }

/** The app of the id is the client name the Dashboard sends (graphql-client.ts). */
export function persistedDocumentId(bundleHash: string, hash: string): string {
  return `${GRAPHQL_CLIENT_NAME}~${bundleHash}~${hash}`
}

export function graphqlDocument(
  params: RequestParameters,
  source: DocumentSource,
): Result<GraphqlDocument, string> {
  const hash = params.id
  if (hash === null) return err(`Relay artifact ${params.name} has no id.`)
  switch (source.kind) {
    case 'bundle':
      return ok({ kind: 'id', documentId: persistedDocumentId(source.bundleHash, hash) })
    case 'texts': {
      const text = source.texts[hash]
      return text === undefined
        ? err(`persisted-documents.json has no text for ${params.name}.`)
        : ok({ kind: 'text', text })
    }
  }
}

/**
 * Where this Dashboard's documents come from. It is known before the first
 * request, so a request goes out as soon as Relay asks for it, as a screen
 * that preloads its query before it mounts expects. A build replaces
 * import.meta.env.DEV with false, so it leaves the texts out of the bundle.
 */
export const DOCUMENT_SOURCE: Result<DocumentSource, string> =
  __MASC_DASHBOARD_BUNDLE_HASH__ !== null
    ? ok({ kind: 'bundle', bundleHash: __MASC_DASHBOARD_BUNDLE_HASH__ })
    : import.meta.env.DEV
      ? ok({ kind: 'texts', texts: documentTexts })
      : err('This Dashboard build has no bundle hash.')

/**
 * Strips `#` line comments and collapses non-semantic whitespace outside both
 * `"..."` quoted strings and `"""..."""` GraphQL block strings so multi-fragment
 * queries stay well within GET URL length limits for weak ETag 304.
 */
export function compactGraphqlQuery(query: string): string {
  const out: string[] = []
  let plain = ''
  const flushPlain = () => {
    if (!plain) return
    out.push(
      plain
        .replace(/\s+/g, ' ')
        .replace(/\s*([{}():,])\s*/g, '$1'),
    )
    plain = ''
  }

  let i = 0
  const len = query.length
  while (i < len) {
    const ch = query[i]
    // GraphQL line comment (# ... until CR/LF)
    if (ch === '#') {
      plain += ' '
      i += 1
      while (i < len && query[i] !== '\n' && query[i] !== '\r') i += 1
      continue
    }
    // GraphQL block string literal (""" ... """ with \""" escape)
    if (ch === '"' && query[i + 1] === '"' && query[i + 2] === '"') {
      flushPlain()
      const start = i
      i += 3
      while (i < len) {
        if (query[i] === '\\' && query[i + 1] === '"' && query[i + 2] === '"' && query[i + 3] === '"') {
          i += 4
          continue
        }
        if (query[i] === '"' && query[i + 1] === '"' && query[i + 2] === '"') {
          i += 3
          break
        }
        i += 1
      }
      out.push(query.slice(start, i))
      continue
    }
    // Single-line string literal ("..." with backslash escapes)
    if (ch === '"') {
      flushPlain()
      const start = i
      i += 1
      while (i < len) {
        if (query[i] === '\\' && i + 1 < len) {
          i += 2
          continue
        }
        if (query[i] === '"') {
          i += 1
          break
        }
        i += 1
      }
      out.push(query.slice(start, i))
      continue
    }
    plain += ch
    i += 1
  }
  flushPlain()
  return out.join('').trim()
}

function setDocument(params: URLSearchParams, document: GraphqlDocument): void {
  switch (document.kind) {
    case 'text':
      params.set('query', compactGraphqlQuery(document.text))
      return
    case 'id':
      params.set('documentId', document.documentId)
  }
}

export function buildGraphqlGetPath(
  document: GraphqlDocument,
  variables: Variables,
  operationName?: string | null,
): string {
  const params = new URLSearchParams()
  setDocument(params, document)
  if (Object.keys(variables).length > 0) {
    params.set('variables', JSON.stringify(variables))
  }
  if (operationName && operationName.length > 0) {
    params.set('operationName', operationName)
  }
  return `/graphql?${params.toString()}`
}

export function graphqlPostBody(
  document: GraphqlDocument,
  variables: Variables,
  operationName?: string | null,
): Readonly<Record<string, unknown>> {
  const named = document.kind === 'text' ? { query: document.text } : { documentId: document.documentId }
  return {
    ...named,
    variables,
    ...(operationName ? { operationName } : {}),
  }
}
