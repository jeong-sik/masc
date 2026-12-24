import { describe, expect, it } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { whenASaveApplies } from './settings-save-bar'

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
