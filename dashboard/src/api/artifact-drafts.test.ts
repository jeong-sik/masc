import { describe, expect, it, vi } from 'vitest'
import {
  applyDraftDelta,
  decodeDraftBlock,
  decodeDraftBlockBody,
  decodeDraftExportReceipt,
  decodeDraftReadView,
  decodeDraftSaveResult,
  exportArtifactDraft,
  importDocumentToArtifactDraft,
  isArtifactDraftInvalidation,
  parseDraftExportFormat,
  renderDraftBlockAnchorSource,
  renderDraftBlockToMarkdown,
  saveArtifactDraft,
  validateAndBuildAuthorBodyPayload,
  type DraftAuthorOp,
  type DraftBlockBody,
  type DraftDeltaView,
  type DraftFullView,
} from './artifact-drafts'
import { uuidV7 as generateUuidV7 } from '../lib/uuid'
import { resolveDiff3Hunks } from '../workspaces/knowledge/wiki-diff'

const ART_ID = `artifact-${'a'.repeat(32)}`

function makeBlock(id: string, text: string, rev = 0) {
  return {
    id,
    parent: null,
    body: { kind: 'paragraph' as const, text: [{ kind: 'text' as const, text }] },
    rev,
    edited_by: 'alice',
    edited_at: '2026-12-01T00:00:00Z',
  }
}

describe('artifact-drafts API helpers & decoders', () => {
  it('generates canonical lowercase UUIDv7 values', () => {
    const id = generateUuidV7()
    expect(id).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  })

  it('applies since deltas with sibling insert, no-op move block_order, and deletion', () => {
    const gen = generateUuidV7()
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const bMid = generateUuidV7()
    const current: DraftFullView = {
      mode: 'full',
      target: { artifact_id: ART_ID, generation: gen },
      base_publication: 1,
      base_sha256: '1'.repeat(64),
      rev: 0,
      blocks: [makeBlock(b1, 'First'), makeBlock(b2, 'Second')],
      content: 'First\n\nSecond',
      threads: [],
      next_request_id: generateUuidV7(),
    }

    const insertDelta: DraftDeltaView = {
      mode: 'delta',
      target: current.target,
      base_publication: 1,
      base_sha256: '1'.repeat(64),
      from_rev: 0,
      rev: 1,
      changed_blocks: [makeBlock(bMid, 'Middle', 1)],
      deleted_blocks: [],
      block_order: [b1, bMid, b2],
      threads: [],
      next_request_id: generateUuidV7(),
    }
    const afterInsert = applyDraftDelta(current, insertDelta)
    expect(afterInsert).not.toBeNull()
    expect(afterInsert!.blocks.map((b) => b.id)).toEqual([b1, bMid, b2])
    expect(afterInsert!.rev).toBe(1)

    // No-op move keeps exact block_order
    const noopMoveDelta: DraftDeltaView = {
      ...insertDelta,
      from_rev: 1,
      rev: 2,
      changed_blocks: [makeBlock(bMid, 'Middle', 2)],
      block_order: [b1, bMid, b2],
    }
    const afterNoop = applyDraftDelta(afterInsert!, noopMoveDelta)
    expect(afterNoop?.blocks.map((b) => b.id)).toEqual([b1, bMid, b2])
    expect(afterNoop?.rev).toBe(2)

    // Mismatched generation returns null to trigger full GET fallback
    const wrongGen = applyDraftDelta(afterNoop!, {
      ...noopMoveDelta,
      target: { artifact_id: ART_ID, generation: generateUuidV7() },
    })
    expect(wrongGen).toBeNull()
    const deletion: DraftDeltaView = {
      ...noopMoveDelta, from_rev: 2, rev: 3, changed_blocks: [], deleted_blocks: [bMid],
      block_order: [b1, b2],
    }
    expect(applyDraftDelta(afterNoop!, deletion)?.blocks.map(b => b.id)).toEqual([b1, b2])
    const malformed: DraftDeltaView[] = [
      { ...deletion, from_rev: 1 },
      { ...deletion, rev: 1 },
      { ...deletion, deleted_blocks: [] },
      { ...deletion, block_order: [b1, b1] },
      { ...deletion, deleted_blocks: [bMid, bMid] },
      { ...deletion, changed_blocks: [makeBlock(bMid, 'also reinserted', 3)] },
      { ...deletion, changed_blocks: [makeBlock(b2, 'future', 4)] },
      { ...deletion, changed_blocks: [{ ...makeBlock(b2, 'orphan', 3), parent: bMid }] },
      { ...deletion, changed_blocks: [{ ...makeBlock(b2, 'bad parent', 3), parent: b1 }] },
    ]
    for (const delta of malformed) expect(applyDraftDelta(afterNoop!, delta)).toBeNull()
    expect(afterNoop!.blocks.map(b => b.id)).toEqual([b1, bMid, b2])
    expect(decodeDraftReadView({ ...deletion, block_order: [b1, null, b2] })).toBeNull()
    expect(decodeDraftReadView({ ...deletion, deleted_blocks: [false] })).toBeNull()
    expect(decodeDraftReadView({ ...deletion, block_order: [b1, b2, bMid] })).toBeNull()
    expect(decodeDraftReadView({ ...deletion, block_order: [b1, b2, b1] })).toBeNull()
    expect(decodeDraftReadView({ ...deletion, from_rev: 4 })).toBeNull()
  })

  it('matches Artifact_draft SSE invalidation frames strictly by artifact id', () => {
    const matching = {
      id: '1',
      event: 'workspace_dataset_changed',
      raw: '{}',
      data: { topic: 'artifact_draft', scope: ['artifact', ART_ID] },
    }
    const otherArtifact = {
      id: '2',
      event: 'workspace_dataset_changed',
      raw: '{}',
      data: { topic: 'artifact_draft', scope: ['artifact', `artifact-${'b'.repeat(32)}`] },
    }
    const otherTopic = {
      id: '3',
      event: 'workspace_dataset_changed',
      raw: '{}',
      data: { topic: 'published_artifacts', scope: 'workspace' },
    }
    expect(isArtifactDraftInvalidation(matching, ART_ID)).toBe(true)
    expect(isArtifactDraftInvalidation(otherArtifact, ART_ID)).toBe(false)
    expect(isArtifactDraftInvalidation(otherTopic, ART_ID)).toBe(false)
  })

  it('confirms each inserted or updated body, including nested fields and actual intervening merges', async () => {
    const id = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: generateUuidV7() }
    const a = [{ kind: 'text', text: 'alpha' }] as const
    const b = [{ kind: 'text', text: 'beta' }] as const
    const attachment = 'att_' + '1'.repeat(64)
    const cases: [unknown, DraftBlockBody, DraftBlockBody][] = [
      [{ kind: 'paragraph', text: 'hello @desk' },
        { kind: 'paragraph', text: [{ kind: 'text', text: 'hello ' }, { kind: 'mention', keeper: 'desk' }] },
        { kind: 'paragraph', text: [{ kind: 'mention', keeper: 'other' }] }],
      [{ kind: 'heading', level: 'h1', text: 'alpha' }, { kind: 'heading', level: 'h1', text: a },
        { kind: 'heading', level: 'h2', text: a }],
      [{ kind: 'quote', text: [{ kind: 'text', text: 'al' }, { kind: 'text', text: 'pha' }] },
        { kind: 'quote', text: a }, { kind: 'quote', text: b }],
      [{ kind: 'bullets', items: ['alpha', 'beta'] }, { kind: 'bullets', items: [a, b] }, { kind: 'bullets', items: [b, a] }],
      [{ kind: 'numbered', items: ['alpha'] }, { kind: 'numbered', items: [a] }, { kind: 'bullets', items: [a] }],
      [{ kind: 'table', header: ['alpha'], rows: [['beta']] },
        { kind: 'table', header: [a], rows: [[b]] }, { kind: 'table', header: [a], rows: [[a]] }],
      [{ kind: 'checklist', items: [{ checked: false, text: 'alpha' }] },
        { kind: 'checklist', items: [{ checked: false, text: a }] }, { kind: 'checklist', items: [{ checked: true, text: a }] }],
      [{ kind: 'toggle', summary: 'alpha' }, { kind: 'toggle', summary: a }, { kind: 'toggle', summary: b }],
      [{ kind: 'code', text: 'alpha', language: 'ocaml' }, { kind: 'code', text: 'alpha', language: 'ocaml' },
        { kind: 'code', text: 'alpha', language: 'txt' }],
      [{ kind: 'callout', tone: 'note', text: 'alpha' }, { kind: 'callout', tone: 'note', text: a }, { kind: 'callout', tone: 'decision', text: a }],
      [{ kind: 'media', attachment, caption: 'alpha' }, { kind: 'media', attachment, caption: a }, { kind: 'media', attachment, caption: b }],
      [{ kind: 'youtube', id: 'abcdefghijk', start_sec: 2 }, { kind: 'youtube', id: 'abcdefghijk', start_sec: 2 },
        { kind: 'youtube', id: 'abcdefghijk', start_sec: 20 }],
      [{ kind: 'math', text: 'x' }, { kind: 'math', text: 'x' }, { kind: 'math', text: 'y' }],
      [{ kind: 'divider' }, { kind: 'divider' }, { kind: 'paragraph', text: [] }],
    ]
    const save = async (ops: DraftAuthorOp[], body: DraftBlockBody, rev = 2, merged: string[] = []) => {
      const request = generateUuidV7()
      vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => Response.json({
        status: 'saved', target, expected: 1, request, next_request_id: generateUuidV7(), rev, merged,
        blocks: [{ ...makeBlock(id, '', rev), body }],
      })))
      const answer = await saveArtifactDraft(ART_ID, { target, request, expected: 1, ops })
      return answer.ok && answer.value.status === 'saved'
    }
    try {
      for (const [body, kept, different] of cases) {
        const insert: DraftAuthorOp = { op: 'insert', id, body, at: { parent: null, after: null } }
        expect(await save([insert], kept), kept.kind).toBe(true)
        expect(await save([insert], different), kept.kind).toBe(false)
      }
      const update: DraftAuthorOp = { op: 'update', id, body: { kind: 'paragraph', text: 'alpha' } }
      const merged: DraftBlockBody = { kind: 'paragraph', text: b }
      expect(await save([update], merged, 3)).toBe(false)
      expect(await save([update], merged, 2, [id])).toBe(false)
      expect(await save([update], merged, 3, [id])).toBe(true)
      const insert: DraftAuthorOp = { op: 'insert', id, body: { kind: 'divider' }, at: { parent: null, after: null } }
      expect(await save([insert, update], merged, 3, [id])).toBe(false)
      expect(await save([insert, update], { kind: 'paragraph', text: a })).toBe(true)
    } finally {
      vi.unstubAllGlobals()
    }
  })

  it('decodes conflict save results with diff3 hunks and resolves choices cleanly', () => {
    const b1 = generateUuidV7()
    const b2 = generateUuidV7()
    const decoded = decodeDraftSaveResult({
      status: 'conflict',
      current_rev: 3,
      conflicts: [
        {
          block: b2,
          reason: {
            kind: 'overlap',
            hunks: [
              { kind: 'same', lines: ['header'] },
              { kind: 'changed', base: ['orig'], ours: ['mine'], theirs: ['theirs'] },
            ],
          },
        },
      ],
      merged: [makeBlock(b1, 'merged line', 3)],
    })
    expect(decoded?.status).toBe('conflict')
    if (decoded?.status === 'conflict') {
      expect(decoded.merged).toHaveLength(1)
      const reason = decoded.conflicts[0]!.reason
      expect(reason.kind).toBe('overlap')
      if (reason.kind === 'overlap') {
        expect(resolveDiff3Hunks(reason.hunks, { 1: 'ours' })).toBe('header\nmine')
        expect(resolveDiff3Hunks(reason.hunks, { 1: 'theirs' })).toBe('header\ntheirs')
        expect(resolveDiff3Hunks(reason.hunks, { 1: 'both' })).toBe('header\nmine\ntheirs')
        expect(resolveDiff3Hunks(reason.hunks, { 1: 'base' })).toBe('header\norig')
      }
    }
  })

  it('rejects malformed draft read payloads and unknown thread/mention enums strictly', () => {
    expect(decodeDraftReadView({ mode: 'full', blocks: 'not-an-array' })).toBeNull()
    const baseView = {
      mode: 'full',
      target: { artifact_id: ART_ID, generation: generateUuidV7() },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 1,
      blocks: [],
      content: '',
      next_request_id: '01950000-0000-7000-8000-000000000001',
    }
    const baseThread = {
      id: 't1',
      anchor: { block: 'b1', quote: 'hi', prefix: '', suffix: '' },
      anchor_state: { state: 'anchored', start: 0, stop: 2 },
      author: 'operator',
      created_at: '2026-12-01T00:00:00Z',
      body: [{ kind: 'text', text: 'note' }],
      mentions: [],
      proposal: null,
      proposal_status: 'none',
      applied_revision: null,
      status: 'open',
      replies: [],
      answers: [],
    }
    expect(decodeDraftReadView({ ...baseView, threads: [baseThread] })).not.toBeNull()
    const full = { ...baseView, threads: [] }
    expect(decodeDraftReadView({ ...full, mode: 'unrecognized' })).toBeNull()
    expect(decodeDraftReadView({ ...full, next_request_id: undefined })).toBeNull()
    expect(decodeDraftReadView({ ...full, content: null })).toBeNull()
    expect(decodeDraftReadView({ ...full, threads: {} })).toBeNull()
    const root = { ...makeBlock(generateUuidV7(), ''), body: { kind: 'toggle', summary: [] } }
    const child = { ...root, id: generateUuidV7(), parent: root.id }
    expect(decodeDraftReadView({ ...full, blocks: [root, child] })).not.toBeNull()
    expect(decodeDraftReadView({ ...full, blocks: [root, root] })).toBeNull()
    expect(decodeDraftReadView({ ...full, blocks: [child] })).toBeNull()
    expect(decodeDraftReadView({ ...full, blocks: [{ ...root, parent: child.id }, child] })).toBeNull()
    expect(
      decodeDraftReadView({
        ...baseView,
        threads: [{ ...baseThread, anchor_state: { state: 'unknown_state' } }],
      }),
    ).toBeNull()
    expect(
      decodeDraftReadView({
        ...baseView,
        threads: [{ ...baseThread, proposal_status: 'mystery' }],
      }),
    ).toBeNull()
    expect(
      decodeDraftReadView({
        ...baseView,
        threads: [{ ...baseThread, status: 'archived' }],
      }),
    ).toBeNull()
    expect(
      decodeDraftReadView({
        ...baseView,
        threads: [
          {
            ...baseThread,
            mentions: [
              { keeper: 'architect', request_id: 'r1', delivery: { kind: 'bogus_status' } },
            ],
          },
        ],
      }),
    ).toBeNull()
  })

  it('strips :::toggle fence during conflict roundtrip and matches anchor source', () => {
    const toggleBody = { kind: 'toggle' as const, summary: [{ kind: 'text' as const, text: 'Architecture' }] }
    expect(renderDraftBlockAnchorSource(toggleBody)).toBe(':::toggle Architecture\n:::')
    expect(validateAndBuildAuthorBodyPayload(toggleBody, ':::toggle Revised summary\n:::')).toEqual({
      ok: true,
      value: {
        kind: 'toggle',
        summary: 'Revised summary',
      },
    })
    expect(validateAndBuildAuthorBodyPayload(toggleBody, 'Line one\nLine two')).toEqual({
      ok: true,
      value: {
        kind: 'toggle',
        summary: 'Line one Line two',
      },
    })
  })

  it('fails closed on invalid non-null optional block fields and malformed merged entries', () => {
    expect(decodeDraftBlockBody({ kind: 'code', language: 123, text: 'x' })).toBeNull()
    expect(decodeDraftBlockBody({ kind: 'youtube', id: 'abc', start_sec: '10' })).toBeNull()
    expect(
      decodeDraftBlock({
        id: generateUuidV7(),
        parent: 42,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'ok' }] },
        rev: 1,
        edited_by: 'op',
        edited_at: '2026-12-01T00:00:00Z',
      }),
    ).toBeNull()
    expect(
      decodeDraftSaveResult({
        status: 'saved',
        target: { artifact_id: ART_ID, generation: generateUuidV7() },
        expected: 1, request: generateUuidV7(), next_request_id: generateUuidV7(),
        rev: 2,
        blocks: [],
        merged: [123],
      }),
    ).toBeNull()
    expect(
      decodeDraftSaveResult({
        status: 'conflict',
        current_rev: 2,
        conflicts: [],
        merged: [{ id: 'bad-block-missing-body' }],
      }),
    ).toBeNull()
  })

  it('losslessly roundtrips table pipes, backslashes, dash rows, and blank rows and rejects column mismatch', () => {
    const t = (text: string) => [{ kind: 'text' as const, text }]
    const tableBody = {
      kind: 'table' as const,
      header: [t('expr'), t('note')],
      rows: [
        [t('a|b'), t('keep me')],
        [t('-'), t('-')],
        [t(''), t('')],
        [t('c\\d'), t('e\\|f')],
      ],
    }
    const md = renderDraftBlockToMarkdown(tableBody)
    expect(md).toContain('a\\|b')
    const rebuilt = validateAndBuildAuthorBodyPayload(tableBody, md)
    expect(rebuilt.ok).toBe(true)
    if (rebuilt.ok) {
      expect(rebuilt.value).toEqual({
        kind: 'table',
        header: ['expr', 'note'],
        rows: [
          ['a|b', 'keep me'],
          ['-', '-'],
          ['', ''],
          ['c\\d', 'e\\|f'],
        ],
      })
    }

    const extraCol = validateAndBuildAuthorBodyPayload(
      tableBody,
      '| expr | note |\n| --- | --- |\n| one | two | three |',
    )
    expect(extraCol.ok).toBe(false)

    const missingCol = validateAndBuildAuthorBodyPayload(
      tableBody,
      '| expr | note |\n| --- | --- |\n| only-one |',
    )
    expect(missingCol.ok).toBe(false)
  })

  it('strictly decodes DraftExportReceipt and exports arrays on full and delta views', () => {
    expect(parseDraftExportFormat('docx')).toBe('docx')
    expect(parseDraftExportFormat('hwpx')).toBe('hwpx')
    expect(parseDraftExportFormat('rtf')).toBeNull()

    const attId = `att_${'c'.repeat(64)}`
    const receipt = {
      format: 'pdf',
      attachment: attId,
      draft_revision: 3,
      actor: 'operator',
      at: '2026-12-02T01:00:00Z',
    }
    expect(decodeDraftExportReceipt(receipt)).toEqual(receipt)
    expect(decodeDraftExportReceipt({ ...receipt, format: 'odt' })).toBeNull()
    expect(decodeDraftExportReceipt({ ...receipt, draft_revision: -1 })).toBeNull()

    const baseFull = {
      mode: 'full',
      target: { artifact_id: ART_ID, generation: generateUuidV7() },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: 3,
      blocks: [],
      content: '',
      threads: [],
      next_request_id: generateUuidV7(),
    }
    // Omitted exports defaults to [] for backwards compat with older mocks
    const decodedOmitted = decodeDraftReadView(baseFull)
    expect(decodedOmitted?.exports).toEqual([])
    // Present valid exports decoded strictly
    const decodedWithExports = decodeDraftReadView({ ...baseFull, exports: [receipt] })
    expect(decodedWithExports?.exports).toEqual([receipt])
    // Present malformed exports fails closed
    expect(decodeDraftReadView({ ...baseFull, exports: [{ format: 'invalid' }] })).toBeNull()
    expect(decodeDraftReadView({ ...baseFull, exports: 'not-array' })).toBeNull()

    // Delta preserves exports strictly as well
    const decodedDelta = decodeDraftReadView({
      mode: 'delta',
      target: baseFull.target,
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      from_rev: 2,
      rev: 3,
      changed_blocks: [],
      deleted_blocks: [],
      block_order: [],
      threads: [],
      exports: [receipt],
      next_request_id: generateUuidV7(),
    })
    expect(decodedDelta?.mode).toBe('delta')
    expect(decodedDelta?.exports).toEqual([receipt])
  })

  it('handles exportArtifactDraft success and all structured error codes', async () => {
    const gen = generateUuidV7()
    const target = { artifact_id: ART_ID, generation: gen }
    const attId = `att_${'f'.repeat(64)}`
    const receipt = {
      format: 'docx' as const,
      attachment: attId,
      draft_revision: 2,
      actor: 'operator',
      at: '2026-12-02T01:10:00Z',
    }
    const answer = (export_id: string) => ({
      status: 'exported', target, export_id, format: 'docx', draft_revision: 2,
      attachment: {
        id: attId, attachment_id: attId, sha256: 'f'.repeat(64), url: `/api/v1/attachments/${attId}`,
        mime_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        kind: 'document', bytes: 12345, filename: 'spec-r2.docx', width: null, height: null,
        created_at_unix: 1733101560, origin: 'tool_capture', retention: 'durable',
      },
      export: receipt, exports: [receipt],
    })
    const seen: string[] = []
    const replyWith = (change: (row: ReturnType<typeof answer>) => unknown, status = 201): typeof fetch =>
      vi.fn<typeof fetch>(async (_input, init) => {
        const { export_id } = JSON.parse(String(init?.body)) as { export_id: string }
        seen.push(export_id)
        return Response.json(change(answer(export_id)), { status })
      })
    const okFetch = replyWith(row => row)

    const exported = await exportArtifactDraft(
      ART_ID,
      { target, format: 'docx', draft_revision: 2 },
      { fetchImpl: okFetch },
    )
    expect(exported.ok).toBe(true)
    if (exported.ok) {
      expect(exported.value.status).toBe('exported')
      if (exported.value.status === 'exported') {
        expect(exported.value.attachment.attachment_id).toBe(attId)
        expect(exported.value.exports).toEqual([receipt])
      }
    }

    const attempts = [
      replyWith(row => row, 200),
      replyWith(row => ({ ...row, export_id: seen[0] })),
      replyWith(row => ({ ...row, target: { ...target, generation: generateUuidV7() } })),
      replyWith(row => ({ ...row, target: { ...target, artifact_id: `artifact-${'b'.repeat(32)}` } })),
      replyWith(row => ({ ...row, draft_revision: 1 })),
      replyWith(row => ({ ...row, format: 'pdf' })),
      replyWith(row => ({ ...row, attachment: { ...row.attachment, mime_type: 'application/pdf' } })),
      replyWith(row => ({ ...row, attachment: { ...row.attachment, url: '/api/v1/attachments/unrelated' } })),
      replyWith(row => ({ ...row, attachment: { ...row.attachment, sha256: 'a'.repeat(64) } })),
      replyWith(row => ({ ...row, export: { ...receipt, attachment: 'att_' + 'a'.repeat(64) } })),
      replyWith(row => ({ ...row, exports: [] })),
      replyWith(row => ({ ...row, exports: [receipt, { ...receipt, actor: 'someone else' }] })),
      replyWith(row => ({ ...row, error: 'not stored' })),
    ]
    for (const fetchImpl of attempts) {
      const result = await exportArtifactDraft(ART_ID, { target, format: 'docx', draft_revision: 2 }, { fetchImpl })
      expect(result.ok).toBe(false)
    }
    const opaque = await exportArtifactDraft(ART_ID, { target, format: 'docx', draft_revision: 2 }, {
      fetchImpl: replyWith(row => ({
        ...row, attachment: { ...row.attachment, mime_type: 'application/octet-stream', filename: 'capture.bin' },
      })),
    })
    expect(opaque).toMatchObject({ ok: true, value: { status: 'exported', export: receipt } })
    expect(new Set(seen).size).toBe(attempts.length + 2)

    const cases: Array<[number, Record<string, unknown>, string]> = [
      [422, { code: 'no_table', error: '표 블록이 없습니다' }, 'no_table'],
      [422, { code: 'unsupported_hwpx_export', error: 'HWPX 내보내기 미지원' }, 'unsupported_hwpx_export'],
      [422, { code: 'document_refused', error: '변환 거부됨' }, 'document_refused'],
      [503, { code: 'image_missing', error: '이미지 없음', setup_command: 'masc document-renderer-setup' }, 'image_missing'],
      [503, { code: 'renderer_unavailable', error: '렌더러 불가' }, 'renderer_unavailable'],
      [409, { code: 'draft_generation_changed', error: '세대 변경됨', target }, 'draft_generation_changed'],
    ]
    for (const [status, body, expectedStatus] of cases) {
      const errFetch = vi.fn<typeof fetch>(async () =>
        new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } }),
      )
      const res = await exportArtifactDraft(
        ART_ID,
        { target, format: 'xlsx', draft_revision: 2 },
        { fetchImpl: errFetch },
      )
      expect(res.ok).toBe(true)
      if (res.ok) {
        expect(res.value.status).toBe(expectedStatus)
        if (res.value.status === 'image_missing') {
          expect(res.value.setup_command).toBe('masc document-renderer-setup')
        }
      }
    }
  })

  it('handles importDocumentToArtifactDraft success and all structured error codes', async () => {
    const srcId = `att_${'e'.repeat(64)}`
    const newArtId = `artifact-${'7'.repeat(32)}`
    const gen = generateUuidV7()
    const b1 = generateUuidV7()

    const response = (import_id: string) => ({
      status: 'imported', import_id,
      source_attachment_id: srcId,
      source_format: 'hwpx',
      artifact: {
        id: newArtId,
        revision: 1,
        title: '가져온 기안서',
        summary: 'HWPX에서 가져옴',
        format: 'markdown',
        author: 'operator',
        created_at: '2026-12-02T01:20:00Z',
        body: { _blob: { sha256: '7'.repeat(64), bytes: 256 } },
        task_id: null,
        goal_id: null,
      },
      draft: {
        mode: 'full',
        target: { artifact_id: newArtId, generation: gen },
        base_publication: 1,
        base_sha256: '7'.repeat(64),
        rev: 0,
        blocks: [makeBlock(b1, '본문 내용')],
        content: '본문 내용',
        threads: [],
        exports: [],
        next_request_id: generateUuidV7(),
      },
    })
    const okFetch = vi.fn<typeof fetch>(async (_input, init) =>
      Response.json(response(JSON.parse(String(init?.body)).import_id), { status: 201 }))

    const imported = await importDocumentToArtifactDraft(
      { attachment_id: srcId, title: '가져온 기안서' },
      { fetchImpl: okFetch },
    )
    expect(imported.ok).toBe(true)
    if (imported.ok) {
      expect(imported.value.status).toBe('imported')
      if (imported.value.status === 'imported') {
        expect(imported.value.source_format).toBe('hwpx')
        expect(imported.value.artifact.id).toBe(newArtId)
        expect(imported.value.draft.blocks).toHaveLength(1)
      }
    }

    const wrongId = `artifact-${'4'.repeat(32)}`
    const faults: Array<(row: ReturnType<typeof response>) => unknown> = [
      row => ({ ...row, import_id: generateUuidV7() }),
      row => ({ ...row, source_attachment_id: 'att_' + 'c'.repeat(64) }),
      row => ({ ...row, artifact: { ...row.artifact, id: wrongId } }),
      row => ({ ...row, artifact: { ...row.artifact, author: null } }),
      row => ({ ...row, artifact: { ...row.artifact, format: 'html' } }),
      row => ({ ...row, artifact: { ...row.artifact, title: '다른 문서' } }),
      row => ({ ...row, draft: { ...row.draft, base_publication: 2 } }),
      row => ({ ...row, draft: { ...row.draft, base_sha256: 'a'.repeat(64) } }),
    ]
    for (const fault of faults) {
      const fetchImpl = vi.fn<typeof fetch>(async (_input, init) =>
        Response.json(fault(response(JSON.parse(String(init?.body)).import_id)), { status: 201 }))
      const refused = await importDocumentToArtifactDraft({ attachment_id: srcId, title: '가져온 기안서' }, { fetchImpl })
      expect(refused.ok).toBe(false)
      expect(fetchImpl).toHaveBeenCalledTimes(1)
    }
    for (const status of [200, 202, 503]) {
      const fetchImpl = vi.fn<typeof fetch>(async (_input, init) => {
        const source = response(JSON.parse(String(init?.body)).import_id)
        if (status !== 503) return Response.json(source, { status })
        return Response.json({
          ...source, code: 'draft_unavailable', import_status: 'published', error: 'failed to open draft',
          artifact_id: newArtId, revision: 1, source_attachment_id: 'att_' + '9'.repeat(64),
        }, { status })
      })
      expect((await importDocumentToArtifactDraft({ attachment_id: srcId }, { fetchImpl })).ok).toBe(false)
    }
    const never = vi.fn<typeof fetch>()
    expect((await importDocumentToArtifactDraft({ attachment_id: 'invalid' }, { fetchImpl: never })).ok).toBe(false)
    expect(never).not.toHaveBeenCalled()

    const errCases: Array<[number, Record<string, unknown>, string]> = [
      [404, { code: 'attachment_not_found', error: '첨부 없음' }, 'attachment_not_found'],
      [422, { code: 'unsupported_import_format', error: '미지원 형식' }, 'unsupported_import_format'],
      [422, { code: 'empty_document', error: '빈 문서' }, 'empty_document'],
      [422, { code: 'document_refused', error: '손상된 문서' }, 'document_refused'],
      [503, { code: 'image_missing', error: '변환기 없음', setup_command: 'masc document-renderer-setup' }, 'image_missing'],
      [503, { code: 'renderer_unavailable', error: '렌더러 불가' }, 'renderer_unavailable'],
    ]
    for (const [status, body, expectedStatus] of errCases) {
      const errFetch = vi.fn<typeof fetch>(async () =>
        new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } }),
      )
      const res = await importDocumentToArtifactDraft({ attachment_id: srcId }, { fetchImpl: errFetch })
      expect(res.ok).toBe(true)
      if (res.ok) {
        expect(res.value.status).toBe(expectedStatus)
      }
    }
  })
})
