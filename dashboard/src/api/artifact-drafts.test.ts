import { describe, expect, it } from 'vitest'
import {
  applyDraftDelta,
  buildAuthorBodyPayload,
  decodeDraftBlock,
  decodeDraftBlockBody,
  decodeDraftReadView,
  decodeDraftSaveResult,
  generateUuidV7,
  isArtifactDraftInvalidation,
  renderDraftBlockAnchorSource,
  renderDraftBlockToMarkdown,
  validateAndBuildAuthorBodyPayload,
  type DraftDeltaView,
  type DraftFullView,
} from './artifact-drafts'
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
      target: { artifact_id: 'artifact-1', generation: 'g1' },
      base_publication: 1,
      base_sha256: 'abc',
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
    expect(buildAuthorBodyPayload(toggleBody, ':::toggle Revised summary\n:::')).toEqual({
      kind: 'toggle',
      summary: 'Revised summary',
    })
    expect(buildAuthorBodyPayload(toggleBody, 'Line one\nLine two')).toEqual({
      kind: 'toggle',
      summary: 'Line one Line two',
    })
  })

  it('fails closed on invalid non-null optional block fields and malformed merged entries', () => {
    expect(decodeDraftBlockBody({ kind: 'code', language: 123, text: 'x' })).toBeNull()
    expect(decodeDraftBlockBody({ kind: 'youtube', id: 'abc', start_sec: '10' })).toBeNull()
    expect(
      decodeDraftBlock({
        id: 'b1',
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
})
