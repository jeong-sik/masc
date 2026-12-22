import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import type { Plugin } from 'vite'
import project from '../package.json' with { type: 'json' }

const manifest = resolve(import.meta.dirname, '..', project.relay.persistConfig.file)
// The deployed asset name is the server's Dashboard_graphql_documents.file_name.
// A different compiler output directory or input name cannot change that contract.
export const PERSISTED_DOCUMENTS_FILE = 'persisted-documents.json'

/**
 * RFC the-registry-knows-who-reads-each-field §3.5 「보내기」: `vite build` reads
 * the persisted documents once when it starts, ships those bytes beside the
 * bundle, and puts their SHA-256 in lowercase hex into the JS as
 * `__MASC_DASHBOARD_BUNDLE_HASH__`, the version of every document id the
 * Dashboard sends. The server hashes the file it serves by the same rule, so
 * both name the same bytes. `vite serve` ships nothing: the constant is null
 * and the Dashboard sends texts.
 */
export function persistedDocumentsPlugin(): Plugin {
  let shipped: Buffer | null = null
  return {
    name: 'masc-dashboard-persisted-documents',
    config(_config, { command }) {
      shipped = command === 'build'
        ? readFileSync(manifest)
        : null
      const bundleHash = shipped === null ? null : createHash('sha256').update(shipped).digest('hex')
      return { define: { __MASC_DASHBOARD_BUNDLE_HASH__: JSON.stringify(bundleHash) } }
    },
    generateBundle() {
      if (shipped !== null) {
        this.emitFile({ type: 'asset', fileName: PERSISTED_DOCUMENTS_FILE, source: shipped })
      }
    },
  }
}
