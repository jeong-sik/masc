// @vitest-environment jsdom
import { render } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { checkOffer } from '../account/account-check-offer'
import { ProviderAccountList } from '../account/provider-account-list'
import { accountNumberWord } from '../provider-credentials/account-facts'
import type { MultiAccountIntegration, MultiAccountProviderAccount } from '../runtime/types'
import { decodePersonalProviderAccounts } from './personal-keepers-wire'
import { heldRuntime, menuChoices, runtimeList } from './personal-runtime-choices'
import { heldWords, menuWords } from './personal-runtime-words'

const CLAUDE: MultiAccountIntegration = {
  integration_id: 'claude_code',
  display_name: 'Claude Code',
  connect: ['login', 'key'],
  models: [{ model: 'sonnet', efforts: [], thinkingSwitch: false }],
  calls: 'allowed',
}

type RuntimeRow = Parameters<typeof decodePersonalProviderAccounts>[0]['runtimes'][number]

const runtime = (
  runtimeId: string,
  providerAccountId: string,
  model: string,
  asked: Partial<Pick<RuntimeRow, 'effort' | 'thinking' | 'unread'>> = {},
): RuntimeRow => ({ runtimeId, providerAccountId, model, effort: null, thinking: null, unread: null, ...asked })

describe('personal runtime choices', () => {
  it('offers only runtimes that can start, tells two of the same model apart, and keeps an unoffered held runtime as what it is', () => {
    const data = decodePersonalProviderAccounts({
      accounts: [
        { providerAccountId: 'pa-login', kind: 'LOGIN', integrationId: 'claude_code', blocked: null },
        { providerAccountId: 'pa-key', kind: 'KEY_READABLE', integrationId: 'claude_code', blocked: null },
        { providerAccountId: 'pa-nokey', kind: 'KEY_MISSING', integrationId: 'claude_code', blocked: null },
        { providerAccountId: 'pa-codex', kind: 'LOGIN', integrationId: 'codex', blocked: null },
      ],
      runtimes: [
        runtime('pa-login.sonnet', 'pa-login', 'sonnet'),
        runtime('pa-key.sonnet', 'pa-key', 'sonnet'),
        runtime('pa-login.gone', 'pa-login', 'gone', { unread: 'NOT_MATERIALIZED' }),
        runtime('pa-nokey.sonnet', 'pa-nokey', 'sonnet'),
        runtime('pa-codex.gpt', 'pa-codex', 'gpt'),
      ],
    })
    const list = runtimeList(data, [
      CLAUDE,
      { integration_id: 'codex', display_name: 'Codex', connect: ['login'], models: [{ model: 'gpt', efforts: [], thinkingSwitch: false }], calls: 'refused', refusal: 'native_unpublished' },
    ])
    const offered = menuChoices(list.menu)
    expect(offered.map((c) => c.runtimeId)).toEqual(['pa-login.sonnet', 'pa-key.sonnet'])
    expect(new Set(offered.map((c) => c.label)).size).toBe(offered.length)
    expect(offered.some((c) => c.label.includes('pa-') || c.label.includes('claude_code'))).toBe(false)

    expect(heldRuntime('pa-login.sonnet', list)).toMatchObject({ kind: 'offered' })
    expect(heldRuntime('pa-login.gone', list))
      .toMatchObject({ kind: 'not_offered', why: 'model_refused', label: expect.stringContaining('gone') })
    expect(heldRuntime('pa-nokey.sonnet', list)).toMatchObject({ kind: 'not_offered', why: 'key_missing' })
    expect(heldRuntime('pa-codex.gpt', list)).toMatchObject({ kind: 'not_offered', why: 'calls_refused' })
    expect(heldRuntime('pa-removed.sonnet', list)).toMatchObject({ kind: 'not_offered', why: 'not_listed' })
    expect(heldRuntime('pa-login.sonnet', runtimeList(null, null))).toMatchObject({ kind: 'not_offered', why: 'unchecked' })
    expect(heldRuntime(null, list)).toEqual({ kind: 'none' })
    // The hero and the roster read one set of words, so neither calls an unoffered runtime fine.
    expect(heldWords(heldRuntime('pa-login.gone', list)).tone).toBe('warn')
    expect(heldWords(heldRuntime('pa-login.sonnet', runtimeList(null, null))).tone).toBe('info')
  })

  it('tells the efforts of one model on one account apart', () => {
    const data = decodePersonalProviderAccounts({
      accounts: [{ providerAccountId: 'pa-login', kind: 'LOGIN', integrationId: 'claude_code', blocked: null }],
      runtimes: [
        runtime('pa-login.sonnet', 'pa-login', 'sonnet'),
        runtime('pa-login.sonnet-low', 'pa-login', 'sonnet', { effort: 'low' }),
        runtime('pa-login.sonnet-high', 'pa-login', 'sonnet', { effort: 'high' }),
        runtime('pa-login.sonnet-thinking', 'pa-login', 'sonnet', { thinking: true }),
        runtime('pa-login.sonnet-no-thinking', 'pa-login', 'sonnet', { thinking: false }),
      ],
    })
    const choices = menuChoices(runtimeList(data, [CLAUDE]).menu)
    expect(choices).toHaveLength(5)
    expect(new Set(choices.map(({ label }) => label)).size).toBe(choices.length)
  })

  it('numbers an account the same in the runtime select and on its Account row', () => {
    const accounts: readonly MultiAccountProviderAccount[] = [
      { provider_account_id: 'pa-a', kind: 'key', key: 'readable', integration_id: 'claude_code' },
      { provider_account_id: 'pa-b', kind: 'key', key: 'readable', integration_id: 'claude_code' },
      { provider_account_id: 'pa-c', kind: 'key', key: 'readable', integration_id: 'claude_code' },
    ]
    const data = decodePersonalProviderAccounts({
      accounts: [
        { providerAccountId: 'pa-a', kind: 'KEY_READABLE', integrationId: 'claude_code', blocked: null },
        { providerAccountId: 'pa-b', kind: 'KEY_READABLE', integrationId: 'claude_code', blocked: null },
        { providerAccountId: 'pa-c', kind: 'KEY_READABLE', integrationId: 'claude_code', blocked: null },
      ],
      runtimes: [
        runtime('pa-b.sonnet', 'pa-b', 'sonnet'),
        runtime('pa-a.sonnet', 'pa-a', 'sonnet'),
        runtime('pa-a.opus', 'pa-a', 'opus'),
        runtime('pa-c.opus', 'pa-c', 'opus'),
      ],
    })
    const labels = new Map(menuChoices(runtimeList(data, [CLAUDE]).menu).map((c) => [c.runtimeId, c.label]))
    expect(labels.get('pa-a.sonnet')).toContain(accountNumberWord(1))
    expect(labels.get('pa-a.opus')).toContain(accountNumberWord(1))
    expect(labels.get('pa-b.sonnet')).toContain(accountNumberWord(2))
    expect(labels.get('pa-c.opus')).toContain(accountNumberWord(3))

    const view = render(html`
      <${ProviderAccountList}
        accounts=${accounts}
        integrations=${[CLAUDE]}
        offerOf=${(id: string) => checkOffer(id, [CLAUDE])}
        onVerify=${() => undefined}
        onLogin=${() => undefined}
        onRemove=${() => undefined}
      />
    `)
    const rows = [...view.container.querySelectorAll('[data-testid="provider-account-row"]')]
    expect(rows).toHaveLength(accounts.length)
    rows.forEach((row, i) => expect(row.textContent).toContain(accountNumberWord(i + 1)))
    view.unmount()
  })

  it('says the runtime settings are unreadable, not that every runtime is broken, when the server cannot read them', () => {
    const accounts = [{ providerAccountId: 'pa-login', kind: 'LOGIN' as const, integrationId: 'claude_code', blocked: null }]
    const unread = (reason: 'CONFIGURATION_UNAVAILABLE' | 'NOT_MATERIALIZED') => runtimeList(decodePersonalProviderAccounts({
      accounts,
      runtimes: [runtime('pa-login.sonnet', 'pa-login', 'sonnet', { unread: reason })],
    }), null)

    const settings = unread('CONFIGURATION_UNAVAILABLE')
    expect(settings.menu).toEqual({ kind: 'empty', why: 'settings_unread' })
    expect(menuWords(settings.menu).connect).toBe(false)
    expect(heldRuntime('pa-login.sonnet', settings)).toMatchObject({ kind: 'not_offered', why: 'settings_unread' })

    const unmade = unread('NOT_MATERIALIZED')
    expect(unmade.menu).toEqual({ kind: 'empty', why: 'nothing_ready' })
    expect(menuWords(unmade.menu).connect).toBe(true)
    expect(heldWords(heldRuntime('pa-login.sonnet', settings)).reason)
      .not.toBe(heldWords(heldRuntime('pa-login.sonnet', unmade)).reason)
  })
})
