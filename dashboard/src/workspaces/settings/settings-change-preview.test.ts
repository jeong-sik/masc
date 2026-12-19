import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import type { ConfigFieldSpec as ConfigField } from '../../api/config-schema'
import { html } from '../../lib/html'
import { ChangeCards, changeValueText, numberAfterSave, variableAfterSave } from './settings-change-preview'

afterEach(cleanup)

function field(overrides: Partial<ConfigField>): ConfigField {
  return {
    table: 'server',
    key: 'k',
    full_key: 'server.k',
    env: null,
    entity: null,
    kind: { type: 'string' },
    current_value: null,
    default_value: null,
    provenance: 'default',
    value_state: 'inherited',
    shipped_value: null,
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

describe('ChangeCards', () => {
  const change = { table: 'heartbeat', key: 'interval_sec', op: 'set' as const, value: 600 }
  const envSet = (precedence: 'env_over_file' | 'file_over_env') => field({
    table: 'heartbeat',
    key: 'interval_sec',
    full_key: 'heartbeat.interval_sec',
    env: { name: 'MASC_KEEPALIVE_INTERVAL_SEC', precedence },
    kind: { type: 'integer', unit: null, range: { min: null, min_exclusive: false, max: null, max_exclusive: false } },
    current_value: 300,
    provenance: 'env_override',
  })

  it('says a variable that wins over the file keeps the value after a save', () => {
    const { container } = render(html`<${ChangeCards} changes=${[{ field: envSet('env_over_file'), change }]} />`)
    const note = container.querySelector('.set-change-note')
    expect(note?.textContent).toContain('MASC_KEEPALIVE_INTERVAL_SEC')
    expect(note?.textContent).toContain('파일만 바뀌고')
    expect(container.querySelector('.set-change-after')?.classList.contains('is-held')).toBe(true)
  })

  it('shows the change plainly when the file wins over the variable', () => {
    const { container } = render(html`<${ChangeCards} changes=${[{ field: envSet('file_over_env'), change }]} />`)
    expect(container.querySelector('.set-change-note')).toBeNull()
    expect(container.querySelector('.set-change-after')?.textContent).toContain('600')
  })
})

// imessage.poll_interval_sec reads IMESSAGE_POLL_INTERVAL_SEC only while the
// file lacks the key (file_over_env). The server sends the variable's value
// only then, so a key in the file hides whether the variable is set.
describe('numberAfterSave', () => {
  const env = { name: 'IMESSAGE_POLL_INTERVAL_SEC', precedence: 'file_over_env' as const }
  const poll = (overrides: Partial<ConfigField>) => field({
    table: 'imessage',
    key: 'poll_interval_sec',
    full_key: 'imessage.poll_interval_sec',
    kind: { type: 'float', unit: 'seconds_between', range: { min: 0.5, min_exclusive: false, max: 300, max_exclusive: false } },
    current_value: 5,
    default_value: 2,
    provenance: 'project',
    ...overrides,
  })
  const afterRemoval = (f: ConfigField) => numberAfterSave(variableAfterSave(f, true), 2, 5)

  it('knows no number after removing a key a variable may then decide', () => {
    expect(variableAfterSave(poll({ env }), true)).toEqual({ kind: 'if_set', env })
    expect(afterRemoval(poll({ env }))).toBeNull()
  })

  it('falls back to the default after removing a key no variable reads', () => {
    expect(afterRemoval(poll({ env: null }))).toBe(2)
  })

  it('keeps the variable value when the file already lacks the key', () => {
    expect(afterRemoval(poll({ env, provenance: 'env_override' }))).toBe(5)
    expect(afterRemoval(poll({ env, provenance: 'default', current_value: 2 }))).toBe(2)
  })

  it('uses the written number when the file writes a key that wins', () => {
    expect(numberAfterSave(variableAfterSave(poll({ env }), false), 10, 5)).toBe(10)
  })

  it('keeps the value a variable that wins over the file holds, whatever the save does', () => {
    const held = poll({ env: { name: 'X', precedence: 'env_over_file' }, provenance: 'env_override' })
    expect(numberAfterSave(variableAfterSave(held, false), 10, 5)).toBe(5)
    expect(numberAfterSave(variableAfterSave(held, true), 2, 5)).toBe(5)
  })

  it('names the variable on the card when a removal may hand the field to it', () => {
    const change = { table: 'imessage', key: 'poll_interval_sec', op: 'remove' as const }
    const { container } = render(html`<${ChangeCards} changes=${[{ field: poll({ env }), change }]} />`)
    expect(container.querySelector('.set-change-note')?.textContent).toContain(env.name)
    expect(container.querySelector('.set-change-after')?.classList.contains('is-held')).toBe(true)
  })
})
