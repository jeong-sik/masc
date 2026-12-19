import { describe, expect, it } from 'vitest'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { changeValueText } from './settings-change-preview'

function field(overrides: Partial<ConfigField>): ConfigField {
  return {
    table: 'server',
    key: 'k',
    full_key: 'server.k',
    kind: { type: 'string' },
    current_value: null,
    default_value: null,
    provenance: 'default',
    value_state: 'inherited',
    reload_scope: 'hot_reload',
    secret: false,
    writable: true,
    description: '',
    ...overrides,
  }
}

describe('changeValueText', () => {
  const secret = field({ kind: { type: 'secret' }, secret: true })

  it('reads a stored secret from its configured flag and never shows it', () => {
    const unset = { kind: 'secret_state', configured: false, masked: '', source: 'unset' }
    const set = { kind: 'secret_state', configured: true, masked: 'sk-…9f', source: 'file' }
    expect(changeValueText(secret, unset)).toBe('비어 있음')
    expect(changeValueText(secret, set)).toBe('••••••••')
    expect(changeValueText(secret, set)).not.toContain('9f')
  })

  it('masks a secret typed but not saved, and calls a blank one empty', () => {
    expect(changeValueText(secret, 'sk-new-value')).toBe('••••••••')
    expect(changeValueText(secret, '')).toBe('비어 있음')
  })

  it('names a switch, an empty value and a list in words', () => {
    const plain = field({})
    expect(changeValueText(plain, true)).toBe('켜짐')
    expect(changeValueText(plain, false)).toBe('꺼짐')
    expect(changeValueText(plain, null)).toBe('비어 있음')
    expect(changeValueText(plain, [])).toBe('비어 있음')
    expect(changeValueText(plain, ['a', 'b'])).toBe('a, b')
  })
})
