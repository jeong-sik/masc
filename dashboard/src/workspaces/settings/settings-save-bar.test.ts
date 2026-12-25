import { describe, expect, it } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import type { FieldChange } from './settings-change-preview'
import { whenASaveApplies, whenEditsApply } from './settings-save-bar'

const field = (reload_scope: ConfigFieldSpec['reload_scope'], writable = true): ConfigFieldSpec => ({
  table: 'server', key: 'port', full_key: 'server.port', env: null, kind: { type: 'string' },
  current_value: null, default_value: null, shipped_value: null, provenance: 'default', value_state: 'inherited',
  reload_scope, secret: false, writable, description: '', entity: null,
})

describe('what the save bar says before the first edit', () => {
  it('asks for a restart only where a field in view needs one', () => {
    expect(whenASaveApplies([field('hot_reload')])).not.toContain('masc restart')
    expect(whenASaveApplies([field('restart_required'), field('hot_reload')])).toContain('masc restart')
  })

  it('says nothing where no field can be edited', () => {
    expect(whenASaveApplies([])).toBeNull()
    expect(whenASaveApplies([field('hot_reload', false)])).toBeNull()
  })
})

describe('when the waiting edits are used', () => {
  const edit = (spec: ConfigFieldSpec): FieldChange => ({ field: spec, change: { op: 'set_string', table: spec.table, key: spec.key, value: 'x' } })

  it('counts apart the ones a save puts to use, the ones that wait for a restart, and the ones a variable holds', () => {
    const held: ConfigFieldSpec = { ...field('hot_reload'), env: { name: 'MASC_PORT', precedence: 'env_over_file' }, provenance: 'env_override' }
    expect(whenEditsApply([field('hot_reload'), field('restart_required'), held, field('hot_reload')].map(edit)))
      .toEqual({ onSave: 2, afterRestart: 1, held: 1 })
  })
})
