// @vitest-environment jsdom

import { storedUpload } from '../../test-support/attachment-upload'
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { uuidV7 as generateUuidV7 } from '../../lib/uuid'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import type { ObserverFrame } from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { sayYes } from '../../test-support/confirm'
import { forgetArtifactEdits, keepArtifactEdits, unsavedArtifactEdits } from './artifact-unsaved-edits'
import { ArtifactDraftEditor, SlashCommandMenu, type DraftDirtyBlockMap } from './unified-doc-editor'

const observerListeners = new Set<(frame: ObserverFrame) => void>()

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      observerListeners.add(listener)
      return () => {
        observerListeners.delete(listener)
      }
    },
  }
})

function emitTestObserverFrame(frame: ObserverFrame): void {
  for (const listener of observerListeners) {
    listener(frame)
  }
}

const ART_ID = `artifact-${'9'.repeat(32)}`

function savedCommand({ target, request, expected }: Record<string, unknown>) {
  return { target, request, expected }
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function recordedDiscussion(draft: { threads: readonly Record<string, unknown>[] }, init?: RequestInit) {
  const { request } = JSON.parse(String(init?.body))
  const { id, command } = request
  const actor = 'operator'
  const at = '2026-12-01T10:01:00Z'
  const body = [{ kind: 'text', text: command.body }]
  const message = { id, body, body_text: command.body, mentions: [] }
  const threads = command.kind === 'comment'
    ? [...draft.threads, {
        ...message, author: actor, created_at: at, anchor: command.anchor,
        anchor_state: { state: 'anchored', start: 0, stop: command.anchor.quote.length },
        proposal: command.proposal ?? null, proposal_status: command.proposal ? 'pending' : 'none',
        applied_revision: null, status: 'open', replies: [], answers: [],
      }]
    : draft.threads.map(thread => thread.id !== command.thread_id ? thread : {
        ...thread, replies: [{ ...message, actor, at }],
      })
  return {
    ...draft, threads, replayed: false, mention_deliveries: [],
    event: { event_kind: 'command', actor, at, mentions: [], request: { id, command: { ...command, body } } },
  }
}

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('UnifiedDocEditor (SlashCommandMenu + ArtifactDraftEditor)', () => {
  it('filters and selects slash command blocks', () => {
    const onSelect = vi.fn()
    const view = render(html`
      <${SlashCommandMenu} query="table" activeIndex=${0} onSelect=${onSelect} onClose=${vi.fn()} />
    `)
    fireEvent.click(view.getByTestId('slash-cmd-table'))
    expect(onSelect).toHaveBeenCalledTimes(1)
    expect(onSelect.mock.calls[0]![0].id).toBe('table')
  })

  it('handles 3-way partial conflict preserving server merged blocks, comment rail anchor gating, and base_uncertain publish retry', async () => {
    const gen = generateUuidV7()
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const tAnchored = generateUuidV7()
    const tLost = generateUuidV7()

    const initialDraft = {
      mode: 'full',
      target: { artifact_id: ART_ID, generation: gen },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 1,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Alpha block' }] },
          rev: 1,
          edited_by: 'keeper-a',
          edited_at: '2026-12-01T00:00:00Z',
        },
        {
          id: b2,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Beta block' }] },
          rev: 1,
          edited_by: 'keeper-b',
          edited_at: '2026-12-01T00:00:00Z',
        },
      ],
      content: 'Alpha block\n\nBeta block',
      threads: [
        {
          id: tAnchored,
          anchor: { block: b1, quote: 'Alpha', prefix: '', suffix: ' block' },
          anchor_state: { state: 'anchored', start: 0, stop: 5 },
          author: 'operator',
          created_at: '2026-12-01T00:00:00Z',
          body: [{ kind: 'text', text: 'Check @keeper-b' }],
          body_text: 'Check @keeper-b',
          mentions: [
            { keeper: 'keeper-b', request_id: 'req-1', delivery: { kind: 'accepted' } },
            { keeper: 'keeper-c', request_id: 'req-2', delivery: { kind: 'not_recorded', reason: 'no delivery record found' } },
          ],
          proposal: 'Executive',
          proposal_status: 'pending',
          applied_revision: null,
          status: 'open',
          replies: [],
          answers: [],
        },
        {
          id: tLost,
          anchor: { block: b2, quote: 'DeletedQuote', prefix: '', suffix: '' },
          anchor_state: { state: 'anchor_lost' },
          author: 'operator',
          created_at: '2026-12-01T00:00:00Z',
          body: [{ kind: 'text', text: 'Stale proposal' }],
          body_text: 'Stale proposal',
          mentions: [],
          proposal: 'Replacement',
          proposal_status: 'pending',
          applied_revision: null,
          status: 'open',
          replies: [],
          answers: [],
        },
      ],
      next_request_id: generateUuidV7(),
    }

    const finalBlocks = initialDraft.blocks.map(block => ({
      ...block, rev: 3,
      body: { kind: 'paragraph', text: [{ kind: 'text', text: block.id === b1 ? 'Alpha auto-merged' : 'Beta theirs' }] },
    }))
    let saveCalls = 0
    const publications: unknown[] = []
    const since: (string | null)[] = []
    const savedPayloads: Record<string, unknown>[] = []

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/artifact-drafts') && init?.method === 'POST') {
        return Promise.resolve(jsonResponse(initialDraft))
      }
      if (url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
        saveCalls += 1
        const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        savedPayloads.push(body)
        if (saveCalls === 1) {
          return Promise.resolve(
            jsonResponse(
              {
                status: 'conflict',
                current_rev: 2,
                conflicts: [
                  {
                    block: b2,
                    reason: {
                      kind: 'overlap',
                      hunks: [
                        { kind: 'changed', base: ['Beta block'], ours: ['Beta ours'], theirs: ['Beta theirs'] },
                      ],
                    },
                  },
                ],
                merged: [
                  {
                    id: b1,
                    parent: null,
                    body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Alpha auto-merged' }] },
                    rev: 2,
                    edited_by: 'operator',
                    edited_at: '2026-12-01T00:01:00Z',
                  },
                ],
              },
              409,
            ),
          )
        }
        return Promise.resolve(
          jsonResponse({
            status: 'saved',
            ...savedCommand(body),
            rev: 3,
            blocks: finalBlocks,
            merged: [],
            next_request_id: generateUuidV7(),
          }),
        )
      }
      if (url.includes(`/api/v1/artifact-drafts/${ART_ID}/publications`)) {
        publications.push(JSON.parse(String(init?.body)))
        if (publications.length === 1) {
          return Promise.resolve(
            jsonResponse(
              {
                status: 'base_uncertain', code: 'base_uncertain',
                target: initialDraft.target, draft_revision: 3, publication: 2,
                error: 'publication revision 2 succeeded, but draft base update did not complete',
              },
              503,
            ),
          )
        }
        return Promise.resolve(
          jsonResponse({
            status: 'published', draft_revision: 3,
            artifact: { id: ART_ID, revision: 2, format: 'markdown', body: { _blob: { sha256: 'b'.repeat(64) } } },
            already_current: false,
            target: initialDraft.target,
            base_publication: 2,
            base_sha256: 'b'.repeat(64),
            rev: 5,
            next_request_id: generateUuidV7(),
          }, 201),
        )
      }
      if (url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
        if (publications.length > 0) {
          since.push(new URL(url, window.location.origin).searchParams.get('since'))
          const rev = 3 + publications.length
          return Promise.resolve(jsonResponse({
            ...initialDraft, rev,
            base_publication: publications.length, base_sha256: (publications.length === 1 ? 'a' : 'b').repeat(64),
            blocks: initialDraft.blocks.map(block => ({
              ...block, rev, body: { kind: 'paragraph', text: [{ kind: 'text', text: 'peer ' + rev }] },
            })),
          }))
        }
        const rev = saveCalls >= 2 ? 3 : 2
        return Promise.resolve(jsonResponse({
          ...initialDraft, rev, blocks: rev === 3 ? finalBlocks : initialDraft.blocks.map(block => ({ ...block, rev })),
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const onPublished = vi.fn()
    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Collaborative Spec"
        artifactRevision=${1}
        onPublished=${onPublished}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
    })

    // Verify comment rail anchor gating & honest mention delivery badges
    const acceptAnchored = view.getByTestId(`thread-accept-${tAnchored}`) as HTMLButtonElement
    const acceptLost = view.getByTestId(`thread-accept-${tLost}`) as HTMLButtonElement
    expect(acceptAnchored.disabled).toBe(false)
    expect(acceptLost.disabled).toBe(true)
    const mentionsText = view.getByTestId(`thread-mentions-${tAnchored}`).textContent ?? ''
    expect(mentionsText).toContain('전달 수락됨')
    expect(mentionsText).toContain('전달 기록 없음')

    // Only submitted blocks can be auto-merged by the server.
    fireEvent.input(view.getByTestId(`draft-block-input-${b1}`), { target: { value: 'Alpha ours' } })
    fireEvent.input(view.getByTestId(`draft-block-input-${b2}`), { target: { value: 'Beta ours' } })
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))

    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).not.toBeNull()
      expect(view.getByTestId('conflict-merged-count').textContent).toContain('1개 블록')
    })
    const conflictDiffPres = Array.from(view.getByTestId('edit-conflict').querySelectorAll<HTMLPreElement>('pre.kn-diff-pre'))
    expect(conflictDiffPres.length).toBeGreaterThanOrEqual(2)
    for (const pre of conflictDiffPres) {
      expect(pre.tabIndex).toBe(0)
      expect(pre.getAttribute('aria-label')).toBeTruthy()
    }

    // Select 'theirs' for hunk 0 and retry -> verifies expected=2 AND merged b1 carried over!
    fireEvent.click(view.getByTestId('hunk-0-theirs'))
    fireEvent.click(view.getByTestId('conflict-resolve-retry-btn'))

    await waitFor(() => {
      expect(saveCalls).toBe(2)
      expect(view.queryByTestId('edit-conflict')).toBeNull()
    })
    expect(savedPayloads[1]!.expected).toBe(2)
    const retryOps = savedPayloads[1]!.ops as { id: string; body: { text: string } }[]
    expect(retryOps.find((o) => o.id === b1)?.body.text).toBe('Alpha auto-merged')
    expect(retryOps.find((o) => o.id === b2)?.body.text).toBe('Beta theirs')

    // Publish -> base_uncertain -> idempotent retry button succeeds!
    fireEvent.click(view.getByTestId('artifact-draft-publish-btn'))
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-publish-retry')).not.toBeNull()
    })
    const publishNotice = view.getByTestId('artifact-draft-publish-notice')
    const publishRetryBtn = view.getByTestId('artifact-draft-publish-retry')
    const publishAlert = publishNotice.querySelector<HTMLElement>('[role="alert"]')
    expect(publishNotice.getAttribute('role')).toBeNull()
    expect(publishAlert).not.toBeNull()
    expect(publishAlert!.contains(publishRetryBtn)).toBe(false)
    emitTestObserverFrame({
      id: 'after-publication', event: 'dashboard_observation_changed',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] }, raw: '',
    })
    const peerText = () => (view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement).value
    await waitFor(() => expect(peerText()).toBe('peer 4'))
    fireEvent.click(publishRetryBtn)
    await waitFor(() => expect(onPublished).toHaveBeenCalledWith(2))
    expect(publications).toEqual([
      { target: initialDraft.target, draft_revision: 3 },
      { target: initialDraft.target, draft_revision: 3, recover_publication: 2 },
    ])
    expect(since).toEqual(['3', '4'])
    expect(peerText()).toBe('peer 5')
  })

  it.each([
    'error status', 'new publication with 200', 'different draft version', 'different generation',
    'different published artifact', 'different hash', 'missing disposition', 'missing next request',
    'incomplete recovery', 'other recovery version',
  ])('does not switch documents or offer an unsafe retry on %s', async (fault) => {
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const seed = {
      mode: 'full', target, rev: 3, base_publication: 1, base_sha256: 'a'.repeat(64),
      blocks: [], threads: [], content: '', next_request_id: generateUuidV7(),
    }
    const artifact = { id: ART_ID, revision: 2, format: 'markdown', body: { _blob: { sha256: 'b'.repeat(64) } } }
    const receipt: Record<string, unknown> = {
      status: 'published', target, rev: 4, draft_revision: 3, artifact,
      already_current: false, base_publication: 2, base_sha256: 'b'.repeat(64), next_request_id: generateUuidV7(),
    }
    const request = vi.fn<typeof fetch>(async () => {
      switch (fault) {
        case 'error status': return jsonResponse(receipt, 503)
        case 'new publication with 200': return jsonResponse(receipt)
        case 'different draft version': receipt.draft_revision = 4; break
        case 'different generation': receipt.target = { ...target, generation: generateUuidV7() }; break
        case 'different published artifact': receipt.artifact = { ...artifact, id: `artifact-${'b'.repeat(32)}` }; break
        case 'different hash': receipt.base_sha256 = 'a'.repeat(64); break
        case 'missing disposition': delete receipt.already_current; break
        case 'missing next request': delete receipt.next_request_id; break
        case 'incomplete recovery':
        case 'other recovery version':
          return jsonResponse({
            status: 'base_uncertain', code: 'base_uncertain', error: 'base not confirmed', target,
            draft_revision: fault === 'incomplete recovery' ? 3 : 4,
            publication: fault === 'incomplete recovery' ? undefined : 2,
          }, 503)
      }
      return jsonResponse(receipt, 201)
    })
    vi.stubGlobal('fetch', request)
    const onPublished = vi.fn()
    const refresh = vi.fn()
    const view = render(html`<${ArtifactDraftEditor}
      artifactId=${ART_ID} artifactTitle="Draft" artifactRevision=${1} initialDraft=${seed}
      onPublished=${onPublished} onRefreshPublishedList=${refresh} onClose=${vi.fn()} onNavigate=${vi.fn()}
    />`)
    fireEvent.click(await view.findByTestId('artifact-draft-publish-btn'))
    await view.findByTestId('artifact-draft-publish-notice')
    expect(view.queryByTestId('artifact-draft-publish-retry')).toBeNull()
    expect(onPublished).not.toHaveBeenCalled()
    expect(refresh).not.toHaveBeenCalled()
    expect(request).toHaveBeenCalledTimes(1)
  })

  it('recovers incomplete deltas once and catches up on concurrent invalidations without dropping edits', async () => {
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const mine = generateUuidV7()
    const peer = generateUuidV7()
    const block = (id: string, text: string, rev: number) => ({
      id, parent: null, rev, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
      body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
    })
    const base = { target, base_publication: 1, base_sha256: 'a'.repeat(64), threads: [], exports: [] }
    const full = (rev: number) => ({
      ...base, mode: 'full', rev, next_request_id: generateUuidV7(),
      blocks: [block(mine, 'old', 0), block(peer, 'peer ' + rev, rev)], content: 'old\n\npeer ' + rev,
    })
    const delta = (from_rev: number) => ({
      ...base, mode: 'delta', from_rev, rev: from_rev + 1, next_request_id: generateUuidV7(),
      changed_blocks: [block(peer, 'peer ' + (from_rev + 1), from_rev + 1)],
      deleted_blocks: [], block_order: [mine, peer],
    })
    const requests: (string | null)[] = []
    let finish!: () => void
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      if (init?.method === 'POST') return jsonResponse(full(0))
      const url = new URL(String(input), window.location.origin)
      const since = url.searchParams.get('since')
      requests.push(since)
      switch (requests.length) {
        case 1:
          return new Promise<Response>(resolve => {
            finish = () => resolve(jsonResponse({ ...delta(0), block_order: [peer] }))
          })
        case 2: return jsonResponse(full(1))
        case 3: return jsonResponse(delta(1))
        case 4: return jsonResponse({ ...delta(2), block_order: [mine, null, peer] })
        case 5: return jsonResponse({ ...full(3), target: { ...target, artifact_id: `artifact-${'b'.repeat(32)}` } })
        case 6: return jsonResponse(delta(2))
        default: return jsonResponse({}, 503)
      }
    }))
    const notify = (id: string) => emitTestObserverFrame({
      id, event: 'dashboard_observation_changed',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] }, raw: '',
    })
    const view = render(html`<${ArtifactDraftEditor}
      artifactId=${ART_ID} artifactTitle="Draft" artifactRevision=${1}
      onClose=${vi.fn()} onNavigate=${vi.fn()}
    />`)
    const input = (id: string) => view.getByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
    await view.findByTestId(`draft-block-input-${mine}`)
    fireEvent.input(input(mine), { target: { value: 'my edits' } })
    notify('first')
    await waitFor(() => expect(requests).toEqual(['0']))
    notify('while reading')
    notify('one more')
    finish()
    await waitFor(() => expect(input(peer).value).toBe('peer 2'))
    expect(requests).toEqual(['0', null, '1'])
    expect(input(mine).value).toBe('my edits')
    notify('broken delta')
    fireEvent.click(await view.findByTestId('draft-sync-retry'))
    await waitFor(() => expect(input(peer).value).toBe('peer 3'))
    expect(input(mine).value).toBe('my edits')
    expect(view.queryByTestId('draft-sync-error')).toBeNull()
    expect(requests).toEqual(['0', null, '1', '2', null, '2'])
  })

  it('preserves pre-SSE block baseRev when saving after a remote SSE delta advances draft.rev', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    const initialDraft = {
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 0,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'code', language: 'txt', text: 'line1\nline2\nline3' },
          rev: 0,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: '```txt\nline1\nline2\nline3\n```',
      threads: [],
      next_request_id: generateUuidV7(),
    }

    const savePayloads: Record<string, unknown>[] = []
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
        return Promise.resolve(jsonResponse(initialDraft))
      }
      if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`) && url.includes('since=0')) {
        return Promise.resolve(
          jsonResponse({
            mode: 'delta',
            target,
            base_publication: 1,
            base_sha256: 'a'.repeat(64),
            from_rev: 0,
            rev: 1,
            changed_blocks: [
              {
                id: b1,
                parent: null,
                body: { kind: 'code', language: 'txt', text: 'REMOTE1\nline2\nline3' },
                rev: 1,
                edited_by: 'keeper-a',
                edited_at: '2026-12-01T10:01:00Z',
              },
            ],
            deleted_blocks: [],
            block_order: [b1],
            threads: [],
            next_request_id: generateUuidV7(),
          }),
        )
      }
      if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        savePayloads.push(parsed)
        return Promise.resolve(
          jsonResponse({
            status: 'saved',
            ...savedCommand(parsed),
            rev: 2,
            blocks: [
              {
                id: b1,
                parent: null,
                body: { kind: 'code', language: 'txt', text: 'REMOTE1\nline2\nLOCAL3' },
                rev: 2,
                edited_by: 'operator',
                edited_at: '2026-12-01T10:02:00Z',
              },
            ],
            merged: [b1],
            next_request_id: generateUuidV7(),
          }),
        )
      }
      if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
        return Promise.resolve(jsonResponse({
          ...initialDraft, rev: 2, blocks: initialDraft.blocks.map(block => ({
            ...block, rev: 2, body: { kind: 'code', language: 'txt', text: 'REMOTE1\nline2\nLOCAL3' },
          })),
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Concurrent SSE Test"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
    })

    // User starts editing b1 at rev 0
    fireEvent.input(view.getByTestId(`draft-block-input-${b1}`), {
      target: { value: '```txt\nline1\nline2\nLOCAL3\n```' },
    })

    // Remote SSE delta advances draft.rev from 0 to 1 while b1 is dirty
    emitTestObserverFrame({
      event: 'invalidation',
      id: 'evt-1',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] },
      raw: '',
    })

    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 1')
      expect(view.queryByTestId(`remote-edit-banner-${b1}`)).not.toBeNull()
    })

    // Saving MUST send expected=0 (pre-SSE baseRev) so server executes 3-way diff3!
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(savePayloads.length).toBe(1)
    })
    expect(savePayloads[0]!.expected).toBe(0)
  })

  it.each([
    'saved', 'conflict', 'error status', 'accepted only', 'different file',
    'missing after save', 'different generation', 'refresh failed', 'second save failed',
  ])('continues a multi-file draft only from a confirmed insertion (%s)', async (outcome) => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    const blocks: Record<string, unknown>[] = [
      {
        id: b1,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Intro' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
    ]

    let uploadCount = 0
    const savePayloads: Record<string, unknown>[] = []
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
        return Promise.resolve(
          jsonResponse({
            mode: 'full',
            target,
            base_publication: 1,
            base_sha256: 'a'.repeat(64),
            rev: currentRev,
            blocks,
            content: 'Intro',
            threads: [],
            next_request_id: generateUuidV7(),
          }),
        )
      }
      if (method === 'POST' && url.includes('/api/v1/attachments')) {
        uploadCount += 1
        const hex = String(uploadCount).repeat(64).slice(0, 64)
        const attId = `att_${hex}`
        return Promise.resolve(storedUpload(init, {
          attachment_id: attId, mime_type: 'image/png', kind: 'image', width: 1, height: 1,
          filename: `shot-${uploadCount}.png`,
        }))
      }
      if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        savePayloads.push(parsed)
        const [op] = parsed.ops as [{ id: string; body: { attachment: string; caption: string } }]
        currentRev += 1
        if (outcome === 'conflict') {
          return Promise.resolve(jsonResponse({
            status: 'conflict', current_rev: currentRev, merged: [],
            conflicts: [{ block: op.id, reason: { kind: 'anchor_gone' } }],
          }, 409))
        }
        const inserted = {
          id: op.id,
          parent: null,
          body: {
            kind: 'media',
            attachment: op.body.attachment,
            caption: [{ kind: 'text', text: op.body.caption }],
          },
          rev: currentRev,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:01:00Z',
        }
        if (outcome !== 'missing after save') blocks.push(inserted)
        const changed = outcome === 'different file'
          ? { ...inserted, body: { ...inserted.body, attachment: 'att_' + 'f'.repeat(64) } }
          : inserted
        const failed = outcome === 'error status' || (outcome === 'second save failed' && currentRev === 2)
        return Promise.resolve(jsonResponse({
          status: 'saved', target, request: parsed.request, expected: parsed.expected,
          rev: currentRev, blocks: [changed], merged: [], next_request_id: generateUuidV7(),
        }, failed ? 503 : outcome === 'accepted only' ? 202 : 200))
      }
      if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
        if (outcome === 'refresh failed') return Promise.resolve(jsonResponse({}, 403))
        return Promise.resolve(
          jsonResponse({
            mode: 'full',
            target: outcome === 'different generation' ? { ...target, generation: generateUuidV7() } : target,
            base_publication: 1,
            base_sha256: 'a'.repeat(64),
            rev: currentRev,
            blocks,
            content: 'Intro',
            threads: [],
            next_request_id: generateUuidV7(),
          }),
        )
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Multi Upload Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
    })

    const f1 = new File([new Uint8Array([1, 2, 3, 4])], 'first.png', { type: 'image/png' })
    const f2 = new File([new Uint8Array([5, 6, 7, 8])], 'second.png', { type: 'image/png' })
    const inputEl = view.getByTestId('artifact-draft-file-input') as HTMLInputElement
    Object.defineProperty(inputEl, 'files', { value: [f1, f2], configurable: true })
    inputEl.dispatchEvent(new Event('change', { bubbles: true }))

    await waitFor(() => expect(view.getByTestId('upload-queue-clear')).toBeTruthy())
    const states = within(view.getByTestId('upload-queue')).getAllByRole('listitem')
      .map((row) => row.dataset.status)
    const secondSent = outcome === 'saved' || outcome === 'second save failed'
    expect(states).toEqual(secondSent
      ? ['done', outcome === 'saved' ? 'done' : 'insertion_unknown']
      : ['insertion_unknown', 'not_sent'])
    expect(view.queryByTestId('upload-queue-retry')).toBeNull()
    expect(uploadCount).toBe(secondSent ? 2 : 1)
    expect(savePayloads).toHaveLength(uploadCount)
    expect(savePayloads[0]).toMatchObject({
      expected: 0, ops: [{ op: 'insert', at: { after: b1 }, body: { attachment: 'att_' + '1'.repeat(64) } }],
    })
    if (secondSent) {
      const [first] = savePayloads[0]!.ops as [{ id: string }]
      expect(savePayloads[1]).toMatchObject({
        expected: 1, ops: [{ op: 'insert', at: { after: first.id }, body: { attachment: 'att_' + '2'.repeat(64) } }],
      })
    }
  })

  it('retains the edit without sending when IDs are unavailable and can save after recovery', async () => {
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const id = generateUuidV7()
    const next = generateUuidV7()
    const sent: { request: string; ops: unknown[] }[] = []
    const block = (rev: number, text: string) => ({
      id, rev, parent: null, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
      body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
    })
    const fresh = block(2, 'still here')
    const draft = {
      mode: 'full', target, base_publication: 1, base_sha256: 'a'.repeat(64),
      rev: 1, blocks: [block(1, 'before')], content: 'before', threads: [], next_request_id: next,
    }
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      if (!String(input).endsWith('/saves')) return jsonResponse(draft)
      const command = JSON.parse(String(init?.body))
      sent.push(command)
      Object.assign(draft, { rev: 2, blocks: [fresh], content: 'still here', next_request_id: generateUuidV7() })
      return jsonResponse({
        status: 'saved', ...savedCommand(command), rev: 2, blocks: [fresh], merged: [],
        next_request_id: draft.next_request_id,
      })
    }))
    const view = render(html`<${ArtifactDraftEditor}
      artifactId=${ART_ID} artifactTitle="Draft" artifactRevision=${1}
      onClose=${vi.fn()} onNavigate=${vi.fn()}
    />`)
    const input = await view.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'still here' } })
    const save = view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement
    const platform = globalThis.crypto
    vi.stubGlobal('crypto', {})
    fireEvent.click(save)
    await view.findByTestId('artifact-draft-save-error')
    expect(sent).toEqual([])
    expect(input.value).toBe('still here')
    await waitFor(() => expect(save.disabled).toBe(false))
    vi.stubGlobal('crypto', platform)
    fireEvent.click(save)
    await waitFor(() => expect(sent).toHaveLength(1))
    expect(sent[0]?.ops).toMatchObject([{ op: 'update', id }])
    await waitFor(() => expect((view.getByTestId('artifact-draft-publish-btn') as HTMLButtonElement).disabled).toBe(false))
    expect(save.disabled).toBe(true)
    expect(view.queryByTestId('artifact-draft-save-error')).toBeNull()
    expect(sent).toHaveLength(1)
    expect((view.getByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement).value).toBe('still here')
  })

  it.each([
    'wrong request', 'different artifact', 'different generation', 'different base', 'stale rev',
    'no next request', 'same next request', 'no merged list', 'missing change', 'unrelated block',
    'different block rev', 'different saved body', 'wrong block kind', 'duplicate change', 'unrelated merge', 'unrelated conflict merge',
    'conflict with wrong HTTP status', 'duplicate request key',
  ])('keeps the edited text and refuses to clear or expand the batch on %s', async (fault) => {
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const id = generateUuidV7()
    const other = generateUuidV7()
    const block = (id: string, text: string, rev: number) => ({
      id, parent: null, rev, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
      body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
    })
    const draft = {
      target, mode: 'full', base_publication: 1, base_sha256: 'a'.repeat(64), rev: 2,
      blocks: [block(id, 'old', 2), block(other, 'peer', 2)],
      content: 'old\n\npeer', threads: [], next_request_id: generateUuidV7(),
    }
    const saves: { id: string }[][] = []
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      if (!String(input).endsWith('/saves')) return jsonResponse(draft)
      const command = JSON.parse(String(init?.body))
      saves.push(command.ops)
      const changed = block(id, 'my edits', 4)
      const receipt: Record<string, unknown> = {
        status: 'saved', ...savedCommand(command), rev: 4, blocks: [changed],
        merged: [], next_request_id: generateUuidV7(),
      }
      const unrelated = block(other, 'never submitted', 4)
      switch (fault) {
        case 'wrong request': receipt.request = generateUuidV7(); break
        case 'different artifact': receipt.target = { ...target, artifact_id: `artifact-${'a'.repeat(32)}` }; break
        case 'different generation': receipt.target = { ...target, generation: generateUuidV7() }; break
        case 'different base': receipt.expected = 1; break
        case 'stale rev': receipt.rev = 2; receipt.blocks = [{ ...changed, rev: 2 }]; break
        case 'no next request': delete receipt.next_request_id; break
        case 'same next request': receipt.next_request_id = command.request; break
        case 'no merged list': delete receipt.merged; break
        case 'missing change': receipt.blocks = []; break
        case 'unrelated block': receipt.blocks = [unrelated]; break
        case 'different block rev': receipt.blocks = [{ ...changed, rev: 3 }]; break
        case 'different saved body': receipt.blocks = [block(id, 'another edit', 4)]; break
        case 'wrong block kind': receipt.blocks = [{ ...changed, body: { ...changed.body, kind: 'quote' } }]; break
        case 'duplicate change': receipt.blocks = [changed, changed]; break
        case 'unrelated merge': receipt.merged = [other]; break
        case 'unrelated conflict merge':
        case 'conflict with wrong HTTP status':
          return jsonResponse({
            status: 'conflict', current_rev: 4,
            conflicts: [{ block: id, reason: { kind: 'changed_meanwhile' } }],
            merged: fault === 'unrelated conflict merge' ? [unrelated] : [],
          }, fault === 'unrelated conflict merge' ? 409 : 503)
        case 'duplicate request key':
          return new Response(`{"request":"stale",${JSON.stringify(receipt).slice(1)}`, {
            headers: { 'content-type': 'application/json' },
          })
      }
      return jsonResponse(receipt)
    }))
    const view = render(html`<${ArtifactDraftEditor}
      artifactId=${ART_ID} artifactTitle="Draft" artifactRevision=${1}
      onClose=${vi.fn()} onNavigate=${vi.fn()}
    />`)
    const input = await view.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'my edits' } })
    const save = view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement
    fireEvent.click(save)
    await view.findByTestId('artifact-draft-save-error')
    await waitFor(() => expect(save.disabled).toBe(false))
    expect(saves).toMatchObject([[{ id, op: 'update' }]])
    expect(input.value).toBe('my edits')
    expect((view.getByTestId(`draft-block-input-${other}`) as HTMLTextAreaElement).value).toBe('peer')
    expect(view.queryByTestId('edit-conflict')).toBeNull()
  })

  it('preserves keystrokes typed while a save is in flight and advances baseRev on completion', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let serverText = 'initial text'
    let resolveFirstSave: ((res: Response) => void) | null = null
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: currentRev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: serverText }] },
          rev: currentRev,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: serverText,
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          const opBody = ((parsed.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text as string
          serverText = opBody
          currentRev += 1
          const resp = jsonResponse({
            status: 'saved',
            ...savedCommand(parsed),
            rev: currentRev,
            blocks: makeFull().blocks,
            merged: [],
            next_request_id: generateUuidV7(),
          })
          if (savePayloads.length === 1) {
            return new Promise<Response>((resolve) => {
              resolveFirstSave = resolve
            })
          }
          return Promise.resolve(resp)
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="In-Flight Typing Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b1}`)).not.toBeNull()
    })

    const textarea = view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: 'first edit' } })
    view.getByTestId('artifact-draft-save-btn').click()

    await waitFor(() => {
      expect(resolveFirstSave).not.toBeNull()
    })

    // Type additional text while the first save is still in flight
    fireEvent.input(textarea, { target: { value: 'first edit AND MORE TYPED DURING SAVE' } })

    // Complete first save
    resolveFirstSave!(
      jsonResponse({
        status: 'saved',
        ...savedCommand(savePayloads[0]!),
        rev: 1,
        blocks: makeFull().blocks,
        merged: [],
        next_request_id: generateUuidV7(),
      }),
    )

    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 1')
    })

    // Newer text MUST still be in the textarea and save button enabled
    expect((view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement).value).toBe(
      'first edit AND MORE TYPED DURING SAVE',
    )
    expect((view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement).disabled).toBe(false)

    // Saving again must send the newer text with expected=1 (not stale 0!)
    view.getByTestId('artifact-draft-save-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(savePayloads[1]!.expected).toBe(1)
    expect(((savePayloads[1]!.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text).toBe(
      'first edit AND MORE TYPED DURING SAVE',
    )
  })

  it('surfaces remotely deleted dirty blocks with re-insert and discard actions unblocking publish', async () => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let serverBlocks = [
      {
        id: b1,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Keep me' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
      {
        id: b2,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'To be deleted remotely' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
    ]

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(
            jsonResponse({
              mode: 'full',
              target,
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              rev: currentRev,
              blocks: serverBlocks,
              content: 'Keep me\n\nTo be deleted remotely',
              threads: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`since=0`)) {
          currentRev = 1
          serverBlocks = [serverBlocks[0]!]
          return Promise.resolve(
            jsonResponse({
              mode: 'delta',
              target,
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              from_rev: 0,
              rev: 1,
              changed_blocks: [],
              deleted_blocks: [b2],
              block_order: [b1],
              threads: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Orphaned Dirty Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b2}`)).not.toBeNull()
    })

    // User edits b2 locally
    fireEvent.input(view.getByTestId(`draft-block-input-${b2}`), {
      target: { value: 'precious unsaved text on b2' },
    })

    // Remote SSE delta deletes b2
    emitTestObserverFrame({
      id: 'evt-del-1',
      event: 'dashboard_observation_changed',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] },
      raw: '{}',
    })

    await waitFor(() => {
      expect(view.queryByTestId('orphaned-dirty-blocks')).not.toBeNull()
      expect(view.getByTestId(`orphaned-dirty-text-${b2}`).textContent).toBe('precious unsaved text on b2')
    })
    expect((view.getByTestId('artifact-draft-publish-btn') as HTMLButtonElement).disabled).toBe(true)

    // Discarding the orphaned dirty edit clears dirty state and unblocks publish
    view.getByTestId(`orphaned-discard-btn-${b2}`).click()
    await waitFor(() => {
      expect(view.queryByTestId('orphaned-dirty-blocks')).toBeNull()
      expect((view.getByTestId('artifact-draft-publish-btn') as HTMLButtonElement).disabled).toBe(false)
    })
  })

  it('preserves manual textarea edits typed while the overlap conflict panel is open', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let saveAttempt = 0
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = (rev: number, text: string) => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
          rev,
          edited_by: 'keeper-a',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: text,
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull(0, 'base')))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          saveAttempt += 1
          if (saveAttempt === 1) {
            return Promise.resolve(
              jsonResponse(
                {
                  status: 'conflict',
                  current_rev: 1,
                  conflicts: [
                    {
                      block: b1,
                      reason: {
                        kind: 'overlap',
                        hunks: [{ kind: 'changed', base: ['base'], ours: ['ours'], theirs: ['theirs'] }],
                      },
                    },
                  ],
                  merged: [],
                },
                409,
              ),
            )
          }
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: 2,
              blocks: makeFull(2, 'custom manual merge in textarea').blocks,
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(
            jsonResponse(makeFull(saveAttempt >= 2 ? 2 : 1, saveAttempt >= 2 ? 'custom manual merge in textarea' : 'theirs')),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Conflict Manual Edit Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b1}`)).not.toBeNull()
    })

    const textarea = view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: 'ours' } })
    view.getByTestId('artifact-draft-save-btn').click()

    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).not.toBeNull()
    })

    // User manually refines the textarea while the conflict panel is open
    fireEvent.input(textarea, { target: { value: 'custom manual merge in textarea' } })
    await waitFor(() => {
      expect(view.queryByTestId(`conflict-manual-edit-notice-${b1}`)).not.toBeNull()
    })

    view.getByTestId('conflict-resolve-retry-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(((savePayloads[1]!.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text).toBe(
      'custom manual merge in textarea',
    )
  })

  it.each([false, true])('preserves typing and advances its base across moves (reopen %s)', async (reopen) => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let serverBlocks = [
      {
        id: b1,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'First block' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
      {
        id: b2,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Second block' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
    ]
    let resolveMove: ((res: Response) => void) | null = null
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: currentRev,
      blocks: serverBlocks,
      content: serverBlocks.map((b) => b.body.text[0]!.text).join('\n\n'),
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          const firstOp = (parsed.ops as Record<string, unknown>[])[0]!
          currentRev += 1
          if (firstOp.op === 'move') {
            serverBlocks = [...serverBlocks].reverse().map(block =>
              block.id === firstOp.id ? { ...block, rev: currentRev } : block)
            const resp = jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: currentRev,
              blocks: serverBlocks.filter(block => block.id === firstOp.id),
              merged: [],
              next_request_id: generateUuidV7(),
            })
            if (savePayloads.length === 1) {
              return new Promise<Response>((resolve) => {
                resolveMove = resolve
              })
            }
            return Promise.resolve(resp)
          }
          const update = firstOp.body as { text: string }
          serverBlocks = serverBlocks.map(block =>
            block.id === firstOp.id ? { ...block, rev: currentRev, body: { kind: 'paragraph', text: [{ kind: 'text', text: update.text }] } } : block)
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: currentRev,
              blocks: serverBlocks.filter(block => block.id === firstOp.id),
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const open = () => render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Move Dirty Preservation Draft"
        artifactRevision=${1}
        initialDirtyBlocks=${reopen ? unsavedArtifactEdits().get(ART_ID) : undefined}
        onDirtyBlocksChange=${reopen ? (blocks: DraftDirtyBlockMap, id: string) => keepArtifactEdits(id, blocks) : undefined}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)
    let view = open()

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b2}`)).not.toBeNull()
    })

    // 1. Edit b2 before moving it up
    const inputB2 = view.getByTestId(`draft-block-input-${b2}`) as HTMLTextAreaElement
    fireEvent.input(inputB2, { target: { value: 'edited before move' } })

    // 2. Click Move Up on b2 (held in flight via deferred promise)
    const blockB2El = view.getByTestId(`draft-block-${b2}`)
    const moveUpBtn = blockB2El.querySelector('button[aria-label="위로 이동"]') as HTMLButtonElement
    moveUpBtn.click()

    await waitFor(() => {
      expect(resolveMove).not.toBeNull()
    })

    // 3. Keep typing into b2 while Move is still in flight
    fireEvent.input(inputB2, { target: { value: 'edited before move + typed during move' } })

    if (reopen) {
      view.unmount()
      view = open()
      await view.findByTestId(`draft-block-input-${b2}`)
    }
    // 4. Resolve Move save
    resolveMove!(
      jsonResponse({
        status: 'saved',
        ...savedCommand(savePayloads[0]!),
        rev: 1,
        blocks: [serverBlocks[0]!],
        merged: [],
        next_request_id: generateUuidV7(),
      }),
    )

    await waitFor(() => {
      expect((view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement).disabled).toBe(false)
      expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 1')
      if (reopen) expect(unsavedArtifactEdits().get(ART_ID)?.[b2]?.baseRev).toBe(1)
    })

    // Dirty body text MUST survive Move intact (never wiped to server text!)
    expect((view.getByTestId(`draft-block-input-${b2}`) as HTMLTextAreaElement).value).toBe(
      'edited before move + typed during move',
    )
    expect((view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement).disabled).toBe(false)

    // 5. Move b2 back down with pre-move dirty text (no typing during second move)
    const moveDownBtn = view
      .getByTestId(`draft-block-${b2}`)
      .querySelector('button[aria-label="아래로 이동"]') as HTMLButtonElement
    moveDownBtn.click()

    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 2')
    })
    expect((view.getByTestId(`draft-block-input-${b2}`) as HTMLTextAreaElement).value).toBe(
      'edited before move + typed during move',
    )

    // 6. Clicking Save persists the dirty text with expected=2 (advanced cleanly across moves)
    view.getByTestId('artifact-draft-save-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(3)
    })
    expect(savePayloads[2]!.expected).toBe(2)
    expect(((savePayloads[2]!.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text).toBe(
      'edited before move + typed during move',
    )
    if (reopen) await waitFor(() => expect(unsavedArtifactEdits().has(ART_ID)).toBe(false))
  })

  it('P1-A: keeps pre-peer baseRev when server returns Saved with merged=[b1] and user typed further during save', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let serverText = 'line one\nline two'
    let resolveFirstSave: ((res: Response) => void) | null = null
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: currentRev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'code', language: 'txt', text: serverText },
          rev: currentRev,
          edited_by: 'peer',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: `\`\`\`txt\n${serverText}\n\`\`\``,
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          if (savePayloads.length === 1) {
            currentRev = 3
            serverText = 'MINE one\nTHEIRS two'
            return new Promise<Response>((resolve) => {
              resolveFirstSave = resolve
            })
          }
          currentRev = 4
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: currentRev,
              blocks: makeFull().blocks,
              merged: [b1],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Merged Save In-Flight Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b1}`)).not.toBeNull()
    })

    const textarea = view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: '```txt\nMINE one\nline two\n```' } })
    view.getByTestId('artifact-draft-save-btn').click()

    await waitFor(() => {
      expect(resolveFirstSave).not.toBeNull()
    })

    // Type further while first save (which peer-merged on server) is in flight
    fireEvent.input(textarea, { target: { value: '```txt\nMINE one more\nline two\n```' } })

    resolveFirstSave!(
      jsonResponse({
        status: 'saved',
        ...savedCommand(savePayloads[0]!),
        rev: 3,
        blocks: makeFull().blocks,
        merged: [b1],
        next_request_id: generateUuidV7(),
      }),
    )

    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 3')
      expect(view.queryByTestId(`remote-edit-banner-${b1}`)).not.toBeNull()
    })

    // Second save MUST keep expected=0 (pre-peer baseRev, NOT 3!) so server runs diff3
    view.getByTestId('artifact-draft-save-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(savePayloads[1]!.expected).toBe(0)
    expect(((savePayloads[1]!.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text).toBe(
      'MINE one more\nline two',
    )
  })

  it('P1-B: excludes in-flight-edited auto-merged block from conflict current_rev resend and keeps its original baseRev', async () => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let resolveFirstSave: ((res: Response) => void) | null = null
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = (rev: number) => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'code', language: 'txt', text: rev === 0 ? 'line one\nline two'
            : rev < 4 ? 'line one\nTHEIRS two' : 'MINE one more\nTHEIRS two' },
          rev: rev === 3 ? 2 : rev,
          edited_by: 'peer',
          edited_at: '2026-12-01T10:00:00Z',
        },
        {
          id: b2,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: rev === 0 ? 'base' : rev < 3 ? 'theirs' : 'ours' }] },
          rev: Math.min(rev, 3),
          edited_by: 'peer',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: 'doc',
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull(0)))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          if (savePayloads.length === 1) {
            currentRev = 2
            return new Promise<Response>((resolve) => {
              resolveFirstSave = resolve
            })
          }
          currentRev += 1
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: currentRev,
              blocks: makeFull(currentRev).blocks.filter(block =>
                (parsed.ops as { id: string }[]).some(op => op.id === block.id)),
              merged: currentRev === 4 ? [b1] : [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull(currentRev)))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Conflict Merged In-Flight Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b1}`)).not.toBeNull()
      expect(view.queryByTestId(`draft-block-input-${b2}`)).not.toBeNull()
    })

    const inputB1 = view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement
    const inputB2 = view.getByTestId(`draft-block-input-${b2}`) as HTMLTextAreaElement
    fireEvent.input(inputB1, { target: { value: '```txt\nMINE one\nline two\n```' } })
    fireEvent.input(inputB2, { target: { value: 'ours' } })
    view.getByTestId('artifact-draft-save-btn').click()

    await waitFor(() => {
      expect(resolveFirstSave).not.toBeNull()
    })

    // User types further into b1 while save is in flight
    fireEvent.input(inputB1, { target: { value: '```txt\nMINE one more\nline two\n```' } })

    resolveFirstSave!(
      jsonResponse(
        {
          status: 'conflict',
          current_rev: 2,
          conflicts: [
            {
              block: b2,
              reason: {
                kind: 'overlap',
                hunks: [{ kind: 'changed', base: ['base'], ours: ['ours'], theirs: ['theirs'] }],
              },
            },
          ],
          merged: [
            {
              id: b1,
              parent: null,
              body: { kind: 'code', language: 'txt', text: 'MINE one\nTHEIRS two' },
              rev: 2,
              edited_by: 'peer',
              edited_at: '2026-12-01T10:00:00Z',
            },
          ],
        },
        409,
      ),
    )

    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).not.toBeNull()
      expect(view.queryByTestId(`remote-edit-banner-${b1}`)).not.toBeNull()
    })

    // Conflict resend MUST send ONLY b2 at expected=2 — NEVER overwrite b1 at expected=2!
    view.getByTestId('conflict-resolve-retry-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(savePayloads[1]!.expected).toBe(2)
    const retryOps = savePayloads[1]!.ops as Record<string, unknown>[]
    expect(retryOps.map((o) => o.id)).toEqual([b2])

    // b1 remains dirty with its pre-peer text and expected=0 on next normal save
    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).toBeNull()
    })
    expect((view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement).value).toBe(
      '```txt\nMINE one more\nline two\n```',
    )
    view.getByTestId('artifact-draft-save-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(3)
    })
    expect(savePayloads[2]!.expected).toBe(0)
    expect((savePayloads[2]!.ops as Record<string, unknown>[]).map((o) => o.id)).toEqual([b1])
  })

  it('P1-C: detects keystrokes typed during a conflicting save as manual edits and preserves them on resend', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let resolveFirstSave: ((res: Response) => void) | null = null
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = (rev: number, text: string) => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
          rev,
          edited_by: 'peer',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: text,
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull(0, 'base')))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          if (savePayloads.length === 1) {
            return new Promise<Response>((resolve) => {
              resolveFirstSave = resolve
            })
          }
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: 3,
              blocks: makeFull(3, 'ours AND TYPED DURING SAVE').blocks,
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(
            jsonResponse(
              makeFull(
                savePayloads.length >= 2 ? 3 : 2,
                savePayloads.length >= 2 ? 'ours AND TYPED DURING SAVE' : 'theirs',
              ),
            ),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Conflict In-Flight Typing Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b1}`)).not.toBeNull()
    })

    const textarea = view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: 'ours' } })
    view.getByTestId('artifact-draft-save-btn').click()

    await waitFor(() => {
      expect(resolveFirstSave).not.toBeNull()
    })

    // Type additional text BEFORE the overlap conflict response arrives
    fireEvent.input(textarea, { target: { value: 'ours AND TYPED DURING SAVE' } })

    resolveFirstSave!(
      jsonResponse(
        {
          status: 'conflict',
          current_rev: 2,
          conflicts: [
            {
              block: b1,
              reason: {
                kind: 'overlap',
                hunks: [{ kind: 'changed', base: ['base'], ours: ['ours'], theirs: ['theirs'] }],
              },
            },
          ],
          merged: [],
        },
        409,
      ),
    )

    // Manual-edit notice MUST appear immediately on conflict arrival
    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).not.toBeNull()
      expect(view.queryByTestId(`conflict-manual-edit-notice-${b1}`)).not.toBeNull()
    })

    // Resending sends the in-flight typed text, NOT stale 'ours'
    view.getByTestId('conflict-resolve-retry-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(savePayloads[1]!.expected).toBe(2)
    expect(((savePayloads[1]!.ops as Record<string, unknown>[])[0]!.body as Record<string, unknown>).text).toBe(
      'ours AND TYPED DURING SAVE',
    )
  })

  it('P1-D: Move changed_meanwhile retries only Move without overwriting peer edits and keeps dirty baseRev for diff3', async () => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 1
    let serverBlocks = [
      {
        id: b1,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'First' }] },
        rev: 1,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
      {
        id: b2,
        parent: null,
        body: { kind: 'code', language: 'txt', text: 'line one\nline two' },
        rev: 1,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
    ]
    const savePayloads: Record<string, unknown>[] = []

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: currentRev,
      blocks: serverBlocks,
      content: 'doc',
      threads: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          if (savePayloads.length === 1) {
            // Peer edited b2 at rev 2 -> Move at expected=1 conflicts with changed_meanwhile
            currentRev = 2
            serverBlocks = [
              serverBlocks[0]!,
              { ...serverBlocks[1]!, body: { kind: 'code', language: 'txt', text: 'line one\nTHEIRS two' }, rev: 2 },
            ]
            return Promise.resolve(
              jsonResponse(
                {
                  status: 'conflict',
                  current_rev: 2,
                  conflicts: [{ block: b2, reason: { kind: 'changed_meanwhile' } }],
                  merged: [],
                },
                409,
              ),
            )
          }
          currentRev += 1
          serverBlocks = serverBlocks.map(block => block.id === b2 ? { ...block, rev: currentRev } : block)
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: currentRev,
              blocks: serverBlocks.filter(block => block.id === b2),
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Move Conflict Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b2}`)).not.toBeNull()
    })

    // 1. Edit b2 locally (baseRev = 1)
    fireEvent.input(view.getByTestId(`draft-block-input-${b2}`), {
      target: { value: '```txt\nMINE one\nline two\n```' },
    })

    // 2. Click Move Up on b2 -> server returns changed_meanwhile (current_rev = 2)
    const moveUpBtn = view
      .getByTestId(`draft-block-${b2}`)
      .querySelector('button[aria-label="위로 이동"]') as HTMLButtonElement
    moveUpBtn.click()

    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).not.toBeNull()
    })

    // 3. Click retry in conflict panel -> MUST retry ONLY Move at expected=2 (ZERO update op!)
    view.getByTestId('conflict-resolve-retry-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(2)
    })
    expect(savePayloads[1]!.expected).toBe(2)
    const retryOps = savePayloads[1]!.ops as Record<string, unknown>[]
    expect(retryOps.length).toBe(1)
    expect(retryOps[0]!.op).toBe('move')
    expect(retryOps[0]!.id).toBe(b2)

    // 4. Dirty body text survives at original baseRev=1 -> normal Save sends expected=1 for diff3!
    await waitFor(() => {
      expect(view.queryByTestId('edit-conflict')).toBeNull()
    })
    expect((view.getByTestId(`draft-block-input-${b2}`) as HTMLTextAreaElement).value).toBe(
      '```txt\nMINE one\nline two\n```',
    )
    view.getByTestId('artifact-draft-save-btn').click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(3)
    })
    expect(savePayloads[2]!.expected).toBe(1)
    expect((savePayloads[2]!.ops as Record<string, unknown>[])[0]!.op).toBe('update')
  })

  it('P3: preserves original code block kind when re-inserting a remotely deleted dirty block', async () => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let currentRev = 0
    let serverBlocks = [
      {
        id: b1,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Keep' }] },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
      {
        id: b2,
        parent: null,
        body: { kind: 'code', language: 'ocaml', text: 'let x = 1' },
        rev: 0,
        edited_by: 'operator',
        edited_at: '2026-12-01T10:00:00Z',
      },
    ]
    const savePayloads: Record<string, unknown>[] = []

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(
            jsonResponse({
              mode: 'full',
              target,
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              rev: currentRev,
              blocks: serverBlocks,
              content: 'doc',
              threads: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes('since=0')) {
          currentRev = 1
          serverBlocks = [serverBlocks[0]!]
          return Promise.resolve(
            jsonResponse({
              mode: 'delta',
              target,
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              from_rev: 0,
              rev: 1,
              changed_blocks: [],
              deleted_blocks: [b2],
              block_order: [b1],
              threads: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          savePayloads.push(parsed)
          currentRev = 2
          const [insert] = parsed.ops as [{ id: string; body: { kind: string; language: string; text: string } }]
          const added = { id: insert.id, parent: null, body: insert.body, rev: currentRev,
            edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z' }
          serverBlocks.push(added)
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(parsed),
              rev: 2,
              blocks: [added],
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(
            jsonResponse({
              mode: 'full',
              target,
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              rev: currentRev,
              blocks: serverBlocks,
              content: 'doc',
              threads: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Orphaned Code Kind Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${b2}`)).not.toBeNull()
    })

    fireEvent.input(view.getByTestId(`draft-block-input-${b2}`), {
      target: { value: '```ocaml\nlet x = 42\n```' },
    })

    emitTestObserverFrame({
      id: 'evt-del-code',
      event: 'dashboard_observation_changed',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] },
      raw: '{}',
    })

    await waitFor(() => {
      expect(view.queryByTestId(`orphaned-reinsert-btn-${b2}`)).not.toBeNull()
    })
    const orphanedPre = view.getByTestId(`orphaned-dirty-text-${b2}`)
    expect(orphanedPre.tabIndex).toBe(0)
    expect(orphanedPre.getAttribute('aria-label')).toBe('원격 삭제된 미저장 본문')

    view.getByTestId(`orphaned-reinsert-btn-${b2}`).click()
    await waitFor(() => {
      expect(savePayloads.length).toBe(1)
    })
    const insertOp = (savePayloads[0]!.ops as Record<string, unknown>[])[0]!
    expect(insertOp.op).toBe('insert')
    expect(insertOp.body).toEqual({ kind: 'code', language: 'ocaml', text: 'let x = 42' })
  })

  it('preserves new comment form fields on 409 discussion error and preserves in-flight typing on success', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let discussCalls = 0
    let resolveSecondDiscuss: (() => void) | null = null

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 0,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Original paragraph text' }] },
          rev: 0,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: 'Original paragraph text',
      threads: [],
      next_request_id: generateUuidV7(),
      mention_deliveries: [],
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/discussion`)) {
          discussCalls += 1
          if (discussCalls === 1) {
            return Promise.resolve(
              jsonResponse({ error: 'draft_anchor_unavailable', message: 'anchor quote not found' }, 409),
            )
          }
          if (discussCalls === 3) return Promise.resolve(jsonResponse(makeFull()))
          const saved = recordedDiscussion(makeFull(), init)
          if (discussCalls === 2) {
            return new Promise<Response>((resolve) => {
              resolveSecondDiscuss = () => resolve(jsonResponse(saved))
            })
          }
          return Promise.resolve(jsonResponse(saved))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Comment Failure Preservation Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`block-comment-btn-${b1}`)).not.toBeNull()
    })

    fireEvent.click(view.getByTestId(`block-comment-btn-${b1}`))
    await waitFor(() => {
      expect(view.queryByTestId('new-comment-form')).not.toBeNull()
    })

    fireEvent.input(view.getByTestId('new-comment-quote'), { target: { value: 'missing quote' } })
    fireEvent.input(view.getByTestId('new-comment-body'), { target: { value: 'Check this carefully' } })
    fireEvent.input(view.getByTestId('new-comment-proposal'), { target: { value: 'Proposed replacement' } })

    // 1. Server rejects with 409 draft_anchor_unavailable -> form stays open and all fields intact
    fireEvent.click(view.getByTestId('new-comment-submit'))
    await waitFor(() => {
      expect(discussCalls).toBe(1)
      expect((view.getByTestId('new-comment-submit') as HTMLButtonElement).disabled).toBe(false)
    })
    expect(view.queryByTestId('new-comment-form')).not.toBeNull()
    expect((view.getByTestId('new-comment-quote') as HTMLInputElement).value).toBe('missing quote')
    expect((view.getByTestId('new-comment-body') as HTMLTextAreaElement).value).toBe('Check this carefully')
    expect((view.getByTestId('new-comment-proposal') as HTMLInputElement).value).toBe('Proposed replacement')

    // 2. Fix quote and submit, then keep typing while request is in flight -> success must NOT wipe newer input
    fireEvent.input(view.getByTestId('new-comment-quote'), { target: { value: 'Original paragraph' } })
    fireEvent.click(view.getByTestId('new-comment-submit'))
    await waitFor(() => {
      expect(resolveSecondDiscuss).not.toBeNull()
    })
    fireEvent.input(view.getByTestId('new-comment-body'), {
      target: { value: 'Check this carefully + typed during flight' },
    })
    resolveSecondDiscuss!()
    await waitFor(() => {
      expect((view.getByTestId('new-comment-submit') as HTMLButtonElement).disabled).toBe(false)
    })
    expect(view.queryByTestId('new-comment-form')).not.toBeNull()
    expect((view.getByTestId('new-comment-body') as HTMLTextAreaElement).value).toBe(
      'Check this carefully + typed during flight',
    )

    // The current document alone does not acknowledge a command.
    fireEvent.click(view.getByTestId('new-comment-submit'))
    await waitFor(() => {
      expect(discussCalls).toBe(3)
      expect((view.getByTestId('new-comment-submit') as HTMLButtonElement).disabled).toBe(false)
    })
    expect((view.getByTestId('new-comment-body') as HTMLTextAreaElement).value).toBe(
      'Check this carefully + typed during flight',
    )
    fireEvent.click(view.getByTestId('new-comment-submit'))
    await waitFor(() => {
      expect(view.queryByTestId('new-comment-form')).toBeNull()
    })
  })

  it('preserves reply input on 409 discussion error and preserves in-flight reply typing on success', async () => {
    const b1 = generateUuidV7()
    const t1 = generateUuidV7()
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    let discussCalls = 0
    let resolveSecondDiscuss: (() => void) | null = null

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 0,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Alpha block' }] },
          rev: 0,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:00:00Z',
        },
      ],
      content: 'Alpha block',
      threads: [
        {
          id: t1,
          anchor: { block: b1, quote: 'Alpha', prefix: '', suffix: ' block' },
          anchor_state: { state: 'anchored', start: 0, stop: 5 },
          author: 'operator',
          created_at: '2026-12-01T10:00:00Z',
          body: [{ kind: 'text', text: 'Initial thread' }],
          body_text: 'Initial thread',
          mentions: [],
          proposal: null,
          proposal_status: 'none',
          applied_revision: null,
          status: 'open',
          replies: [],
          answers: [],
        },
      ],
      next_request_id: generateUuidV7(),
      mention_deliveries: [],
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/discussion`)) {
          discussCalls += 1
          if (discussCalls === 1) {
            return Promise.resolve(
              jsonResponse({ error: 'draft_generation_changed', message: 'generation changed' }, 409),
            )
          }
          if (discussCalls === 3) {
            const unrelated = recordedDiscussion(makeFull(), init)
            unrelated.event.request.id = generateUuidV7()
            return Promise.resolve(jsonResponse(unrelated))
          }
          const saved = recordedDiscussion(makeFull(), init)
          if (discussCalls === 2) {
            return new Promise<Response>((resolve) => {
              resolveSecondDiscuss = () => resolve(jsonResponse(saved))
            })
          }
          return Promise.resolve(jsonResponse(saved))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Reply Failure Preservation Draft"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect(view.queryByTestId(`thread-reply-input-${t1}`)).not.toBeNull()
    })

    const replyInput = view.getByTestId(`thread-reply-input-${t1}`) as HTMLInputElement
    const replySubmit = view.getByTestId(`thread-reply-submit-${t1}`) as HTMLButtonElement

    // 1. Server returns 409 -> reply text must NOT be cleared
    fireEvent.input(replyInput, { target: { value: 'Important reply text' } })
    fireEvent.click(replySubmit)
    await waitFor(() => {
      expect(discussCalls).toBe(1)
      expect(replySubmit.disabled).toBe(false)
    })
    expect((view.getByTestId(`thread-reply-input-${t1}`) as HTMLInputElement).value).toBe('Important reply text')

    // 2. Retry reply and type further while request is in flight -> success must NOT wipe newer input
    fireEvent.click(replySubmit)
    await waitFor(() => {
      expect(resolveSecondDiscuss).not.toBeNull()
    })
    fireEvent.input(replyInput, { target: { value: 'Important reply text + typed during flight' } })
    resolveSecondDiscuss!()
    await waitFor(() => {
      expect(replySubmit.disabled).toBe(false)
    })
    expect((view.getByTestId(`thread-reply-input-${t1}`) as HTMLInputElement).value).toBe(
      'Important reply text + typed during flight',
    )

    // A reply to the same thread with another request ID cannot clear this input.
    fireEvent.click(replySubmit)
    await waitFor(() => {
      expect(discussCalls).toBe(3)
      expect(replySubmit.disabled).toBe(false)
    })
    expect(replyInput.value).toBe('Important reply text + typed during flight')
    fireEvent.click(replySubmit)
    await waitFor(() => {
      expect((view.getByTestId(`thread-reply-input-${t1}`) as HTMLInputElement).value).toBe('')
    })
  })

  it('exports drafts across DOCX/XLSX/HWPX/PDF, renders exported receipts bar with download, and surfaces no_table / unsupported_hwpx_export / image_missing guidance', async () => {
    const gen = generateUuidV7()
    const b1 = generateUuidV7()
    const expAttId = `att_${'b'.repeat(64)}`
    const exportPayloads: Array<Record<string, unknown>> = []
    let downloadedUrl: string | null = null
    const downloads: string[] = []
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      downloads.push(this.download)
    })

    const initialDraft = {
      mode: 'full',
      target: { artifact_id: ART_ID, generation: gen },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 4,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Export test document' }] },
          rev: 4,
          edited_by: 'operator',
          edited_at: '2026-12-02T00:00:00Z',
        },
      ],
      content: 'Export test document',
      threads: [],
      exports: [],
      next_request_id: generateUuidV7(),
    }

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(initialDraft))
        }
        if (method === 'POST' && url.endsWith(`/api/v1/artifact-drafts/${ART_ID}/exports`)) {
          const body = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          exportPayloads.push(body)
          if (body.format === 'docx') {
            const receipt = {
              format: 'docx',
              attachment: expAttId,
              draft_revision: 4,
              actor: 'operator',
              at: '2026-12-02T02:00:00Z',
            }
            return Promise.resolve(
              jsonResponse(
                {
                  status: 'exported', target: initialDraft.target, export_id: body.export_id,
                  format: 'docx',
                  draft_revision: 4,
                  attachment: {
                    id: expAttId,
                    attachment_id: expAttId,
                    sha256: 'b'.repeat(64),
                    url: `/api/v1/attachments/${expAttId}`,
                    mime_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
                    kind: 'document',
                    bytes: 2048, width: null, height: null, origin: 'tool_capture',
                    created_at_unix: 1733101560, retention: 'durable',
                    filename: 'old-upload.bin',
                  },
                  export: receipt,
                  exports: [receipt],
                },
                201,
              ),
            )
          }
          if (body.format === 'xlsx') {
            return Promise.resolve(
              jsonResponse({ code: 'no_table', error: 'XLSX 내보내기에는 표 블록이 1개 이상 필요합니다.' }, 422),
            )
          }
          if (body.format === 'hwpx') {
            return Promise.resolve(
              jsonResponse({ code: 'unsupported_hwpx_export', error: 'HWPX 표 병합 블록은 현재 내보내기를 지원하지 않습니다.' }, 422),
            )
          }
          if (body.format === 'pdf') {
            return Promise.resolve(
              jsonResponse(
                {
                  code: 'image_missing',
                  error: '문서 변환기 이미지가 설치되지 않았습니다.',
                  setup_command: 'masc document-renderer-setup',
                },
                503,
              ),
            )
          }
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          // Newer text, read just before the append, arrives after the receipt.
          return Promise.resolve(jsonResponse({ ...initialDraft, rev: 5, exports: [] }))
        }
        if (method === 'GET' && url.includes(`/api/v1/attachments/${expAttId}`)) {
          downloadedUrl = url
          return Promise.resolve(
            new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
              status: 200,
              headers: { 'Content-Type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' },
            }),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:exported-docx'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Exportable Report"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    const exportTrigger = await view.findByTestId('artifact-draft-export-trigger')

    // 1. Export DOCX -> receipt appears and download triggers authenticated fetch
    fireEvent.click(exportTrigger)
    fireEvent.click(await view.findByTestId('draft-export-docx'))

    const receiptsBar = await view.findByTestId('draft-exports-bar')
    expect(receiptsBar.textContent).toContain('DOCX')
    expect(receiptsBar.textContent).toContain('r4')
    expect(exportPayloads[0]).toEqual({
      export_id: expect.any(String),
      target: { artifact_id: ART_ID, generation: gen },
      format: 'docx',
      draft_revision: 4,
    })

    emitTestObserverFrame({
      id: 'before-export', event: 'dashboard_observation_changed',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] }, raw: '',
    })
    await waitFor(() => expect(view.getByTestId('artifact-draft-rev').textContent).toContain('draft rev 5'))
    fireEvent.click(view.getByTestId('draft-export-download-docx-0'))
    await waitFor(() => {
      expect(downloadedUrl).toContain(`/api/v1/attachments/${expAttId}?download=1`)
      expect(downloads).toEqual(['Exportable Report-r4.docx'])
    })

    // 2. Export XLSX with no_table -> inline guidance shown
    fireEvent.click(exportTrigger)
    fireEvent.click(await view.findByTestId('draft-export-xlsx'))
    await waitFor(() => {
      const notice = view.getByTestId('artifact-draft-export-notice')
      expect(notice.getAttribute('data-export-error-kind')).toBe('no_table')
      expect(notice.textContent).toContain('표 블록이 1개 이상')
    })

    // 3. Export HWPX with unsupported_hwpx_export -> server reason shown
    fireEvent.click(exportTrigger)
    fireEvent.click(await view.findByTestId('draft-export-hwpx'))
    await waitFor(() => {
      const notice = view.getByTestId('artifact-draft-export-notice')
      expect(notice.getAttribute('data-export-error-kind')).toBe('unsupported_hwpx_export')
      expect(notice.textContent).toContain('HWPX 표 병합 블록')
    })

    // 4. Export PDF with image_missing -> setup command shown
    fireEvent.click(exportTrigger)
    fireEvent.click(await view.findByTestId('draft-export-pdf'))
    await waitFor(() => {
      const notice = view.getByTestId('artifact-draft-export-notice')
      expect(notice.getAttribute('data-export-error-kind')).toBe('image_missing')
      expect(view.getByTestId('draft-export-setup-command').textContent).toBe('masc document-renderer-setup')
      expect(notice.getAttribute('role')).toBeNull()
      const liveText = notice.querySelector<HTMLElement>('[role="status"], [role="alert"]')
      expect(liveText).not.toBeNull()
      expect(liveText!.contains(view.getByTestId('draft-export-copy-setup-cmd'))).toBe(false)
      expect(liveText!.contains(view.getByRole('button', { name: '내보내기 안내 닫기' }))).toBe(false)
    })
  })

  it('consumes initialDraft strictly once and preserves live rev/exports when artifactRevision advances after Publish', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const expAttId = `att_${'d'.repeat(64)}`
    const target = { artifact_id: ART_ID, generation: gen }
    const seedDraft = {
      mode: 'full' as const,
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 0,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph' as const, text: [{ kind: 'text' as const, text: 'Initial imported text' }] },
          rev: 0,
          edited_by: 'operator',
          edited_at: '2026-12-02T01:00:00Z',
        },
      ],
      content: 'Initial imported text',
      threads: [],
      exports: [],
      next_request_id: generateUuidV7(),
    }

    let serverRev = 0
    let serverBasePub = 1
    let serverText = 'Initial imported text'
    const serverExports: Array<Record<string, unknown>> = []
    const exportRevsSent: number[] = []
    const openCalls: number[] = []

    const makeServerFull = () => ({
      mode: 'full',
      target,
      base_publication: serverBasePub,
      base_sha256: serverBasePub > 1 ? 'b'.repeat(64) : 'a'.repeat(64),
      rev: serverRev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: serverText }] },
          rev: serverRev,
          edited_by: 'operator',
          edited_at: '2026-12-02T01:05:00Z',
        },
      ],
      content: serverText,
      threads: [],
      exports: serverExports,
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          openCalls.push(serverRev)
          return Promise.resolve(jsonResponse(makeServerFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          serverRev += 1
          serverText = 'Saved updated text'
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              ...savedCommand(JSON.parse(String(init?.body))),
              rev: serverRev,
              blocks: makeServerFull().blocks,
              merged: [],
              next_request_id: generateUuidV7(),
            }),
          )
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/exports`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          const reqRev = Number(parsed.draft_revision)
          exportRevsSent.push(reqRev)
          const rec = {
            format: 'docx',
            attachment: expAttId,
            draft_revision: reqRev,
            actor: 'operator',
            at: '2026-12-02T01:06:00Z',
          }
          serverExports.push(rec)
          return Promise.resolve(
            jsonResponse(
              {
                status: 'exported', target, export_id: parsed.export_id,
                format: 'docx',
                draft_revision: reqRev,
                attachment: {
                  id: expAttId,
                  attachment_id: expAttId,
                  sha256: 'd'.repeat(64),
                  url: `/api/v1/attachments/${expAttId}`,
                  mime_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
                  kind: 'document',
                  bytes: 1024,
                  width: null,
                  height: null,
                  filename: 'Imported.docx',
                  origin: 'tool_capture',
                  created_at_unix: 1733101560,
                  retention: 'durable',
                },
                export: rec,
                exports: [...serverExports],
              },
              201,
            ),
          )
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/publications`)) {
          serverBasePub = 2
          return Promise.resolve(
            jsonResponse(
              {
                status: 'published', draft_revision: 1,
                artifact: { id: ART_ID, revision: 2, format: 'markdown', body: { _blob: { sha256: 'b'.repeat(64) } } },
                already_current: false,
                base_publication: 2,
                base_sha256: 'b'.repeat(64),
                rev: serverRev,
                target,
                next_request_id: generateUuidV7(),
              },
              201,
            ),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeServerFull()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const onConsumed = vi.fn()
    const onPublished = vi.fn()

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Imported Spec"
        artifactRevision=${1}
        initialDraft=${seedDraft}
        onInitialDraftConsumed=${onConsumed}
        onPublished=${onPublished}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    await waitFor(() => {
      expect((view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement).value).toBe('Initial imported text')
      expect(onConsumed).toHaveBeenCalledTimes(1)
      expect(onConsumed).toHaveBeenCalledWith(ART_ID)
    })
    expect(openCalls).toEqual([])

    // Edit & save -> rev advances 0 -> 1
    fireEvent.input(view.getByTestId(`draft-block-input-${b1}`), { target: { value: 'Saved updated text' } })
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(serverRev).toBe(1)
      expect(view.getByTestId('artifact-draft-rev').textContent).toBe('draft rev 1')
    })

    // Export DOCX at rev=1 -> receipt rendered
    fireEvent.click(view.getByTestId('artifact-draft-export-trigger'))
    fireEvent.click(await view.findByTestId('draft-export-docx'))
    await waitFor(() => {
      expect(view.getByTestId('draft-exports-bar').textContent).toContain('r1')
    })

    // Publish -> parent advances artifactRevision 1 -> 2 (even if stale initialDraft prop is still passed!)
    fireEvent.click(view.getByTestId('artifact-draft-publish-btn'))
    await waitFor(() => {
      expect(onPublished).toHaveBeenCalledWith(2)
    })

    view.rerender(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Imported Spec"
        artifactRevision=${2}
        initialDraft=${seedDraft}
        onInitialDraftConsumed=${onConsumed}
        onPublished=${onPublished}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    // Live state must NOT revert to stale rev=0 seed!
    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toBe('draft rev 1')
      expect((view.getByTestId(`draft-block-input-${b1}`) as HTMLTextAreaElement).value).toBe('Saved updated text')
      expect(view.getByTestId('draft-exports-bar').textContent).toContain('r1')
    })

    // A subsequent export must send draft_revision=1, never stale 0.
    fireEvent.click(view.getByTestId('artifact-draft-export-trigger'))
    fireEvent.click(await view.findByTestId('draft-export-docx'))
    await waitFor(() => {
      expect(exportRevsSent).toEqual([1, 1])
    })
  })

  it('gates Export while unsaved edits are dirty or save is pending, then exports the newly saved revision', async () => {
    const b1 = generateUuidV7()
    const gen = generateUuidV7()
    const expAttId = `att_${'e'.repeat(64)}`
    const target = { artifact_id: ART_ID, generation: gen }
    let serverRev = 0
    let serverText = 'Original saved text'
    let resolveSave: ((res: Response) => void) | null = null
    let heldCommand: Record<string, unknown> = {}
    const exportPayloads: Array<Record<string, unknown>> = []

    const makeFull = () => ({
      mode: 'full',
      target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: serverRev,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: serverText }] },
          rev: serverRev,
          edited_by: 'operator',
          edited_at: '2026-12-02T03:00:00Z',
        },
      ],
      content: serverText,
      threads: [],
      exports: [],
      next_request_id: generateUuidV7(),
    })

    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          heldCommand = JSON.parse(String(init?.body))
          serverRev = 1
          serverText = 'Freshly typed edit'
          return new Promise<Response>((resolve) => {
            resolveSave = resolve
          })
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${ART_ID}`)) {
          return Promise.resolve(jsonResponse(makeFull()))
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/exports`)) {
          const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
          exportPayloads.push(parsed)
          const rec = {
            format: 'docx',
            attachment: expAttId,
            draft_revision: Number(parsed.draft_revision),
            actor: 'operator',
            at: '2026-12-02T03:05:00Z',
          }
          return Promise.resolve(
            jsonResponse(
              {
                status: 'exported', target, export_id: parsed.export_id,
                format: 'docx',
                draft_revision: rec.draft_revision,
                attachment: {
                  id: expAttId,
                  attachment_id: expAttId,
                  sha256: 'e'.repeat(64),
                  url: `/api/v1/attachments/${expAttId}`,
                  mime_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
                  kind: 'document',
                  bytes: 512,
                  width: null,
                  height: null,
                  filename: 'SavedEdit.docx',
                  origin: 'tool_capture',
                  created_at_unix: 1733108700,
                  retention: 'durable',
                },
                export: rec,
                exports: [rec],
              },
              201,
            ),
          )
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${ArtifactDraftEditor}
        artifactId=${ART_ID}
        artifactTitle="Dirty Export Gate"
        artifactRevision=${1}
        onClose=${vi.fn()}
        onNavigate=${vi.fn()}
      />
    `)

    const input = await view.findByTestId(`draft-block-input-${b1}`)
    const triggerBefore = view.getByTestId('artifact-draft-export-trigger') as HTMLButtonElement
    expect(triggerBefore.disabled).toBe(false)

    // 1. Typing unsaved text disables Export with save-first guidance and blocks export menu/requests.
    fireEvent.input(input, { target: { value: 'Freshly typed edit' } })
    await waitFor(() => {
      const btn = view.getByTestId('artifact-draft-export-trigger') as HTMLButtonElement
      expect(btn.disabled).toBe(true)
      expect(btn.title).toContain('먼저 미저장 블록을 저장하세요')
    })
    fireEvent.click(view.getByTestId('artifact-draft-export-trigger'))
    expect(view.queryByTestId('artifact-draft-export-menu')).toBeNull()
    expect(exportPayloads).toEqual([])

    // 2. While save is in flight, Export remains gated.
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(resolveSave).not.toBeNull()
      const btn = view.getByTestId('artifact-draft-export-trigger') as HTMLButtonElement
      expect(btn.disabled).toBe(true)
    })

    // 3. Once save completes (rev 1), Export unlocks and exports rev 1 (never stale rev 0).
    resolveSave!(
      jsonResponse({
        status: 'saved',
        ...savedCommand(heldCommand),
        rev: 1,
        blocks: makeFull().blocks,
        merged: [],
        next_request_id: generateUuidV7(),
      }),
    )
    await waitFor(() => {
      expect(view.getByTestId('artifact-draft-rev').textContent).toBe('draft rev 1')
      const btn = view.getByTestId('artifact-draft-export-trigger') as HTMLButtonElement
      expect(btn.disabled).toBe(false)
    })

    fireEvent.click(view.getByTestId('artifact-draft-export-trigger'))
    fireEvent.click(await view.findByTestId('draft-export-docx'))
    await waitFor(() => {
      expect(exportPayloads).toEqual([
        {
          export_id: expect.any(String),
          target,
          format: 'docx',
          draft_revision: 1,
        },
      ])
    })
  })

  it('hands off input before the screen can close and ignores events from a previous session', async () => {
    const id = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const block = {
      id, parent: null, rev: 0, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
      body: { kind: 'paragraph', text: [] },
    }
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => jsonResponse({
      target, mode: 'full', base_publication: 1, base_sha256: 'a'.repeat(64), rev: 0,
      blocks: [block], threads: [], content: '', next_request_id: generateUuidV7(),
    })))
    const open = () => render(html`<${ArtifactDraftEditor}
      artifactId=${ART_ID} artifactTitle="Tab switch" artifactRevision=${1}
      initialDirtyBlocks=${unsavedArtifactEdits().get(ART_ID)}
      onDirtyBlocksChange=${(blocks: DraftDirtyBlockMap, key: string) => keepArtifactEdits(key, blocks)}
      onClose=${vi.fn()} onNavigate=${vi.fn()}
    />`)
    const editor = open()
    const input = await editor.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
    act(() => {
      input.value = 'last input before leaving'
      input.dispatchEvent(new Event('input', { bubbles: true }))
      expect(unsavedArtifactEdits().get(ART_ID)?.[id]?.text).toBe(input.value)
      editor.unmount()
    })
    const back = open()
    const restored = await back.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
    expect(restored.value).toBe('last input before leaving')
    act(() => { bumpSessionEpoch() })
    fireEvent.input(restored, { target: { value: 'late old input' } })
    expect(unsavedArtifactEdits().has(ART_ID)).toBe(false)
    back.unmount()
  })

  it.each(['read failed', 'older block', 'other text at same revision', 'another generation', 'late deletion',
    'reopen after read failed', 'reopen during deletion',
    'session switch during read', 'session switch while waiting'])(
    'keeps edits until a read confirms a committed change (%s)', async fault => {
      const target = { artifact_id: ART_ID, generation: generateUuidV7() }
      const id = generateUuidV7()
      const remove = fault === 'late deletion' || fault === 'reopen during deletion'
      const switchSession = fault.startsWith('session switch')
      const reopen = switchSession || fault.startsWith('reopen')
      let permitConfirmation = !reopen
      const block = (rev: number) => ({
        id, parent: null, rev, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
        body: { kind: 'paragraph', text: rev ? [{ kind: 'text', text: 'submitted' }] : [] },
      })
      const full = (rev: number) => ({
        target, mode: 'full', base_publication: 1, base_sha256: 'a'.repeat(64), rev,
        blocks: rev && remove ? [] : [block(rev)], threads: [], content: rev && !remove ? 'submitted' : '',
        next_request_id: generateUuidV7(),
      })
      let release!: () => void
      const writes: Record<string, unknown>[] = []
      const reads: string[] = []
      vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
        const url = new URL(String(input), window.location.origin)
        if (url.pathname.endsWith('/saves')) {
          const command = JSON.parse(String(init?.body))
          writes.push(command)
          if (reopen && remove) await new Promise<void>(resolve => { release = resolve })
          return jsonResponse({
            ...savedCommand(command), status: 'saved', rev: 1, merged: [],
            blocks: full(1).blocks, next_request_id: generateUuidV7(),
          })
        }
        if (init?.method === 'POST') return jsonResponse(full(0))
        reads.push(url.search)
        if (reads.length === 1 && !(reopen && remove)) {
          await new Promise<void>(resolve => { release = resolve })
          if (fault === 'older block') return jsonResponse({ ...full(1), blocks: [block(0)] })
          if (fault === 'other text at same revision') return jsonResponse({
            ...full(1), blocks: [{ ...block(1), body: block(0).body }],
          })
          if (fault === 'another generation') {
            return jsonResponse({ ...full(1), target: { ...target, generation: generateUuidV7() } })
          }
          if (!remove) return jsonResponse({ error: 'offline' }, 503)
        }
        return jsonResponse(permitConfirmation ? full(1) : full(0))
      }))
      const open = () => render(html`<${ArtifactDraftEditor}
        artifactId=${ART_ID} artifactTitle="A draft" artifactRevision=${1}
        initialDirtyBlocks=${reopen ? unsavedArtifactEdits().get(ART_ID) : undefined}
        onDirtyBlocksChange=${reopen ? (blocks: DraftDirtyBlockMap, artifactId: string) =>
          keepArtifactEdits(artifactId, blocks) : undefined}
        onClose=${vi.fn()} onNavigate=${vi.fn()}
      />`)
      const view = open()
      const box = await view.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
      const saveButton = view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement
      if (remove) {
        fireEvent.click(within(view.getByTestId(`draft-block-${id}`)).getByRole('button', { name: '블록 삭제' }))
      } else {
        fireEvent.input(box, { target: { value: 'submitted' } })
        fireEvent.click(saveButton)
      }
      await waitFor(() => expect(typeof release).toBe('function'))
      expect(box.value).toBe(remove ? '' : 'submitted')
      if (remove) fireEvent.input(box, { target: { value: 'typed after deletion' } })
      if (switchSession) {
        const alreadyWaiting = fault === 'session switch while waiting'
        if (alreadyWaiting) {
          release()
          await view.findByTestId('draft-read-saved')
        }
        await act(async () => {
          bumpSessionEpoch()
          view.unmount()
          if (!alreadyWaiting) release()
        })
        const back = open()
        const reopened = await back.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
        expect(reopened.value).toBe('')
        expect(back.queryByTestId('draft-read-saved')).toBeNull()
        expect(unsavedArtifactEdits().has(ART_ID)).toBe(false)
        expect(reads).toHaveLength(1)
        fireEvent.input(reopened, { target: { value: 'new session text' } })
        expect((back.getByTestId('artifact-draft-save-btn') as HTMLButtonElement).disabled).toBe(false)
        back.unmount()
        forgetArtifactEdits(ART_ID)
        return
      }
      if (reopen) {
        if (!remove) {
          release()
          await view.findByTestId('draft-read-saved')
        }
        view.unmount()
        if (remove) release()
        const back = open()
        const retry = await back.findByTestId('draft-read-saved')
        const reopened = await back.findByTestId(`draft-block-input-${id}`) as HTMLTextAreaElement
        expect(reopened.value).toBe(remove ? 'typed after deletion' : 'submitted')
        expect((back.getByTestId('artifact-draft-save-btn') as HTMLButtonElement).disabled).toBe(true)
        expect((back.getByTestId('artifact-draft-publish-btn') as HTMLButtonElement).disabled).toBe(true)
        permitConfirmation = true
        fireEvent.click(retry)
        await waitFor(() => expect(back.queryByTestId('draft-read-saved')).toBeNull())
        if (remove) {
          expect((await back.findByTestId(`orphaned-dirty-text-${id}`)).textContent).toBe('typed after deletion')
        } else {
          expect(unsavedArtifactEdits().get(ART_ID)?.[id]).toBeUndefined()
        }
        expect(writes).toHaveLength(1)
        back.unmount()
        forgetArtifactEdits(ART_ID)
        return
      }
      release()
      if (remove) {
        const orphan = await view.findByTestId(`orphaned-dirty-text-${id}`)
        expect(orphan.textContent).toBe('typed after deletion')
        expect((view.getByTestId(`orphaned-reinsert-btn-${id}`) as HTMLButtonElement).disabled).toBe(false)
      } else {
        const retry = await view.findByTestId('draft-read-saved')
        expect(box.value).toBe('submitted')
        expect(saveButton.disabled).toBe(true)
        fireEvent.click(saveButton)
        fireEvent.click(retry)
        await waitFor(() => expect(view.queryByTestId('draft-read-saved')).toBeNull())
        expect(reads).toEqual(['', ''])
        expect(box.value).toBe('submitted')
        expect(saveButton.disabled).toBe(true)
      }
      expect(writes).toMatchObject([{ expected: 0, ops: [{ op: remove ? 'delete' : 'update', id }] }])
    },
  )

  it('asks before a paragraph with words goes, and not before an empty one', async () => {
    const written = generateUuidV7()
    const empty = generateUuidV7()
    const paragraph = (id: string, text: string) => ({
      id,
      parent: null,
      body: { kind: 'paragraph', text: text === '' ? [] : [{ kind: 'text', text }] },
      rev: 1,
      edited_by: 'operator',
      edited_at: '2026-12-01T10:00:00Z',
    })
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    let blocks = [paragraph(written, 'the only copy'), paragraph(empty, '')]
    let rev = 1
    const deleted: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.endsWith('/saves')) {
        const { ops } = JSON.parse(String(init?.body)) as { ops: { op: string; id: string }[] }
        for (const { op, id } of ops) {
          expect(op).toBe('delete')
          deleted.push(id)
          blocks = blocks.filter((block) => block.id !== id)
        }
        rev += 1
        return jsonResponse({ status: 'saved', ...savedCommand(JSON.parse(String(init?.body))), rev, blocks: [], merged: [], next_request_id: generateUuidV7() })
      }
      if (!url.includes('/api/v1/artifact-drafts')) return new Response(null, { status: 404 })
      return jsonResponse({
        mode: 'full',
        target,
        base_publication: 1,
        base_sha256: 'a'.repeat(64),
        rev,
        blocks,
        content: 'the only copy',
        threads: [],
        next_request_id: generateUuidV7(),
      })
    }))
    const view = render(html`
      <${ArtifactDraftEditor} artifactId=${ART_ID} artifactTitle="Notes" artifactRevision=${1} onClose=${vi.fn()} onNavigate=${vi.fn()} />
    `)
    const deleteOf = async (id: string) =>
      within(await view.findByTestId(`draft-block-${id}`)).getByRole('button', { name: '블록 삭제' })

    fireEvent.click(await deleteOf(empty))
    await waitFor(() => expect(view.queryByTestId(`draft-block-${empty}`)).toBeNull())
    expect(deleted).toEqual([empty])

    // Clearing it here does not clear it on the server until it is saved.
    fireEvent.input(view.getByTestId(`draft-block-input-${written}`), { target: { value: '' } })
    fireEvent.click(await deleteOf(written))
    expect(deleted).toEqual([empty])
    await sayYes(view.container, '삭제')
    await waitFor(() => expect(view.queryByTestId(`draft-block-${written}`)).toBeNull())
    expect(deleted).toEqual([empty, written])
  })

  describe('a save answered after its editor was left', () => {
    const original = 'initial text'
    const edited = 'first edit'

    /**
     * A one-block draft whose first save is taken by the server but answered only on `answer`.
     * `merged`: the server merged another person's edit into that save.
     * `conflict`: the first save is refused at once, and the one that resolves it is held.
     */
    function heldSaveDraft(kind: 'plain' | 'merged' | 'conflict') {
      const merged = kind === 'merged'
      const heldSave = kind === 'conflict' ? 2 : 1
      const block = generateUuidV7()
      const target = { artifact_id: ART_ID, generation: generateUuidV7() }
      const saves: { readonly expected: number; readonly text: string }[] = []
      let rev = 0
      let text = original
      let answer: (() => void) | null = null
      const full = () => ({
        mode: 'full',
        target,
        base_publication: 1,
        base_sha256: 'a'.repeat(64),
        rev,
        blocks: [{
          id: block,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text }] },
          rev,
          edited_by: 'operator',
          edited_at: '2026-12-01T10:00:00Z',
        }],
        content: text,
        threads: [],
        next_request_id: generateUuidV7(),
      })
      vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${ART_ID}/saves`)) {
          const body = JSON.parse(String(init?.body)) as { expected: number; ops: { body: { text: string } }[] }
          saves.push({ expected: body.expected, text: body.ops[0]!.body.text })
          rev += merged && saves.length === heldSave ? 2 : 1
          if (saves.length < heldSave) {
            text = 'peer edit'
            return Promise.resolve(jsonResponse({
              status: 'conflict',
              current_rev: rev,
              conflicts: [{
                block,
                reason: {
                  kind: 'overlap',
                  hunks: [{ kind: 'changed', base: [original], ours: [edited], theirs: [text] }],
                },
              }],
              merged: [],
            }, 409))
          }
          const held = saves.length === heldSave
          text = held && merged ? `${body.ops[0]!.body.text} and a peer` : body.ops[0]!.body.text
          const response = jsonResponse({
            status: 'saved',
            ...savedCommand(body),
            rev,
            blocks: full().blocks,
            merged: held && merged ? [block] : [],
            next_request_id: generateUuidV7(),
          })
          return held
            ? new Promise<Response>((resolve) => { answer = () => resolve(response) })
            : Promise.resolve(response)
        }
        if (url.includes('/api/v1/artifact-drafts')) return Promise.resolve(jsonResponse(full()))
        return Promise.resolve(new Response(null, { status: 404 }))
      }))
      return { block, saves, answer: () => answer!() }
    }

    function openEditor() {
      return render(html`
        <${ArtifactDraftEditor}
          artifactId=${ART_ID}
          artifactTitle="Left While Saving"
          artifactRevision=${1}
          initialDirtyBlocks=${unsavedArtifactEdits().get(ART_ID)}
          onDirtyBlocksChange=${(blocks: DraftDirtyBlockMap, id: string) => keepArtifactEdits(id, blocks)}
          onClose=${vi.fn()}
          onNavigate=${vi.fn()}
        />
      `)
    }

    type View = ReturnType<typeof openEditor>
    const input = async (view: View, block: string) =>
      await view.findByTestId(`draft-block-input-${block}`) as HTMLTextAreaElement
    const saveButton = (view: View) => view.getByTestId('artifact-draft-save-btn') as HTMLButtonElement
    const save = async (view: View) => {
      await waitFor(() => expect(saveButton(view).disabled).toBe(false))
      fireEvent.click(saveButton(view))
    }
    const heldBase = (block: string) => unsavedArtifactEdits().get(ART_ID)?.[block]?.baseRev

    afterEach(() => forgetArtifactEdits(ART_ID))

    it.each(['unchanged', 'new edit', 'peer deleted', 'after read failed'])(
      'reconciles a recovered paragraph after reopening (%s)', async fault => {
        const old = generateUuidV7()
        const target = { artifact_id: ART_ID, generation: generateUuidV7() }
        const edit = { text: edited, baseRev: 0 }
        keepArtifactEdits(ART_ID, { [old]: edit })
        let inserted = ''
        let release!: () => void
        let attempts = 0
        let rev = 1
        let failRead = fault === 'after read failed'
        const block = () => ({
          id: inserted, parent: null, rev: 2, edited_by: 'operator', edited_at: '2026-12-01T10:00:00Z',
          body: { kind: 'paragraph', text: [{ kind: 'text', text: edited }] },
        })
        vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
          if (String(input).endsWith('/saves')) {
            const cmd = JSON.parse(String(init?.body))
            attempts++
            inserted = cmd.ops[0].id
            if (!failRead) await new Promise<void>(resolve => { release = resolve })
            rev = fault === 'peer deleted' ? 3 : 2
            return jsonResponse({
              ...savedCommand(cmd), status: 'saved', rev: 2, merged: [], blocks: [block()],
              next_request_id: generateUuidV7(),
            })
          }
          if (init?.method !== 'POST' && failRead) return jsonResponse({ error: 'unavailable' }, 503)
          return jsonResponse({
            mode: 'full', target, rev, base_publication: 1, base_sha256: 'a'.repeat(64),
            blocks: rev === 2 ? [block()] : [], content: rev === 2 ? edited : '', threads: [],
            next_request_id: generateUuidV7(),
          })
        }))
        const left = openEditor()
        fireEvent.click(await left.findByTestId(`orphaned-reinsert-btn-${old}`))
        if (failRead) await left.findByTestId('draft-read-saved')
        else await waitFor(() => expect(typeof release).toBe('function'))
        left.unmount()
        if (fault === 'new edit') keepArtifactEdits(ART_ID, { [old]: { ...edit, text: 'later edit' } })
        const delayed = !failRead
        failRead = false
        const back = openEditor()
        if (delayed) {
          await back.findByTestId(`orphaned-dirty-text-${old}`)
          release()
        }
        if (fault !== 'peer deleted') expect((await input(back, inserted)).value).toBe(edited)
        if (fault === 'new edit' || fault === 'peer deleted') {
          const again = await back.findByTestId(`orphaned-reinsert-btn-${old}`) as HTMLButtonElement
          await waitFor(() => expect(again.disabled).toBe(false))
          expect(unsavedArtifactEdits().get(ART_ID)?.[old]?.text).toBe(fault === 'new edit' ? 'later edit' : edited)
        } else {
          await waitFor(() => expect(unsavedArtifactEdits().has(ART_ID)).toBe(false))
          expect(back.queryByTestId(`orphaned-reinsert-btn-${old}`)).toBeNull()
        }
        expect(attempts).toBe(1)
      },
    )

    it('sends text put back after coming back on top of that save', async () => {
      const draft = heldSaveDraft('plain')
      const left = openEditor()
      fireEvent.input(await input(left, draft.block), { target: { value: edited } })
      await save(left)
      await waitFor(() => expect(draft.saves).toHaveLength(1))
      left.unmount()

      const back = openEditor()
      fireEvent.input(await input(back, draft.block), { target: { value: original } })
      // Sent now, it would name the revision before that save and lose to it.
      expect(saveButton(back).disabled).toBe(true)
      draft.answer()
      await waitFor(() => expect(heldBase(draft.block)).toBe(1))
      await save(back)
      await waitFor(() => expect(draft.saves).toHaveLength(2))
      expect(draft.saves[1]).toEqual({ expected: 1, text: original })
    })

    it('clears the edit in the editor opened since, once its text is the server\'s', async () => {
      const draft = heldSaveDraft('plain')
      const left = openEditor()
      fireEvent.input(await input(left, draft.block), { target: { value: edited } })
      await save(left)
      await waitFor(() => expect(draft.saves).toHaveLength(1))
      left.unmount()

      const back = openEditor()
      await input(back, draft.block)
      draft.answer()
      await waitFor(() => expect(unsavedArtifactEdits().has(ART_ID)).toBe(false))
      expect((await input(back, draft.block)).value).toBe(edited)
    })

    it('sends text typed after the save, then left, on top of that save', async () => {
      const draft = heldSaveDraft('plain')
      const left = openEditor()
      const box = await input(left, draft.block)
      fireEvent.input(box, { target: { value: edited } })
      await save(left)
      await waitFor(() => expect(draft.saves).toHaveLength(1))
      fireEvent.input(box, { target: { value: original } })
      left.unmount()
      draft.answer()
      const back = openEditor()
      await waitFor(() => expect(heldBase(draft.block)).toBe(1))
      expect((await input(back, draft.block)).value).toBe(original)
      await save(back)
      await waitFor(() => expect(draft.saves).toHaveLength(2))
      expect(draft.saves[1]).toEqual({ expected: 1, text: original })
    })

    it('sends text put back while a conflict was being resolved on top of that save', async () => {
      const draft = heldSaveDraft('conflict')
      const left = openEditor()
      fireEvent.input(await input(left, draft.block), { target: { value: edited } })
      await save(left)
      fireEvent.click(await left.findByTestId('conflict-resolve-retry-btn'))
      await waitFor(() => expect(draft.saves).toHaveLength(2))
      expect(draft.saves[1]).toEqual({ expected: 1, text: edited })
      fireEvent.input(await input(left, draft.block), { target: { value: original } })
      left.unmount()
      draft.answer()
      const back = openEditor()
      await waitFor(() => expect(heldBase(draft.block)).toBe(2))
      await save(back)
      await waitFor(() => expect(draft.saves).toHaveLength(3))
      expect(draft.saves[2]).toEqual({ expected: 2, text: original })
    })

    it('keeps the revision of a block another person\'s edit was merged into', async () => {
      const draft = heldSaveDraft('merged')
      const left = openEditor()
      fireEvent.input(await input(left, draft.block), { target: { value: edited } })
      await save(left)
      await waitFor(() => expect(draft.saves).toHaveLength(1))
      left.unmount()

      const back = openEditor()
      fireEvent.input(await input(back, draft.block), { target: { value: `${edited}, longer` } })
      draft.answer()
      await back.findByTestId(`remote-edit-banner-${draft.block}`)
      await save(back)
      await waitFor(() => expect(draft.saves).toHaveLength(2))
      expect(draft.saves[1]).toEqual({ expected: 0, text: `${edited}, longer` })
    })
  })

  it('tracks export receipt downloads per attachment ID, guards same-tick double-click, and lets in-flight downloads finish cleanly after unmount', async () => {
    const gen = generateUuidV7()
    const b1 = generateUuidV7()
    const attA = `att_${'a'.repeat(64)}`
    const attB = `att_${'b'.repeat(64)}`
    const seedDraft = {
      mode: 'full' as const,
      target: { artifact_id: ART_ID, generation: gen },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 4,
      blocks: [
        {
          id: b1,
          parent: null,
          body: { kind: 'paragraph' as const, text: [{ kind: 'text' as const, text: 'Body' }] },
          rev: 4,
          edited_by: 'operator',
          edited_at: '2026-12-01T00:00:00Z',
        },
      ],
      content: 'Body',
      threads: [],
      exports: [
        {
          export_id: 'exp-a',
          format: 'docx' as const,
          draft_revision: 4,
          attachment: attA,
          actor: 'operator',
          at: '2026-12-01T00:01:00Z',
        },
        {
          export_id: 'exp-b',
          format: 'pdf' as const,
          draft_revision: 4,
          attachment: attB,
          actor: 'operator',
          at: '2026-12-01T00:02:00Z',
        },
      ],
      next_request_id: generateUuidV7(),
    }

    const fetchCalls = new Map<string, number>()
    const resolvers = new Map<string, (res: Response) => void>()
    const signals = new Map<string, AbortSignal | undefined>()
    const createObjectURL = vi.fn(() => 'blob:receipt')
    const revokeObjectURL = vi.fn()
    const origCreateObjectURL = URL.createObjectURL
    const origRevokeObjectURL = URL.revokeObjectURL
    URL.createObjectURL = createObjectURL
    URL.revokeObjectURL = revokeObjectURL
    const anchorClickSpy = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const id = url.includes(attA) ? attA : url.includes(attB) ? attB : null
        if (id) {
          fetchCalls.set(id, (fetchCalls.get(id) ?? 0) + 1)
          signals.set(id, init?.signal ?? undefined)
          return new Promise<Response>((resolve) => {
            resolvers.set(id, resolve)
          })
        }
        return Promise.resolve(jsonResponse(seedDraft))
      }),
    )

    try {
      const view = render(html`
        <${ArtifactDraftEditor}
          artifactId=${ART_ID}
          artifactTitle="Receipt Report"
          artifactRevision=${1}
          initialDraft=${seedDraft}
          onClose=${vi.fn()}
          onNavigate=${vi.fn()}
        />
      `)

      const btnA = await view.findByTestId('draft-export-download-docx-0') as HTMLButtonElement
      const btnB = view.getByTestId('draft-export-download-pdf-1') as HTMLButtonElement

      // 1. Same-tick double-click on receipt A issues exactly 1 download request
      act(() => {
        btnA.click()
        btnA.click()
      })
      await waitFor(() => expect(resolvers.has(attA)).toBe(true))
      expect(fetchCalls.get(attA)).toBe(1)
      expect(btnA.disabled).toBe(true)

      // 2. Start receipt B concurrently, then resolve A -> B must remain disabled
      fireEvent.click(btnB)
      await waitFor(() => expect(resolvers.has(attB)).toBe(true))
      expect(btnB.disabled).toBe(true)

      await act(async () => {
        resolvers.get(attA)!(new Response(new Uint8Array([0x50, 0x4b]), {
          status: 200,
          headers: { 'Content-Type': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' },
        }))
        await Promise.resolve()
      })
      await waitFor(() => expect(btnA.disabled).toBe(false))
      expect(btnB.disabled).toBe(true)
      expect(createObjectURL).toHaveBeenCalledTimes(1)

      // 3. Unmount while receipt B is pending -> download is NOT aborted and finishes saving cleanly without post-unmount errors
      errorSpy.mockClear()
      view.unmount()
      expect(signals.get(attB)?.aborted ?? false).toBe(false)

      await act(async () => {
        resolvers.get(attB)!(new Response(new Uint8Array([0x25, 0x50]), {
          status: 200,
          headers: { 'Content-Type': 'application/pdf' },
        }))
        await Promise.resolve()
      })
      await waitFor(() => expect(createObjectURL).toHaveBeenCalledTimes(2))
      expect(errorSpy).not.toHaveBeenCalled()
    } finally {
      URL.createObjectURL = origCreateObjectURL
      URL.revokeObjectURL = origRevokeObjectURL
      anchorClickSpy.mockRestore()
      errorSpy.mockRestore()
    }
  })
})
