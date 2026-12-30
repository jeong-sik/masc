import { describe, expect, it } from 'vitest'
import { WireParseError } from '../../lib/wire-schema'
import {
  decodePresetDeleted,
  decodePresetRestored,
  decodePresetSaved,
  isValidPresetName,
} from './presets-wire'
import { committedRuntime, manifest, restored } from './presets-wire.test-fixture'

describe('presets at the wire boundary', () => {
  it('refuses words it does not know', () => {
    expect(() => decodePresetRestored('default', restored('default', { status: 'partial' }))).toThrow(WireParseError)
  })

  it('reads a restore report, a committed runtime with its warnings included', () => {
    const plain = decodePresetRestored('default', restored('default'))
    expect(plain.report.runtime).toEqual({ status: 'unchanged' })
    expect(plain.report.instructions.skipped).toEqual([{ key: 'muse', reason: 'keeper TOML not found' }])
    const committed = decodePresetRestored('default', restored('default', committedRuntime)).report.runtime
    if (committed.status !== 'committed') throw new Error(`expected committed, got ${committed.status}`)
    expect(committed.commit).toEqual(committedRuntime.commit)
    expect(committed.commit.warnings).toEqual([{ code: 'runtime_config_lock_release_unconfirmed', detail: 'flock release returned EIO' }])
    expect(committed.exact_output_registry.status).toBe('unpublished')
  })

  it('refuses to hide a commit, lost comments or a retained registry under unchanged', () => {
    for (const field of [
      { commit: committedRuntime.commit },
      { comments_lost: true },
      { exact_output_registry: committedRuntime.exact_output_registry },
    ]) {
      expect(() => decodePresetRestored('default', restored('default', {
        effect: 'runtime_commit', status: 'unchanged', ...field,
      }))).toThrow('report.runtime')
    }
    const withMetadata = { ...restored('default'), request_id: 'trace' }
    expect(decodePresetRestored('default', withMetadata).report.runtime).toEqual({ status: 'unchanged' })
  })

  it('rejects an incomplete commit and a contradictory runtime application receipt', () => {
    const { source_revision: _revision, ...withoutRevision } = committedRuntime.commit
    expect(() => decodePresetRestored('default', restored('default', {
      ...committedRuntime, commit: withoutRevision,
    }))).toThrow('report.runtime.commit')
    expect(() => decodePresetRestored('default', restored('default', {
      ...committedRuntime, exact_output_registry: { status: 'unpublished', requires_restart: true, reason: null },
    }))).toThrow('report.runtime.exact_output_registry')
  })

  it('reads the save and delete answers and refuses ok:false', () => {
    expect(decodePresetSaved('night', { ok: true, preset: manifest('night') }).preset.name).toBe('night')
    expect(decodePresetDeleted('night', { ok: true, deleted: 'night' }).deleted).toBe('night')
    expect(() => decodePresetSaved('night', { ok: false, error: 'preset night already exists' })).toThrow(WireParseError)
  })

  it('rejects mismatched receipts, inconsistent counts, missing backups and invalid effects', () => {
    expect(() => decodePresetSaved('other', { ok: true, preset: manifest('night') })).toThrow(WireParseError)
    expect(() => decodePresetSaved('night', { ok: true, preset: manifest('night', { override_count: 0 }) })).toThrow(WireParseError)
    expect(() => decodePresetDeleted('other', { ok: true, deleted: 'night' })).toThrow(WireParseError)
    expect(() => decodePresetDeleted('night', { ok: true, error: 'failed', deleted: 'night' })).toThrow(WireParseError)
    const original = restored('night')
    expect(() => decodePresetRestored('other', original)).toThrow(WireParseError)
    for (const change of [
      { autosave: undefined }, { autosave: ' ' }, { autosave: '../other' },
      { instructions: original.report.prompt_overrides },
      { prompt_overrides: { ...original.report.prompt_overrides, applied: [''] } },
      { runtime: { status: 'unchanged' } },
    ]) {
      expect(() => decodePresetRestored('night', { ok: true, report: { ...original.report, ...change } })).toThrow(WireParseError)
    }
  })

  it('accepts the names the server accepts', () => {
    expect(['default', 'before-2026.10.07', '_autosave'].every(isValidPresetName)).toBe(true)
    expect(['', '.', '..', 'a b', 'a/b', '한글'].some(isValidPresetName)).toBe(false)
  })
})
