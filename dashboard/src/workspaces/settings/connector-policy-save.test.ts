import { beforeEach, describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'

const { fetchSchema, postPatch } = vi.hoisted(() => ({ fetchSchema: vi.fn(), postPatch: vi.fn() }))

vi.mock('../../api/config-schema', () => ({ fetchConfigSchemaApi: fetchSchema, postConfigPatchApi: postPatch }))

import { saveTriggerPolicy } from './connector-policy-save'

const FILE = { ok: true, value: { file_sha256: 'sha-now' } }

beforeEach(() => {
  fetchSchema.mockReset().mockResolvedValue(FILE)
  postPatch.mockReset().mockResolvedValue({ ok: true, value: {} })
})

describe('saveTriggerPolicy', () => {
  it('writes the one key against the file as it is now and makes earlier reads old', async () => {
    const before = runtimeTomlSourceGeneration.peek()
    await saveTriggerPolicy('slack', 'mention_only')
    expect(postPatch).toHaveBeenCalledWith({
      target: 'runtime',
      expectedSha256: 'sha-now',
      dryRun: false,
      changes: [{ op: 'set_string', table: 'slack', key: 'trigger_policy', value: 'mention_only' }],
    })
    expect(runtimeTomlSourceGeneration.peek()).toBe(before + 1)
  })

  it('writes nothing after another workspace was opened', async () => {
    fetchSchema.mockImplementation(async () => {
      bumpSessionEpoch()
      return FILE
    })
    await expect(saveTriggerPolicy('discord', 'all')).rejects.toThrow()
    expect(postPatch).not.toHaveBeenCalled()
  })

  it('fails with what the server said when the write is refused', async () => {
    postPatch.mockResolvedValue({ ok: false, error: { kind: 'conflict_cas', message: 'the file changed' } })
    await expect(saveTriggerPolicy('slack', 'all')).rejects.toThrow('the file changed')
  })
})
