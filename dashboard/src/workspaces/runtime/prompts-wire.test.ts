import { describe, expect, it } from 'vitest'
import { decodeOverrideApplied } from './prompts-wire'

describe('prompt catalog at the wire boundary', () => {
  it('reads the text in force after an override, with the curator refresh it queued', () => {
    const applied = decodeOverrideApplied({
      ok: true,
      message: 'Override saved for workspace_memory_curator',
      key: 'workspace_memory_curator',
      source: 'override',
      effective: '새 큐레이터 지침',
      curator_refresh: { status: 'unavailable', detail: 'curator lane is resting' },
    })
    expect(applied.curator_refresh).toEqual({ status: 'unavailable', detail: 'curator lane is resting' })
    expect(decodeOverrideApplied({ ...applied, curator_refresh: null }).curator_refresh).toBeNull()
    expect(() => decodeOverrideApplied({ ...applied, ok: false })).toThrow()
    expect(() => decodeOverrideApplied({ ...applied, curator_refresh: { status: 'later' } })).toThrow()
  })
})
