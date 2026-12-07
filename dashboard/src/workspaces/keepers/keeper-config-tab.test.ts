// @vitest-environment jsdom
import { html } from '../../lib/html'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperConfigTab } from './keeper-config-tab'

const STORED = 'First rule.\nSecond rule.'
const EDITED = 'First rule.\nSecond rule.\n\n  Indented third rule.\n'

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
}

function envelope(data: unknown): Response {
  return json({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data })
}

describe('KeeperConfigTab multi-line instructions', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-keeper-admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  // #55490: an <input type="text"> drops line breaks from its value, so a
  // Keeper's multi-line instructions saved from it became one line.
  it('keeps the line breaks of a text field in the patch it sends', async () => {
    const patchBodies: { changes?: { key?: string; value?: unknown }[] }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        return envelope({
          target: 'keeper:alpha',
          keeper: 'alpha',
          file_exists: true,
          file_sha256: 'sha-before',
          categories: [{
            id: 'keepers_autonomy',
            title: 'Keepers',
            field_count: 1,
            fields: [{
              table: 'keeper',
              key: 'instructions',
              full_key: 'keeper.instructions',
              type: 'text',
              current_value: STORED,
              default_value: '',
              provenance: 'keeper',
              reload_scope: 'next_turn',
              secret: false,
              writable: true,
              description: '',
            }],
          }],
        })
      }
      if (url.includes('/api/v1/config/patch')) {
        patchBodies.push(JSON.parse(String(init?.body ?? '{}')))
        return envelope({
          applied: false,
          dry_run: true,
          target: 'keeper:alpha',
          changed: true,
          before_sha256: 'sha-before',
          new_sha256: 'sha-after',
          snapshot_id: null,
          reload_scope: 'next_turn',
          unified_diff: '',
          validation_warnings: [],
        })
      }
      return json({})
    }))

    const view = render(html`<${KeeperConfigTab} keeperName="alpha" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`)
    const editor = await waitFor(() => view.getByLabelText('keeper.instructions'))
    expect(editor.tagName).toBe('TEXTAREA')
    expect((editor as HTMLTextAreaElement).value).toBe(STORED)

    fireEvent.input(editor, { target: { value: EDITED } })
    fireEvent.click(view.getByRole('button', { name: '변경분 Diff 미리보기' }))

    await waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]!.changes).toEqual([
      { op: 'set_string', table: 'keeper', key: 'instructions', full_key: 'keeper.instructions', value: EDITED },
    ])
  })
})
