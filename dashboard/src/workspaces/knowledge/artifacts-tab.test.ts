// @vitest-environment jsdom

import { html } from 'htm/preact'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, setSingleUserToken, type AuthSession } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { resetRouterForTests } from '../../routes/router'
import { ArtifactsTab } from './artifacts-tab'

const PNG_1X1 = Uint8Array.from(atob(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
), byte => byte.charCodeAt(0))

const DEFAULT_AUTH_METHODS = Object.freeze({ google: false, github: false, dev_token: false })

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeArtifactSummary(id: string, title: string, format: 'html' | 'markdown' = 'html') {
  return {
    id,
    revision: 1,
    title,
    summary: 'Artifact summary',
    format,
    author: 'sangsu',
    created_at: '2026-11-27T05:00:00Z',
    body: { _blob: { sha256: 'a'.repeat(64), bytes: 512 } },
    task_id: null,
    goal_id: null,
  }
}

beforeEach(() => {
  resourceCache.clearAll()
  clearWorkspaceMediaCache()
  setSingleUserToken('artifact-admin-token')
  authSession.value = {
    kind: 'single_user_local',
    mode: 'single_user',
    tokenPresent: true,
    role: 'admin',
    canTokenAdmin: true,
    canTokenRead: true,
    authMethods: DEFAULT_AUTH_METHODS,
    workspaceId: 'default',
  }
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  clearWorkspaceMediaCache()
  setSingleUserToken(null)
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('ArtifactsTab reading a shared source', () => {
  it('reads the open document again on a manual refresh, and says why when it cannot', async () => {
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acct-member',
      email: null,
      displayName: 'member',
      role: 'worker',
      csrfToken: 'csrf',
      authMethods: DEFAULT_AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: true,
    }
    const artId = `artifact-${'4'.repeat(32)}`
    // null is what the source answers once it no longer shares the artifact.
    let content: string | null = 'Read at open'
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({ artifacts: [makeArtifactSummary(artId, 'Report', 'markdown')], diagnostics: [] }))
      }
      if (url.endsWith(`/api/v1/published-artifacts/${artId}`)) {
        return Promise.resolve(content === null
          ? jsonResponse({ error: 'not_found' }, 404)
          : jsonResponse({ artifact: makeArtifactSummary(artId, 'Report', 'markdown'), content, revisions: [] }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => expect(view.container.textContent).toContain('Read at open'))

    content = 'Changed at the source'
    view.container.querySelector<HTMLButtonElement>('.refresh-btn')!.click()
    await waitFor(() => expect(view.container.textContent).toContain('Changed at the source'))

    // The source stops sharing it: the read fails, and the document stays with the reason.
    content = null
    view.container.querySelector<HTMLButtonElement>('.refresh-btn')!.click()
    await waitFor(() => expect(view.queryByRole('alert')?.textContent).toBe('not_found'))
    expect(view.container.textContent).toContain('Changed at the source')
  })
})

describe('ArtifactsTab sandboxed HTML media hydration', () => {
  it('gates srcDoc until workspace media resolves, keeps sandbox="", preserves DOCTYPE, and sends Bearer auth', async () => {
    const artId = `artifact-${'1'.repeat(32)}`
    const mediaPath = `/api/v1/media/${'b'.repeat(64)}`
    let resolveMedia!: (res: Response) => void
    let mediaHeaders: HeadersInit | undefined

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({
          artifacts: [makeArtifactSummary(artId, 'Visual Report', 'html')],
          diagnostics: [],
        }))
      }
      if (url.endsWith(`/api/v1/published-artifacts/${artId}`)) {
        return Promise.resolve(jsonResponse({
          artifact: makeArtifactSummary(artId, 'Visual Report', 'html'),
          content: `<!DOCTYPE html><html><body><h1>Visual</h1><img src="${mediaPath}" alt="Chart"><script>alert(1)</script></body></html>`,
          revisions: [],
        }))
      }
      if (url.endsWith(mediaPath)) {
        mediaHeaders = init?.headers
        return new Promise<Response>((resolve) => { resolveMedia = resolve })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    // While media is in flight: iframe MUST NOT mount yet (zero pre-hydration 401 flash!)
    await waitFor(() => {
      expect(view.queryByTestId('artifact-media-hydrating')).not.toBeNull()
    })
    expect(view.container.querySelector('iframe.kn-artifact-frame')).toBeNull()
    expect(new Headers(mediaHeaders).get('Authorization')).toBe('Bearer artifact-admin-token')

    // Resolve media fetch -> iframe mounts with strict sandbox="" and inline data: URI
    resolveMedia(new Response(PNG_1X1, { status: 200, headers: { 'Content-Type': 'image/png' } }))

    await waitFor(() => {
      const iframe = view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
      expect(iframe).not.toBeNull()
      expect(iframe?.getAttribute('sandbox')).toBe('')
      const srcDoc = iframe?.getAttribute('srcdoc') ?? iframe?.srcdoc ?? ''
      expect(srcDoc.startsWith('<!DOCTYPE html>\n')).toBe(true)
      expect(srcDoc).toContain('data:image/png;base64,')
      expect(srcDoc).not.toContain(mediaPath)
    })
  })

  it('shows honest warning and strips unresolvable media src when media fetch fails', async () => {
    const artId = `artifact-${'2'.repeat(32)}`
    const missingMedia = `/api/v1/media/${'c'.repeat(64)}`

    const fetchMock = vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({
          artifacts: [makeArtifactSummary(artId, 'Broken Img Report', 'html')],
          diagnostics: [],
        }))
      }
      if (url.endsWith(`/api/v1/published-artifacts/${artId}`)) {
        return Promise.resolve(jsonResponse({
          artifact: makeArtifactSummary(artId, 'Broken Img Report', 'html'),
          content: `<html><body><img src="${missingMedia}" alt="Missing"></body></html>`,
          revisions: [],
        }))
      }
      if (url.endsWith(missingMedia)) {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-media-warning')?.textContent).toContain('이미지 1건을 불러오지 못했습니다')
      const iframe = view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
      expect(iframe?.getAttribute('sandbox')).toBe('')
      const srcDoc = iframe?.getAttribute('srcdoc') ?? iframe?.srcdoc ?? ''
      expect(srcDoc).not.toContain(missingMedia)
    })
  })

  it('aborts in-flight HTML media hydration cleanly when sessionEpoch bumps or component unmounts', async () => {
    const artId = `artifact-${'3'.repeat(32)}`
    const mediaPath = `/api/v1/media/${'d'.repeat(64)}`
    let mediaSignal: AbortSignal | undefined

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({
          artifacts: [makeArtifactSummary(artId, 'Slow Report', 'html')],
          diagnostics: [],
        }))
      }
      if (url.endsWith(`/api/v1/published-artifacts/${artId}`)) {
        return Promise.resolve(jsonResponse({
          artifact: makeArtifactSummary(artId, 'Slow Report', 'html'),
          content: `<html><body><img src="${mediaPath}"></body></html>`,
          revisions: [],
        }))
      }
      if (url.endsWith(mediaPath)) {
        mediaSignal = init?.signal ?? undefined
        return new Promise<Response>(() => undefined)
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(mediaSignal).toBeDefined()
    })
    bumpSessionEpoch()
    expect(mediaSignal?.aborted).toBe(true)
    view.unmount()
  })
})

describe('ArtifactsTab check toggle and Markdown collaborative draft entrypoint', () => {
  it('renders ✓ check toggle wired to /api/v1/published-artifact-checks and shows Draft edit button only on Markdown', async () => {
    const mdId = `artifact-${'4'.repeat(32)}`
    const sha = 'a'.repeat(64)
    let checked = false

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({
          artifacts: [makeArtifactSummary(mdId, 'Markdown Spec', 'markdown')],
          diagnostics: [],
        }))
      }
      if (url.endsWith(`/api/v1/published-artifacts/${mdId}`)) {
        return Promise.resolve(jsonResponse({
          artifact: makeArtifactSummary(mdId, 'Markdown Spec', 'markdown'),
          content: '# Markdown Spec\n\nBody text\n',
          revisions: [],
        }))
      }
      if (url.endsWith('/api/v1/published-artifact-checks') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(jsonResponse({ checks: [], diagnostics: [] }))
      }
      if (url.endsWith('/api/v1/published-artifact-checks') && init?.method === 'POST') {
        checked = true
        return Promise.resolve(jsonResponse({
          check: {
            id: mdId,
            revision: 1,
            body_sha256: sha,
            checked: true,
            change_id: `check-${'1'.repeat(32)}`,
            changed_by: 'operator',
            changed_at: '2026-12-01T00:00:00Z',
          },
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-check-toggle')).not.toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
      expect(view.queryByTestId('document-tabs')).not.toBeNull()
    })

    const toggle = view.getByTestId('artifact-check-toggle')
    expect(toggle.getAttribute('aria-pressed')).toBe('false')
    toggle.click()

    await waitFor(() => {
      expect(checked).toBe(true)
      expect(view.getByTestId('artifact-check-toggle').getAttribute('aria-pressed')).toBe('true')
      expect(view.queryByTestId(`artifact-row-checked-${mdId}`)).not.toBeNull()
    })
  })

  it('opens draft editor without render loop and preserves unsaved edits across tab switches', async () => {
    const artA = 'artifact-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    const artB = 'artifact-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
    const blockA = '01950000-0000-7000-8000-0000000000a1'
    const genA = '01950000-0000-7000-8000-0000000000f1'
    let openDraftCalls = 0

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url.endsWith('/api/v1/published-artifacts')) {
        return Promise.resolve(jsonResponse({
          artifacts: [
            {
              id: artA,
              revision: 1,
              title: 'Artifact A',
              summary: 'First doc',
              format: 'markdown',
              author: 'architect',
              created_at: '2026-12-01T00:00:00Z',
              bytes: 32,
              sha256: 'a'.repeat(64),
            },
            {
              id: artB,
              revision: 1,
              title: 'Artifact B',
              summary: 'Second doc',
              format: 'markdown',
              author: 'architect',
              created_at: '2026-12-01T00:00:00Z',
              bytes: 32,
              sha256: 'b'.repeat(64),
            },
          ],
          diagnostics: [],
        }))
      }
      if (url.endsWith('/api/v1/published-artifacts/checks')) {
        return Promise.resolve(jsonResponse({ ok: true, count: 0, checks: [] }))
      }
      if (url.includes(`/api/v1/published-artifacts/${artA}`)) {
        return Promise.resolve(jsonResponse({
          artifact: {
            id: artA,
            revision: 1,
            title: 'Artifact A',
            summary: 'First doc',
            format: 'markdown',
            author: 'architect',
            created_at: '2026-12-01T00:00:00Z',
            bytes: 32,
            sha256: 'a'.repeat(64),
          },
          content: 'server text A',
          revisions: [{ revision: 1, title: 'Artifact A', created_at: '2026-12-01T00:00:00Z', sha256: 'a'.repeat(64) }],
        }))
      }
      if (url.includes(`/api/v1/published-artifacts/${artB}`)) {
        return Promise.resolve(jsonResponse({
          artifact: {
            id: artB,
            revision: 1,
            title: 'Artifact B',
            summary: 'Second doc',
            format: 'markdown',
            author: 'architect',
            created_at: '2026-12-01T00:00:00Z',
            bytes: 32,
            sha256: 'b'.repeat(64),
          },
          content: 'server text B',
          revisions: [{ revision: 1, title: 'Artifact B', created_at: '2026-12-01T00:00:00Z', sha256: 'b'.repeat(64) }],
        }))
      }
      if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
        openDraftCalls += 1
        return Promise.resolve(jsonResponse({
          mode: 'full',
          target: { artifact_id: artA, generation: genA },
          base_publication: 1,
          base_sha256: 'a'.repeat(64),
          rev: 0,
          blocks: [
            {
              id: blockA,
              parent: null,
              body: { kind: 'paragraph', text: [{ kind: 'text', text: 'server text A' }] },
              rev: 0,
              edited_by: 'architect',
              edited_at: '2026-12-01T00:00:00Z',
            },
          ],
          content: 'server text A',
          threads: [],
          next_request_id: '01950000-0000-7000-8000-0000000000e1',
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${artA} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
    })

    // Open draft editor from ArtifactsTab (regression for P0-1 infinite render loop)
    view.getByTestId('artifact-open-draft-btn').click()

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${blockA}`)).not.toBeNull()
    })
    // Allow microtasks/effects to settle and ensure no runaway re-renders
    await new Promise((r) => setTimeout(r, 30))
    expect(openDraftCalls).toBe(1)

    // Type unsaved text in Artifact A
    const textareaA = view.getByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement
    textareaA.value = 'unsaved edit in A'
    textareaA.dispatchEvent(new Event('input', { bubbles: true }))

    await waitFor(() => {
      expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()
    })

    // Switch to Artifact B via master list (regression for P1-3 silent loss on tab switch)
    const rowB = Array.from(view.container.querySelectorAll('.kn-row-btn'))
      .find((el) => el.textContent?.includes('Artifact B')) as HTMLButtonElement | undefined
    expect(rowB).toBeDefined()
    rowB!.click()

    await waitFor(() => {
      expect(view.container.textContent).toContain('server text B')
    })
    // Artifact A tab retains its dirty dot while viewing B
    expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()

    // Switch back to Artifact A via DocumentTabs
    view.getByTestId(`doc-tab-${artA}`).click()

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${blockA}`)).not.toBeNull()
    })
    expect((view.getByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement).value).toBe(
      'unsaved edit in A',
    )
    expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()
  })
})

describe('ArtifactsTab RBAC Zero-404 Matrix & Document Import to Draft', () => {
  it('fires zero /published-artifact-checks requests and hides checks, Draft edit, and Import across multi_account admin/worker/shared-source', async () => {
    const mdId = `artifact-${'5'.repeat(32)}`
    const sessions: readonly { readonly label: string; readonly session: AuthSession }[] = [
      {
        label: 'multi_account admin (own)',
        session: {
          kind: 'multi_account_signed_in',
          mode: 'multi_account',
          accountId: 'acct-admin',
          email: null,
          displayName: 'admin',
          role: 'admin',
          csrfToken: 'csrf-a',
          authMethods: DEFAULT_AUTH_METHODS,
          workspaceId: 'default',
          readsSharedSource: false,
        },
      },
      {
        label: 'multi_account worker (own)',
        session: {
          kind: 'multi_account_signed_in',
          mode: 'multi_account',
          accountId: 'acct-worker',
          email: null,
          displayName: 'worker',
          role: 'worker',
          csrfToken: 'csrf-w',
          authMethods: DEFAULT_AUTH_METHODS,
          workspaceId: 'default',
          readsSharedSource: false,
        },
      },
      {
        label: 'multi_account worker (shared source)',
        session: {
          kind: 'multi_account_signed_in',
          mode: 'multi_account',
          accountId: 'acct-shared',
          email: null,
          displayName: 'shared',
          role: 'worker',
          csrfToken: 'csrf-s',
          authMethods: DEFAULT_AUTH_METHODS,
          workspaceId: 'default',
          readsSharedSource: true,
        },
      },
    ]

    for (const entry of sessions) {
      resourceCache.clearAll()
      authSession.value = entry.session
      const requestedUrls: string[] = []
      vi.stubGlobal(
        'fetch',
        vi.fn<typeof globalThis.fetch>((input) => {
          const url = String(input)
          requestedUrls.push(url)
          if (url.endsWith('/api/v1/published-artifacts')) {
            return Promise.resolve(jsonResponse({
              artifacts: [makeArtifactSummary(mdId, 'Multi-Account Spec', 'markdown')],
              diagnostics: [],
            }))
          }
          if (url.endsWith(`/api/v1/published-artifacts/${mdId}`)) {
            return Promise.resolve(jsonResponse({
              artifact: makeArtifactSummary(mdId, 'Multi-Account Spec', 'markdown'),
              content: '# Multi-Account Spec\n\nRead-only view',
              revisions: [],
            }))
          }
          return Promise.resolve(new Response(null, { status: 404 }))
        }),
      )

      const view = render(html`
        <${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)

      await waitFor(() => {
        expect(view.container.textContent).toContain('Read-only view')
      })

      expect(requestedUrls.some((u) => u.includes('/published-artifact-checks')), entry.label).toBe(false)
      expect(requestedUrls.some((u) => u.includes('/artifact-drafts')), entry.label).toBe(false)
      expect(view.queryByTestId('artifact-check-toggle'), entry.label).toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn'), entry.label).toBeNull()
      expect(view.queryByTestId('artifacts-import-btn'), entry.label).toBeNull()
      view.unmount()
    }
  })

  it('fires zero artifact/check/draft fetches for single_user_local worker, player, and canTokenAdmin=false', async () => {
    const mdId = `artifact-${'6'.repeat(32)}`
    const restrictedSessions: readonly AuthSession[] = [
      {
        kind: 'single_user_local',
        mode: 'single_user',
        tokenPresent: true,
        role: 'worker',
        canTokenAdmin: false,
        canTokenRead: true,
        authMethods: DEFAULT_AUTH_METHODS,
        workspaceId: 'default',
      },
      {
        kind: 'single_user_local',
        mode: 'single_user',
        tokenPresent: true,
        role: 'player',
        canTokenAdmin: false,
        canTokenRead: false,
        authMethods: DEFAULT_AUTH_METHODS,
        workspaceId: 'default',
      },
      {
        kind: 'single_user_local',
        mode: 'single_user',
        tokenPresent: false,
        role: 'admin',
        canTokenAdmin: false,
        canTokenRead: false,
        authMethods: DEFAULT_AUTH_METHODS,
        workspaceId: 'default',
      },
    ]

    for (const s of restrictedSessions) {
      resourceCache.clearAll()
      authSession.value = s
      const fetchMock = vi.fn<typeof globalThis.fetch>(() => Promise.resolve(new Response(null, { status: 404 })))
      vi.stubGlobal('fetch', fetchMock)

      const view = render(html`
        <${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)

      await waitFor(() => {
        expect(view.queryByTestId('artifacts-admin-locked')).not.toBeNull()
      })
      expect(fetchMock).not.toHaveBeenCalled()
      expect(view.queryByTestId('artifact-open-draft-btn')).toBeNull()
      expect(view.queryByTestId('artifacts-import-btn')).toBeNull()
      view.unmount()
    }
  })

  it('clears editingDraftIds immediately when canUseSingleUserTokenAdmin becomes false', async () => {
    const mdId = `artifact-${'7'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000077'
    const genId = '01950000-0000-7000-8000-000000000078'

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (url.endsWith('/api/v1/published-artifacts')) {
          return Promise.resolve(jsonResponse({
            artifacts: [makeArtifactSummary(mdId, 'Editable Spec', 'markdown')],
            diagnostics: [],
          }))
        }
        if (url.endsWith(`/api/v1/published-artifacts/${mdId}`)) {
          return Promise.resolve(jsonResponse({
            artifact: makeArtifactSummary(mdId, 'Editable Spec', 'markdown'),
            content: 'Draft body',
            revisions: [],
          }))
        }
        if (url.endsWith('/api/v1/published-artifact-checks')) {
          return Promise.resolve(jsonResponse({ checks: [], diagnostics: [] }))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse({
            mode: 'full',
            target: { artifact_id: mdId, generation: genId },
            base_publication: 1,
            base_sha256: 'a'.repeat(64),
            rev: 0,
            blocks: [
              {
                id: blockId,
                parent: null,
                body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Draft body' }] },
                rev: 0,
                edited_by: 'operator',
                edited_at: '2026-12-02T00:00:00Z',
              },
            ],
            content: 'Draft body',
            threads: [],
            exports: [],
            next_request_id: '01950000-0000-7000-8000-000000000079',
          }))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
    })
    fireEvent.click(view.getByTestId('artifact-open-draft-btn'))
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
    })

    // Downgrade session -> editingDraftIds cleared & ArtifactDraftEditor unmounted immediately
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acct-admin',
      email: null,
      displayName: 'admin',
      role: 'admin',
      csrfToken: 'csrf',
      authMethods: DEFAULT_AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: false,
    }
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn')).toBeNull()
    })
  })

  it('imports a document attachment into a new artifact and opens it directly in ArtifactDraftEditor', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const srcAttId = `att_${'9'.repeat(64)}`
    const importedId = `artifact-${'8'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000088'
    const genId = '01950000-0000-7000-8000-000000000089'
    const importRequests: Array<Record<string, unknown>> = []

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (url.endsWith('/api/v1/published-artifacts')) {
          return Promise.resolve(jsonResponse({ artifacts: [], diagnostics: [] }))
        }
        if (url.endsWith('/api/v1/published-artifact-checks')) {
          return Promise.resolve(jsonResponse({ checks: [], diagnostics: [] }))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts/imports')) {
          importRequests.push(JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>)
          return Promise.resolve(
            jsonResponse(
              {
                status: 'imported',
                source_attachment_id: srcAttId,
                source_format: 'docx',
                artifact: makeArtifactSummary(importedId, '가져온 설계서', 'markdown'),
                draft: {
                  mode: 'full',
                  target: { artifact_id: importedId, generation: genId },
                  base_publication: 1,
                  base_sha256: 'a'.repeat(64),
                  rev: 0,
                  blocks: [
                    {
                      id: blockId,
                      parent: null,
                      body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Imported paragraph' }] },
                      rev: 0,
                      edited_by: 'operator',
                      edited_at: '2026-12-02T01:00:00Z',
                    },
                  ],
                  content: 'Imported paragraph',
                  threads: [],
                  exports: [],
                  next_request_id: '01950000-0000-7000-8000-00000000008a',
                },
              },
              201,
            ),
          )
        }
        if (url.endsWith(`/api/v1/published-artifacts/${importedId}`)) {
          return Promise.resolve(jsonResponse({
            artifact: makeArtifactSummary(importedId, '가져온 설계서', 'markdown'),
            content: 'Imported paragraph',
            revisions: [],
          }))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    const importBtn = await view.findByTestId('artifacts-import-btn')
    fireEvent.click(importBtn)

    const titleInput = await view.findByTestId('artifacts-import-title-input')
    const attInput = view.getByTestId('artifacts-import-attachment-input')
    fireEvent.input(titleInput, { target: { value: '가져온 설계서' } })
    fireEvent.input(attInput, { target: { value: srcAttId } })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Imported paragraph')
    })
    expect(importRequests).toEqual([{ attachment_id: srcAttId, title: '가져온 설계서' }])
  })

  it('retries draft opening by published identity without another import request', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const attachmentId = `att_${'5'.repeat(64)}`
    const artifactId = `artifact-${'5'.repeat(32)}`
    const artifact = makeArtifactSummary(artifactId, '이미 발행된 설계서', 'markdown')
    const imports = vi.fn(() => jsonResponse({
      error: 'Shared draft storage is unavailable.',
      code: 'draft_unavailable',
      artifact_id: artifactId,
      revision: artifact.revision,
      artifact,
    }, 503))
    const openDraft = vi.fn((_payload: unknown) => jsonResponse({ error: 'Draft still unavailable.' }, 503))
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/artifact-drafts/imports') && init?.method === 'POST') return imports()
      if (url.endsWith('/api/v1/artifact-drafts') && init?.method === 'POST') {
        return openDraft(JSON.parse(String(init.body)))
      }
      if (url.endsWith('/api/v1/published-artifacts')) {
        return jsonResponse({ artifacts: imports.mock.calls.length > 0 ? [artifact] : [], diagnostics: [] })
      }
      if (url.endsWith('/api/v1/published-artifact-checks')) return jsonResponse({ checks: [], diagnostics: [] })
      if (url.endsWith(`/api/v1/published-artifacts/${artifactId}`)) {
        return jsonResponse({ artifact, content: '설계서 본문', revisions: [] })
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`<${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByTestId('artifacts-import-btn'))
    fireEvent.input(await view.findByTestId('artifacts-import-attachment-input'), { target: { value: attachmentId } })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => expect(openDraft).toHaveBeenCalledWith(expect.objectContaining({
      artifact_id: artifactId,
      revision: artifact.revision,
    })))
    expect(view.queryByTestId('artifacts-import-panel')).toBeNull()
    expect(imports).toHaveBeenCalledTimes(1)
  })

  it('clears importedDraft seed on mount so switching tabs and returning reloads live server rev=1 instead of stale rev=0', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const srcAttId = `att_${'c'.repeat(64)}`
    const importedId = `artifact-${'9'.repeat(32)}`
    const otherId = `artifact-${'1'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000091'
    const genId = '01950000-0000-7000-8000-000000000092'
    let serverRev = 0
    let serverText = 'Imported initial rev0'
    let openDraftCalls = 0
    const artifactsList = [makeArtifactSummary(otherId, 'Other Spec', 'markdown')]

    const makeServerDraft = () => ({
      mode: 'full',
      target: { artifact_id: importedId, generation: genId },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: serverRev,
      blocks: [
        {
          id: blockId,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: serverText }] },
          rev: serverRev,
          edited_by: 'operator',
          edited_at: '2026-12-02T01:10:00Z',
        },
      ],
      content: serverText,
      threads: [],
      exports: [],
      next_request_id: '01950000-0000-7000-8000-000000000093',
    })

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (url.endsWith('/api/v1/published-artifacts')) {
          return Promise.resolve(jsonResponse({ artifacts: artifactsList, diagnostics: [] }))
        }
        if (url.endsWith('/api/v1/published-artifact-checks')) {
          return Promise.resolve(jsonResponse({ checks: [], diagnostics: [] }))
        }
        if (url.endsWith(`/api/v1/published-artifacts/${otherId}`)) {
          return Promise.resolve(jsonResponse({
            artifact: makeArtifactSummary(otherId, 'Other Spec', 'markdown'),
            content: 'Other doc body',
            revisions: [],
          }))
        }
        if (url.endsWith(`/api/v1/published-artifacts/${importedId}`)) {
          return Promise.resolve(jsonResponse({
            artifact: makeArtifactSummary(importedId, 'Imported Tab Doc', 'markdown'),
            content: serverText,
            revisions: [],
          }))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts/imports')) {
          const summary = makeArtifactSummary(importedId, 'Imported Tab Doc', 'markdown')
          if (!artifactsList.some((a) => a.id === importedId)) {
            artifactsList.unshift(summary)
          }
          return Promise.resolve(
            jsonResponse(
              {
                status: 'imported',
                source_attachment_id: srcAttId,
                source_format: 'docx',
                artifact: summary,
                draft: makeServerDraft(),
              },
              201,
            ),
          )
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${importedId}/saves`)) {
          serverRev = 1
          serverText = 'Saved live rev1'
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              rev: 1,
              blocks: makeServerDraft().blocks,
              merged: [],
              next_request_id: '01950000-0000-7000-8000-000000000094',
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${importedId}`)) {
          return Promise.resolve(jsonResponse(makeServerDraft()))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          openDraftCalls += 1
          return Promise.resolve(jsonResponse(makeServerDraft()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactsTab} subroute="artifacts" entityId=${otherId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.container.textContent).toContain('Other doc body')
    })

    // 1. Import doc A inline -> opens immediately from one-shot seed
    fireEvent.click(view.getByTestId('artifacts-import-btn'))
    fireEvent.input(await view.findByTestId('artifacts-import-attachment-input'), {
      target: { value: srcAttId },
    })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => {
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Imported initial rev0')
    })
    expect(openDraftCalls).toBe(0)

    // 2. Edit & save -> rev=1 on server
    fireEvent.input(view.getByTestId(`draft-block-input-${blockId}`), {
      target: { value: 'Saved live rev1' },
    })
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(serverRev).toBe(1)
      expect(view.getByTestId('artifact-draft-rev').textContent).toBe('draft rev 1')
    })

    // 3. Switch tab to Other Spec (unmounting doc A's editor), then switch back to doc A
    fireEvent.click(view.getByTestId(`doc-tab-${otherId}`))
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).toBeNull()
    })
    fireEvent.click(view.getByTestId(`doc-tab-${importedId}`))

    // 4. Remounted editor MUST fetch live rev=1 from server, never stale rev=0 seed!
    await waitFor(() => {
      expect(openDraftCalls).toBe(1)
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Saved live rev1')
    })
  })
})
