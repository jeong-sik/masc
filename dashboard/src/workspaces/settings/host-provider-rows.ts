/**
 * The host's providers, one line each (Settings → Providers & Models). A
 * deployment lists dozens, and each used to be a card with three buttons.
 *
 * - The providers this server's runtime.toml declares come first. The ones
 *   it could add from the provider catalog or a MASC integration wait in a
 *   closed fold below them.
 * - A line says the name, the id and its credential, how many runtimes use
 *   it, and 「비활성」 only when it is off. It opens to the account line and
 *   the actions.
 * - The search narrows both lists by name or id. While it holds a word the
 *   matching undeclared providers show as a plain list, so the fold's own
 *   open state stays the user's.
 * - 「API 키」 shows where the server says it writes the key
 *   (`api_key_writable`): only a provider runtime.toml declares as HTTP. The
 *   server refuses a CLI provider, and an undeclared one has no provider
 *   table to write into.
 */

import { useId, useState, type ReactElement, type SyntheticEvent } from 'react'
import { ChevronRight } from 'lucide-react'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { formatAccountEmailEntry } from '../runtime/quota-rest-groups'
import type { SetupAccountEmail, SetupIntegration } from '../runtime/types'
import {
  addsAccount,
  addsHttpKeyProvider,
  canAddHttpCatalogModels,
  catalogProviderLabel,
  takesCliLogin,
} from './host-account-addition'
import type { HostKeyFormMode } from './host-key-form'
import './host-provider-rows.css'

/** The account line under a provider: its login email and the plan labels
 *  the client reports, or why the login file was not read. */
export function accountLine(row: SetupAccountEmail | undefined): string | null {
  return formatAccountEmailEntry(row)
}

type ProviderGroup = 'declared' | 'available'

function groupOf(row: SetupIntegration): ProviderGroup {
  switch (row.origin) {
    case 'runtime_config':
      return 'declared'
    case 'agent_core_catalog':
    case 'masc_integration':
      return 'available'
  }
}

function matches(row: SetupIntegration, words: readonly string[]): boolean {
  const haystack = `${row.display_name} ${row.id}`.toLowerCase()
  return words.every((word) => haystack.includes(word))
}

export interface HostProviderRowsProps {
  readonly integrations: readonly SetupIntegration[]
  readonly accountEmails: ReadonlyMap<string, SetupAccountEmail>
  readonly saving: boolean
  readonly addingAccount: boolean
  readonly onKey: (button: HTMLButtonElement, providerId: string, mode: HostKeyFormMode) => void
  readonly onLogin: (providerId: string) => void
  readonly onNavigate: (path: string) => void
}

export function HostProviderRows(props: HostProviderRowsProps): ReactElement {
  const [query, setQuery] = useState('')
  const [availableOpen, setAvailableOpen] = useState(false)
  const declaredHeading = useId()
  const availableHeading = useId()
  const words = query.trim().toLowerCase().split(/\s+/).filter((word) => word !== '')
  const searching = words.length > 0
  const declaredAll = props.integrations.filter((row) => groupOf(row) === 'declared')
  const availableAll = props.integrations.filter((row) => groupOf(row) === 'available')
  const declared = declaredAll.filter((row) => matches(row, words))
  const declaredOff = declared.filter((row) => row.enabled === false).length
  const available = availableAll.filter((row) => matches(row, words))
  const count = (found: number, total: number) => (searching ? `${found}/${total}` : `${total}`)

  const row = (integ: SetupIntegration) => {
    const account = accountLine(props.accountEmails.get(integ.id))
    const runtimes = integ.configured_runtime_ids?.length ?? 0
    const displayName = catalogProviderLabel(integ)
    const login = addsAccount(integ) ? '계정 추가' : 'CLI OAuth'
    const canConnectHttpKey = !integ.api_key_writable && addsHttpKeyProvider(integ)
    const canCliLogin = takesCliLogin(integ)
    const identity = `${integ.id} · ${integ.credential_kind ?? integ.protocol ?? '없음'}`
    return html`
      <li key=${integ.id}>
        <details className="set-provider-row" data-testid="host-provider-row">
          <summary>
            <${ChevronRight} className="set-provider-chevron" aria-hidden="true" />
            <span className="set-provider-name" title=${displayName}>${displayName}</span>
            <span className="set-provider-id mono">${identity}</span>
            ${account !== null && html`<span className="set-provider-account mono" title=${account}>${account}</span>`}
            ${runtimes > 0 && html`<span className="set-provider-runtimes">런타임 ${runtimes}개</span>`}
            ${integ.enabled === false && html`<span className="set-provider-off">비활성</span>`}
          </summary>
          <div className="set-provider-body" data-testid="host-provider-body">
            <div className="mono set-provider-identity">${identity}</div>
            ${account !== null && html`<div data-testid="provider-account-line" className="mono set-provider-account-full">${account}</div>`}
            <div className="set-provider-actions">
              ${integ.api_key_writable && html`
                <button type="button" className="btn-ghost" aria-label=${`API 키 · ${displayName} (${integ.id})`}
                  disabled=${props.saving} onClick=${(e: SyntheticEvent<HTMLButtonElement>) => props.onKey(e.currentTarget, integ.id, 'rotate_key')}>
                  API 키
                </button>
              `}
              ${canAddHttpCatalogModels(integ) && html`
                <button type="button" className="btn-ghost" aria-label=${`모델 추가 · ${displayName} (${integ.id})`}
                  data-testid=${`host-add-models-${integ.id}`}
                  disabled=${props.saving} onClick=${(e: SyntheticEvent<HTMLButtonElement>) => props.onKey(e.currentTarget, integ.id, 'add_models')}>
                  모델 추가
                </button>
              `}
              ${canConnectHttpKey && html`
                <button type="button" className="btn-ghost" aria-label=${`API 키로 연결 · ${displayName} (${integ.id})`}
                  data-testid=${`host-api-key-connect-${integ.id}`}
                  disabled=${props.saving} onClick=${(e: SyntheticEvent<HTMLButtonElement>) => props.onKey(e.currentTarget, integ.id, 'connect_new')}>
                  API 키로 연결
                </button>
              `}
              ${canCliLogin && html`
                <button type="button" className="btn-ghost" aria-label=${`${login} · ${displayName} (${integ.id})`}
                  disabled=${props.saving || props.addingAccount} data-testid=${`host-cli-oauth-${integ.id}`}
                  onClick=${() => props.onLogin(integ.id)}>
                  ${login}
                </button>
              `}
              <button type="button" className="btn-ghost" aria-label=${`Open Config Key · ${displayName} (${integ.id})`}
                onClick=${() => props.onNavigate(`${ROUTE.settings}?key=providers.${encodeURIComponent(integ.id)}`)}>
                Open Config Key
              </button>
            </div>
          </div>
        </details>
      </li>
    `
  }

  const list = (rows: readonly SetupIntegration[], none: string) => rows.length === 0
    ? html`<p className="set-provider-none">${none}</p>`
    : html`<ul className="set-provider-list">${rows.map(row)}</ul>`

  return html`
    <div className="set-providers">
      <input type="search" className="ap-input set-provider-search" aria-label="제공자 찾기" placeholder="이름이나 ID 로 찾기"
        value=${query} onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
      <section aria-labelledby=${declaredHeading} data-testid="host-provider-declared">
        <h4 id=${declaredHeading} className="set-provider-group">
          runtime.toml 에 선언된 제공자 ${count(declared.length, declaredAll.length)}개${declaredOff > 0 && ` · 비활성 ${declaredOff}개`}
        </h4>
        ${list(declared, searching ? '찾는 제공자가 없습니다.' : '선언된 제공자가 없습니다.')}
      </section>
      ${availableAll.length > 0 && (searching
        ? html`
          <section aria-labelledby=${availableHeading} data-testid="host-provider-available-found">
            <h4 id=${availableHeading} className="set-provider-group">
              더 연결할 수 있는 제공자 ${count(available.length, availableAll.length)}개
            </h4>
            ${list(available, '찾는 제공자가 없습니다.')}
          </section>
        `
        : html`
          <details className="set-provider-available" data-testid="host-provider-available" open=${availableOpen}
            onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => setAvailableOpen(e.currentTarget.open)}>
            <summary className="set-provider-group">
              <${ChevronRight} className="set-provider-chevron" aria-hidden="true" />
              더 연결할 수 있는 제공자 ${availableAll.length}개
            </summary>
            <ul className="set-provider-list">${availableAll.map(row)}</ul>
          </details>
        `)}
    </div>
  `
}
