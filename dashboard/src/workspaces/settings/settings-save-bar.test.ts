import { describe, expect, it } from 'vitest'
import type { ConfigFieldSpec } from '../../api/config-schema'
import { whenASaveApplies } from './settings-save-bar'

const field = (reload_scope: ConfigFieldSpec['reload_scope'], writable = true): ConfigFieldSpec => ({
  table: 'server', key: 'port', full_key: 'server.port', env: null, kind: { type: 'string' },
  current_value: null, default_value: null, shipped_value: null, provenance: 'default', value_state: 'inherited',
  reload_scope, secret: false, writable, description: '', entity: null,
})

describe('what the save bar says before the first edit', () => {
  it('says when the server uses a save of the fields in view', () => {
    expect(whenASaveApplies([field('hot_reload')])).toBe('저장하면 적용됩니다.')
    expect(whenASaveApplies([field('restart_required')])).toBe('저장하고 서버를 다시 시작하면 적용됩니다.')
    expect(whenASaveApplies([field('restart_required'), field('hot_reload'), field('hot_reload')]))
      .toBe('저장하고 서버를 다시 시작하면 적용됩니다. 「저장하면 바로 적용」 표시가 있으면 다시 시작하지 않아도 됩니다.')
  })

  it('says nothing where no field can be edited', () => {
    expect(whenASaveApplies([])).toBeNull()
    expect(whenASaveApplies([field('hot_reload', false)])).toBeNull()
  })
})
