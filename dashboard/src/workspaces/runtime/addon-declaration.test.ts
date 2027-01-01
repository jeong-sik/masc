import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  laneAddonActionStatusRelayData,
  laneAddonActionStatusRelayUnavailable,
  laneAddonActionStatusVars,
  laneAddonDeclarationRelayData,
  laneAddonDeclarationRelayError,
  laneAddonDeclarationSourcePath,
  type LaneAddonDeclarationRelayErrorCode,
} from '../../test-support/lane-addons-graphql'
import { decodeDeclarationDocument, decodeDeclarationReceipt, enabledToGoBy } from './addon-declaration'
import { readDeclaration } from './addon-declaration-api'
import { fetchLaneAddonActionStatusRelay } from './lane-addons-relay'

const document = (sourceText: string, overrides: Record<string, unknown> = {}) => ({
  file_name: 'quiz.toml', source_path: '/cfg/lane-addons/quiz.toml', source_text: sourceText,
  source_revision: 'a'.repeat(64), desired_revision: null, validation: { valid: true, messages: [] },
  enabled: true, run_id: 'quiz', binding: { sources: [] },
  ...overrides,
})

describe('enabledToGoBy', () => {
  const file = (enabled: boolean | null, revision: string) =>
    decodeDeclarationDocument(document('id = "q"\n', { enabled, source_revision: revision }), 'test')

  it('goes by the server loader reading when the file is ahead of the list, and by the list otherwise', () => {
    // No file read yet: the list.
    expect(enabledToGoBy(null, 'r0', true)).toBe(true)
    // The file is ahead of what the server applied: the file's loader reading.
    expect(enabledToGoBy(file(false, 'r1'), 'r0', true)).toBe(false)
    expect(enabledToGoBy(file(true, 'r1'), 'r0', false)).toBe(true)
    // The server read this very file: the list stands.
    expect(enabledToGoBy(file(false, 'r1'), 'r1', true)).toBe(true)
    // Ahead, and the loader refused the file (enabled = null): the list.
    expect(enabledToGoBy(file(null, 'r1'), 'r0', true)).toBe(true)
    expect(enabledToGoBy(file(null, 'r1'), 'r0', false)).toBe(false)
    // A list that carries no revision cannot say it read the file.
    expect(enabledToGoBy(file(false, 'r1'), null, true)).toBe(false)
  })
})

describe('declaration receipts', () => {
  const oldText = 'id = "quiz"\n'
  const newText = oldText + 'enabled = false\n'
  const from = decodeDeclarationDocument(document(oldText), 'test')
  const change = { mode: 'save', from, sourceText: newText } as const
  const saved = document(newText, { source_revision: 'b'.repeat(64), enabled: false })
  const posted = (doc: unknown, overrides: Record<string, unknown> = {}) => ({
    document: doc, application: 'pending_reconciliation',
    write: { state: 'saved', durability: 'durable', detail: null, owner_recheck_required: false, ...overrides },
  })

  it('accepts create, save, no change and removal of the original unparseable file', () => {
    expect(decodeDeclarationReceipt(posted(saved, { state: 'created' }),
      { mode: 'create', fileName: 'quiz.toml', sourceText: newText }).kind).toBe('confirmed')
    expect(decodeDeclarationReceipt(posted(saved), change)).toMatchObject({
      kind: 'confirmed', state: 'saved', document: { sourceText: newText, sourceRevision: 'b'.repeat(64) },
    })
    expect(decodeDeclarationReceipt(posted(document(oldText), { state: 'unchanged' }),
      { ...change, sourceText: oldText }).kind).toBe('confirmed')
    const broken = document('id = [', { validation: { valid: false, messages: ['invalid id'] },
      installation_id: null, binding: null, enabled: null, run_id: null })
    expect(decodeDeclarationReceipt(posted(broken, { state: 'removed' }),
      { mode: 'remove', from: decodeDeclarationDocument(broken, 'test') }).kind).toBe('confirmed')
  })

  it('refuses the wrong file, operation, contents, revision, validation or application result', () => {
    for (const raw of [
      posted({ ...saved, file_name: 'else.toml' }),
      posted({ ...saved, source_path: '/else/quiz.toml' }),
      posted({ ...saved, source_text: oldText }),
      posted({ ...saved, source_revision: from.sourceRevision }),
      posted({ ...saved, validation: { valid: false, messages: ['invalid'] } }),
      posted(saved, { state: 'removed' }), posted(saved, { state: 'unchanged' }),
      posted(saved, { durability: 'durable', detail: 'uncertain' }),
      posted(saved, { durability: 'unconfirmed' }),
      posted(null), { ...posted(saved), application: 'applied' }, { ...posted(saved), error: 'failed' },
    ]) expect(() => decodeDeclarationReceipt(raw, change)).toThrow()
    expect(() => decodeDeclarationReceipt(posted(saved), {
      mode: 'create', fileName: 'quiz.toml', sourceText: newText,
    })).toThrow()
    expect(() => decodeDeclarationReceipt(posted(saved, { state: 'removed' }), { mode: 'remove', from })).toThrow()
    expect(() => decodeDeclarationReceipt(posted({ ...saved, source_text: oldText }, { state: 'removed' }),
      { mode: 'remove', from })).toThrow()
  })

  it('does not hand an uncertain or withheld publication to a caller as a confirmed document', () => {
    for (const raw of [
      posted(saved, { durability: 'unconfirmed', detail: 'fsync failed' }),
      posted(saved, { owner_recheck_required: true }),
      posted(null, { owner_recheck_required: true, durability: 'unconfirmed' }),
    ]) {
      const result = decodeDeclarationReceipt(raw, change)
      expect(result.kind).toBe('recheck')
      expect(result).not.toHaveProperty('document')
    }
  })
})

describe('decodeDeclarationDocument', () => {
  it('ties a read to one direct TOML file at the requested path', () => {
    const read = (overrides: Record<string, unknown>) => decodeDeclarationDocument(
      document('id = "quiz"', overrides), 'read', '/cfg/lane-addons/quiz.toml')
    expect(read({}).fileName).toBe('quiz.toml')
    expect(() => read({ source_path: '/elsewhere/quiz.toml' })).toThrow()
    expect(() => read({ file_name: 'other.toml' })).toThrow()
    expect(() => read({ source_revision: '' })).toThrow()
    expect(() => decodeDeclarationDocument(document('', { file_name: 'file', source_path: 'file' }), 'read')).toThrow()
  })

  it('keeps saved webhook ports distinct from an unavailable projection', () => {
    const ports = [
      { id: 'alerts', direction: 'inbound', port: 'received' },
      { id: 'report', direction: 'outbound', port: 'send' },
    ]
    const read = (webhook_ports: unknown) => decodeDeclarationDocument(document('', { webhook_ports }), 'test').webhookPorts
    expect(read(ports)).toEqual(ports)
    expect(read([])).toEqual([])
    expect(read(null)).toBeNull()
    expect(decodeDeclarationDocument(document(''), 'test').webhookPorts).toBeNull()
    expect(() => read([{ ...ports[0], direction: 'other' }])).toThrow()
    expect(() => read([{ id: 'missing', direction: 'outbound' }])).toThrow()
  })

  it('reads enabled, run_id, and binding the server loader read from the text', () => {
    const decoded = decodeDeclarationDocument(
      document('id = "quiz"\n', { enabled: false, binding: { sources: [{ source_id: 'a', kind: 'msx_capture' }] } }),
      'test',
    )
    expect(decoded.enabled).toBe(false)
    expect(decoded.runId).toBe('quiz')
    expect(decoded.binding).toEqual({ sources: [{ source_id: 'a', kind: 'msx_capture' }] })
  })

  it('reads enabled, run_id, and binding as null for a text the loader refuses', () => {
    const decoded = decodeDeclarationDocument(document('id = [', { enabled: null, run_id: null, binding: null }), 'test')
    expect(decoded.enabled).toBeNull()
    expect(decoded.runId).toBeNull()
    expect(decoded.binding).toBeNull()
  })

  it('refuses a document that leaves enabled, run_id, or binding out or sends the wrong type', () => {
    const { enabled: _enabled, ...withoutEnabled } = document('id = "quiz"\n')
    const { run_id: _runId, ...withoutRun } = document('id = "quiz"\n')
    const { binding: _binding, ...withoutBinding } = document('id = "quiz"\n')
    expect(() => decodeDeclarationDocument(withoutEnabled, 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(withoutRun, 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument(withoutBinding, 'test')).toThrow(/binding/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { enabled: 'yes' }), 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { enabled: 1 }), 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { run_id: 7 }), 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { binding: [] }), 'test')).toThrow(/binding/)
  })
})

describe('readDeclaration (GraphQL Relay)', () => {
  const originalFetch = globalThis.fetch
  const sourcePath = '/cfg/lane-addons/quiz.toml'

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('decodes LaneAddonDeclarationDocument with bindingJson and webhookPorts via no-store GraphQL read', async () => {
    const seenPaths: string[] = []
    const caches: (RequestCache | undefined)[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const requestedPath = laneAddonDeclarationSourcePath(input, init)
      expect(requestedPath).toBe(sourcePath)
      seenPaths.push(requestedPath!)
      caches.push(init?.cache)
      return Response.json(laneAddonDeclarationRelayData(document('id = "quiz"\n', {
        installation_id: 'quiz',
        binding: { sources: [{ source_id: 's1', kind: 'tasks' }] },
        webhook_ports: [
          { id: 'in-1', direction: 'inbound', port: 'github_event' },
          { id: 'out-1', direction: 'outbound', port: 'notify_slack' },
        ],
      })))
    }) as typeof fetch

    const res = await readDeclaration(sourcePath)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(seenPaths).toEqual([sourcePath])
    expect(caches).toEqual(['no-store'])
    expect(res.value).toEqual({
      fileName: 'quiz.toml',
      sourcePath,
      sourceText: 'id = "quiz"\n',
      sourceRevision: 'a'.repeat(64),
      installationId: 'quiz',
      messages: [],
      enabled: true,
      runId: 'quiz',
      binding: { sources: [{ source_id: 's1', kind: 'tasks' }] },
      webhookPorts: [
        { id: 'in-1', direction: 'inbound', port: 'github_event' },
        { id: 'out-1', direction: 'outbound', port: 'notify_slack' },
      ],
    })
  })

  it.each<[LaneAddonDeclarationRelayErrorCode, { kind: string; status: number; code: string; retryable: boolean }]>([
    ['NOT_FOUND', { kind: 'not_found', status: 404, code: 'not_found', retryable: false }],
    ['INVALID_REQUEST', { kind: 'validation', status: 400, code: 'invalid_request', retryable: false }],
    ['INVALID_DECLARATION', { kind: 'validation', status: 400, code: 'invalid_declaration', retryable: false }],
    ['REVISION_CONFLICT', { kind: 'conflict_cas', status: 409, code: 'revision_conflict', retryable: false }],
    ['IO_ERROR', { kind: 'server', status: 500, code: 'io_error', retryable: true }],
  ])('maps LaneAddonDeclarationError %s with full HTTP and retryability parity', async (code, expected) => {
    globalThis.fetch = vi.fn(async () =>
      Response.json(laneAddonDeclarationRelayError(code, `err:${code}`))) as typeof fetch
    const res = await readDeclaration(sourcePath)
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error).toMatchObject({ ...expected, message: `err:${code}` })
  })

  it('rejects mismatched path, inconsistent validation, and invalid bindingJson as decode errors', async () => {
    const cases = [
      laneAddonDeclarationRelayData(document('id = "quiz"\n', { source_path: '/cfg/lane-addons/other.toml' })),
      laneAddonDeclarationRelayData(document('id = "quiz"\n', { validation: { valid: false, messages: [] } })),
      {
        data: {
          laneAddonDeclaration: {
            __typename: 'LaneAddonDeclarationDocument',
            fileName: 'quiz.toml',
            sourcePath,
            sourceText: 'id = "quiz"\n',
            sourceRevision: 'a'.repeat(64),
            installationId: 'quiz',
            enabled: true,
            runId: 'quiz',
            bindingJson: '{broken',
            webhookPorts: null,
            valid: true,
            messages: [],
          },
        },
      },
    ]
    for (const payload of cases) {
      globalThis.fetch = vi.fn(async () => Response.json(payload)) as typeof fetch
      const res = await readDeclaration(sourcePath)
      expect(res.ok).toBe(false)
      if (!res.ok) expect(res.error.kind).toBe('decode')
    }
  })
})

describe('fetchLaneAddonActionStatusRelay (GraphQL Relay)', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'worker' })
    bumpSessionEpoch()
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it.each([
    ['queued', { session_id: 's-1' }, null],
    ['running', null, 'working'],
    ['confirmed', { run: 'r-1', stage: 'opened' }, null],
    ['failed_before_effect', { reason: 'busy' }, 'refused'],
    ['outcome_unknown', null, 'timeout'],
  ] as const)('decodes LaneAddonActionReceipt state %s via no-store GraphQL read', async (state, result, detail) => {
    const caches: (RequestCache | undefined)[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const vars = laneAddonActionStatusVars(input, init)
      expect(vars).toEqual({ instanceId: 'inst-1', requestId: 'req-1' })
      caches.push(init?.cache)
      return Response.json(laneAddonActionStatusRelayData({
        instance_id: 'inst-1',
        incarnation: 'inc-1',
        request_id: 'req-1',
        state,
        action: { kind: 'compose', mode: 'read' },
        result,
        detail,
      }))
    }) as typeof fetch

    const res = await fetchLaneAddonActionStatusRelay({ instanceId: 'inst-1', requestId: 'req-1' })
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(caches).toEqual(['no-store'])
    expect(res.value).toEqual({
      instance_id: 'inst-1',
      incarnation: 'inc-1',
      request_id: 'req-1',
      state,
      action: { kind: 'compose', mode: 'read' },
      result,
      detail,
    })
  })

  it('maps LaneAddonActionStatusUnavailable to retryable HTTP 503 server error', async () => {
    globalThis.fetch = vi.fn(async () =>
      Response.json(laneAddonActionStatusRelayUnavailable('runtime offline'))) as typeof fetch
    const res = await fetchLaneAddonActionStatusRelay({ instanceId: 'inst-1', requestId: 'req-1' })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error).toMatchObject({
      kind: 'server',
      status: 503,
      code: 'lane_addon_action_status_unavailable',
      message: 'runtime offline',
      retryable: true,
    })
  })

  it.each([
    { actionJson: '{bad', resultJson: null },
    { actionJson: '{"kind":"stop","kind":"revise"}', resultJson: null },
    { actionJson: '{"kind":"ask"}', resultJson: '{"run":"one","run":"two"}' },
  ])('rejects malformed or ambiguous action status JSON %#', async ({ actionJson, resultJson }) => {
    globalThis.fetch = vi.fn(async () => Response.json({
      data: {
        laneAddonActionStatus: {
          __typename: 'LaneAddonActionReceipt',
          instanceId: 'inst-1',
          incarnation: 'inc-1',
          requestId: 'req-1',
          state: resultJson === null ? 'QUEUED' : 'CONFIRMED',
          actionJson,
          resultJson,
          detail: null,
        },
      },
    })) as typeof fetch
    const res = await fetchLaneAddonActionStatusRelay({ instanceId: 'inst-1', requestId: 'req-1' })
    expect(res.ok).toBe(false)
    if (!res.ok) expect(res.error.kind).toBe('decode')
  })
})
