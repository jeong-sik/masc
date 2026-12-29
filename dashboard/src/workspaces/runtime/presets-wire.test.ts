import { describe, expect, it } from 'vitest'
import {
  decodePresetDeleted,
  decodePresetRestored,
  decodePresetSaved,
  isValidPresetName,
} from './presets-wire'
import { committedRuntime, manifest, restored } from './presets-wire.test-fixture'

describe('presets at the wire boundary', () => {
  it('refuses words it does not know', () => {
    expect(() => decodePresetRestored(restored('default', { status: 'partial' }))).toThrow()
  })

  it('reads a restore report, a committed runtime with its warnings included', () => {
    const plain = decodePresetRestored(restored('default'))
    expect(plain.report.runtime).toEqual({ status: 'unchanged' })
    expect(plain.report.instructions.skipped).toEqual([{ key: 'muse', reason: 'keeper TOML not found' }])
    const committed = decodePresetRestored(restored('default', committedRuntime)).report.runtime
    if (committed.status !== 'committed') throw new Error(`expected committed, got ${committed.status}`)
    expect(committed.commit).toEqual(committedRuntime.commit)
    expect(committed.commit.warnings).toEqual([{ code: 'runtime_config_lock_release_unconfirmed', detail: 'flock release returned EIO' }])
    expect(committed.exact_output_registry.status).toBe('unpublished')
  })

  it('rejects an incomplete commit and a contradictory runtime application receipt', () => {
    const { source_revision: _revision, ...withoutRevision } = committedRuntime.commit
    expect(() => decodePresetRestored(restored('default', {
      ...committedRuntime, commit: withoutRevision,
    }))).toThrow('report.runtime.commit')
    expect(() => decodePresetRestored(restored('default', {
      ...committedRuntime, exact_output_registry: { status: 'unpublished', requires_restart: true, reason: null },
    }))).toThrow('report.runtime.exact_output_registry')
  })

  it('reads the save and delete answers and refuses ok:false', () => {
    expect(decodePresetSaved({ ok: true, preset: manifest('night') }).preset.name).toBe('night')
    expect(decodePresetDeleted({ ok: true, deleted: 'night' }).deleted).toBe('night')
    expect(() => decodePresetSaved({ ok: false, error: 'preset night already exists' })).toThrow()
  })

  it('accepts the names the server accepts', () => {
    expect(['default', 'before-2026.10.07', '_autosave'].every(isValidPresetName)).toBe(true)
    expect(['', '.', '..', 'a b', 'a/b', '한글'].some(isValidPresetName)).toBe(false)
  })
})
