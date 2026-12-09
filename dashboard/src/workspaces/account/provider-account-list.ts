/**
 * The person's connected provider accounts, one row each. A login account
 * signs in again (Re-auth); a key account is removed and connected anew, so it
 * has no Re-auth. The server names every account's kind
 * (lib/auth_preview.ml, `provider_accounts`).
 */

import { html } from '../../lib/html'
import type { ReactElement } from 'react'
import type { MultiAccountProviderAccount } from '../runtime/types'

function accountStatusLabel(acc: MultiAccountProviderAccount): string {
  if (acc.removal) return `removal:${acc.removal}`
  if (acc.replacement) return `replacement:${acc.replacement}`
  if (acc.key) return `${acc.kind ?? 'key'} (${acc.key})`
  return acc.status ?? (acc.kind === 'login' ? 'login' : acc.verified ? 'verified' : 'active')
}

export interface ProviderAccountListProps {
  readonly accounts: readonly MultiAccountProviderAccount[]
  readonly onVerify: (integrationId: string, providerAccountId: string | undefined) => void
  readonly onLogin: (integrationId: string) => void
  readonly onRemove: (accountRef: string) => void
}

export function ProviderAccountList({ accounts, onVerify, onLogin, onRemove }: ProviderAccountListProps): ReactElement {
  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      ${accounts.map((acc, i) => {
        const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
        const ref = acc.provider_account_id ?? acc.account_ref ?? acc.id ?? pid
        return html`
          <div key=${ref} data-testid="provider-account-row" style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', flexWrap: 'wrap' }}>
            <div>
              <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${acc.display_name ?? acc.label ?? pid}</div>
              <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                ${ref} · ${accountStatusLabel(acc)}
              </div>
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
              <button type="button" className="btn-ghost" onClick=${() => onVerify(pid, acc.provider_account_id ?? acc.account_ref)}>검증</button>
              ${acc.kind === 'login' && html`
                <button type="button" className="btn-ghost" onClick=${() => onLogin(pid)}>Re-auth</button>
              `}
              ${acc.kind !== 'login' && html`
                <button type="button" className="btn-ghost" onClick=${() => onRemove(ref)} style=${{ color: 'var(--err-fg)' }}>제거</button>
              `}
            </div>
          </div>
        `
      })}
    </div>
  `
}
