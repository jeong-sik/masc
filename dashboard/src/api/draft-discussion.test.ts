// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { uuidV7 as generateUuidV7 } from '../lib/uuid'
import { sendArtifactDiscussion } from './artifact-drafts'

const artifactId = 'artifact-' + 'b'.repeat(32)
const target = { artifact_id: artifactId, generation: generateUuidV7() }
const anchor = { block: generateUuidV7(), quote: 'old', prefix: '', suffix: '' }
const actor = 'operator'
const at = '2026-12-01T10:00:00Z'
const view = {
  mode: 'full', target, rev: 1, base_publication: 1, base_sha256: 'a'.repeat(64),
  content: 'new', blocks: [{
    id: anchor.block, parent: null, rev: 1, body: { kind: 'paragraph', text: [{ kind: 'text', text: 'new' }] },
    edited_by: actor, edited_at: at,
  }],
  exports: [], next_request_id: generateUuidV7(), replayed: false,
}
const thread = {
  id: generateUuidV7(), anchor, anchor_state: { state: 'anchor_lost' },
  author: actor, created_at: at, proposal: 'new', proposal_status: 'pending',
  body: [{ kind: 'text', text: 'change' }], status: 'open',
  replies: [], answers: [], mentions: [],
}

function serve(body: unknown, status = 200) {
  const post = vi.fn<typeof fetch>(async () => Response.json(body, { status }))
  vi.stubGlobal('fetch', post)
  return post
}

describe('draft discussion commands', () => {
  beforeEach(() => { authSession.value = makeSignedInSession({ role: 'admin' }) })
  afterEach(() => { vi.unstubAllGlobals() })

  it('keeps the recorded comment but never borrows a delivery from another recipient or request', async () => {
    const id = generateUuidV7()
    const body = [{ kind: 'mention', keeper: 'writer' }, { kind: 'text', text: ' hi' }]
    const command = { kind: 'comment' as const, anchor, body: '@writer hi', proposal: 'new' }
    const mention = { request_id: 'note-one', keeper: 'writer' }
    const report = { ...mention, delivery: { kind: 'accepted' } }
    const reply = {
      ...view,
      threads: [{ ...thread, id, body, mentions: [report] }],
      event: { event_kind: 'command', actor, at, mentions: [mention],
        request: { id, command: { ...command, body } } },
    }
    for (const reports of [
      undefined, [], [report, report], [{ ...report, keeper: 'reader' }],
      [{ ...report, request_id: 'note-two' }], [{ ...report, delivery: { kind: 'rejected' } }],
    ]) {
      const post = serve({ ...reply, mention_deliveries: reports })
      const res = await sendArtifactDiscussion(artifactId, { target, request: { id, command } })
      expect(post).toHaveBeenCalledTimes(1)
      const unknown = [{ ...mention, delivery: null }]
      expect(res).toMatchObject({ ok: true, value: {
        mention_deliveries: unknown, view: { threads: [{ id, mentions: unknown }] },
      } })
    }
    serve({ ...reply, replayed: true, mention_deliveries: [report] })
    expect(await sendArtifactDiscussion(artifactId, { target, request: { id, command } }))
      .toMatchObject({ ok: true, value: { replayed: true, mention_deliveries: [report] } })
    for (const bad of [
      { ...reply, target: { ...target, generation: generateUuidV7() } },
      { ...reply, replayed: undefined }, { ...reply, threads: [] },
      { ...reply, event: { ...reply.event, actor: 'other' } },
      { ...reply, event: { ...reply.event, request: { id, command: { ...command, body: [] } } } },
    ]) {
      serve(bad)
      expect((await sendArtifactDiscussion(artifactId, { target, request: { id, command } })).ok).toBe(false)
    }
  })

  it.each(['accept', 'reject', 'resolve', 'reopen'] as const)('checks the %s effect against the recorded thread', async kind => {
    const command = { kind, thread_id: thread.id }
    const request = { id: generateUuidV7(), command }
    const applied = kind === 'accept' ? { applied_revision: 1 } : {}
    const changed = {
      ...thread, ...applied,
      status: kind === 'resolve' || kind === 'accept' ? 'resolved' : 'open',
      proposal_status: kind === 'accept' ? 'accepted' : kind === 'reject' ? 'rejected' : 'pending',
    }
    const event = { event_kind: 'command', actor, at, mentions: [], request, ...applied }
    const response = { ...view, event, threads: [changed], mention_deliveries: [] }
    const send = () => sendArtifactDiscussion(artifactId, { target, request })
    serve(response)
    expect((await send()).ok).toBe(true)
    serve(response, 202)
    expect((await send()).ok).toBe(false)
    serve({ ...response, threads: [{ ...changed, id: generateUuidV7() }] })
    expect((await send()).ok).toBe(false)
    serve({ ...response, threads: [{ ...thread, status: kind === 'reopen' ? 'resolved' : 'open' }] })
    expect((await send()).ok).toBe(false)
  })
})
