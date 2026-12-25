import { describe, expect, it } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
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
  it('counts the ones a save puts to use apart from the ones that wait for a restart', () => {
    expect(whenEditsApply([field('hot_reload'), field('restart_required'), field('hot_reload')])).toEqual({ onSave: 2, afterRestart: 1 })
  })

  it('does not say while one edit is no longer a known setting', () => {
    expect(whenEditsApply([field('restart_required'), undefined])).toBeNull()
  })
})
