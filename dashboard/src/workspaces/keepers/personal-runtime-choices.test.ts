import { describe, expect, it } from 'vitest'
import { decodePersonalProviderAccounts } from './personal-keepers-wire'
import { heldRuntime, offeredRuntimes, providerNamesOf } from './personal-runtime-choices'

const data = decodePersonalProviderAccounts({
  provider_accounts: [
    { provider_account_id: 'pa-login', kind: 'login', integration_id: 'claude_code' },
    { provider_account_id: 'pa-key', kind: 'key', key: 'readable', integration_id: 'claude_code' },
  ],
  runtimes: [
    { runtime_id: 'pa-login.sonnet', provider_account_id: 'pa-login', model: 'sonnet' },
    { runtime_id: 'pa-key.sonnet', provider_account_id: 'pa-key', model: 'sonnet' },
    { runtime_id: 'pa-login.gone', provider_account_id: 'pa-login', model: null, unread: 'model_not_bound' },
  ],
})
const names = providerNamesOf([
  { integration_id: 'claude_code', display_name: 'Claude Code', connect: ['login', 'key'], models: ['sonnet'] },
])

describe('personal runtime choices', () => {
  it('offers only runtimes with a model, tells two of the same model apart, and keeps an unoffered held runtime as what it is', () => {
    const offered = offeredRuntimes(data, names)
    expect(offered.map((c) => c.runtimeId)).toEqual(['pa-login.sonnet', 'pa-key.sonnet'])
    expect(new Set(offered.map((c) => c.label)).size).toBe(offered.length)
    expect(offered.some((c) => c.label.includes('pa-') || c.label.includes('claude_code'))).toBe(false)

    expect(heldRuntime('pa-login.sonnet', data, offered, names)).toMatchObject({ kind: 'offered' })
    expect(heldRuntime('pa-login.gone', data, offered, names))
      .toEqual({ kind: 'model_unknown', runtimeId: 'pa-login.gone', provider: 'Claude Code' })
    expect(heldRuntime('pa-removed.sonnet', data, offered, names)).toEqual({ kind: 'not_listed', runtimeId: 'pa-removed.sonnet' })
    expect(heldRuntime('pa-login.sonnet', null, [], names)).toEqual({ kind: 'unread' })
    expect(heldRuntime(null, data, offered, names)).toEqual({ kind: 'none' })
  })
})
