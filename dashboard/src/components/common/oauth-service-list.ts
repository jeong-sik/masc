import { useEffect, useId, useRef, useState, type KeyboardEvent, type ReactElement, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { IdentityMark } from './identity-mark'
import { RemoteMcpSetup } from './remote-mcp-setup'
import { ShellIcon } from '../../shell/icons'

interface Service {
  readonly provider: string
  readonly provider_label?: string
  readonly mcp_url?: string
  readonly keywords?: readonly string[]
  readonly enabled?: boolean
  readonly tools?: readonly string[]
  readonly attached?: boolean
  /** Every account holding a catalog; [attached] and [tools] are `default`'s. */
  readonly accounts?: readonly { readonly account: string; readonly problem?: string; readonly loginEndedAt?: number }[]
  readonly accounts_problem?: string
  readonly problem?: string
  readonly switch_problem?: string
}

interface Props<T extends Service> {
  readonly providers: readonly T[]
  readonly preferredProvider?: string
  readonly renderActions?: (provider: T) => ReactElement
  /** Drawn under the service's name and state, such as its accounts. */
  readonly renderDetail?: (provider: T) => ReactElement | null
}

/** Whether any account of the service is attached, `default` or another. */
export function heldUnderAnyAccount(service: Service): boolean {
  return service.attached === true || (service.accounts?.length ?? 0) > 0
}

/** Whether the service has an account other than `default`. */
export function hasOtherAccounts(service: Service): boolean {
  return (service.accounts ?? []).some(entry => entry.account !== DEFAULT_ACCOUNT)
}

// A connection that needs attention must remain visible even while the
// operator is searching for an unrelated service.
export function OAuthServiceList<T extends Service>({ providers, preferredProvider, renderActions, renderDetail }: Props<T>) {
  const [expanded, setExpanded] = useState(false)
  const [query, setQuery] = useState('')
  const toggle = useRef<HTMLButtonElement>(null)
  const search = useRef<HTMLInputElement>(null)
  const id = useId()
  const preferred = preferredProvider ? providers.find(p => p.provider === preferredProvider) : undefined
  const current: T[] = []
  const available: T[] = []
  for (const provider of providers) {
    if (provider === preferred) continue
    if (heldUnderAnyAccount(provider) || provider.problem || provider.switch_problem || provider.accounts_problem) {
      current.push(provider)
    }
    else available.push(provider)
  }
  useEffect(() => {
    if (available.length === 0) {
      setExpanded(false)
      setQuery('')
    }
  }, [available.length])
  // Every word typed must be found, as in Add connection: "구글 캘린더" finds
  // Google Calendar through its keywords, not only "google calendar".
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean)
  const matches = available.filter(p => {
    const words = [p.provider, p.provider_label ?? '', ...(p.keywords ?? [])].map(word => word.toLowerCase())
    return terms.every(term => words.some(word => word.includes(term)))
  })

  const renderRow = (prov: T) => html`
    <div key=${prov.provider} className="ap-service-row" role="group" aria-label=${prov.provider_label ?? prov.provider}>
      <div>
        <div className="identity-named">
          <${IdentityMark} providerId=${prov.provider} providerLabel=${prov.provider_label ?? prov.provider} />
          <div className="ap-service-name">${prov.provider_label ?? prov.provider}</div>
        </div>
        ${(heldUnderAnyAccount(prov) || prov.problem || prov.switch_problem || prov.accounts_problem) && html`
          <div className="ap-service-note">
            ${prov.problem || prov.switch_problem || prov.accounts_problem
              ? `⚠ ${prov.problem || prov.switch_problem || prov.accounts_problem}`
              : `${prov.enabled === false ? '꺼짐' : '연결됨'} · ${hasOtherAccounts(prov)
                ? `계정 ${prov.accounts?.length ?? 0}개`
                : `도구 ${prov.tools?.length ?? 0}개`}${(prov.accounts ?? []).some(entry => entry.problem !== undefined)
                ? ' · ⚠ 계정 확인 필요'
                : ''}${(prov.accounts ?? []).some(entry => entry.loginEndedAt !== undefined)
                ? ' · ⚠ 다시 로그인 필요'
                : ''}`}
          </div>
        `}
        ${renderDetail?.(prov)}
        ${renderActions && prov.mcp_url && html`
          <${RemoteMcpSetup} provider=${prov.provider} label=${prov.provider_label ?? prov.provider} url=${prov.mcp_url} />
        `}
      </div>
      ${renderActions?.(prov)}
    </div>
  `

  const onKeyDown = (event: KeyboardEvent) => {
    if (!isDismissEscape(event) || !isUnmodifiedKeyDown(event) || event.repeat) return
    event.preventDefault()
    event.stopPropagation()
    if (query) {
      setQuery('')
      search.current?.focus()
      return
    }
    setExpanded(false)
    toggle.current?.focus()
  }

  return html`
    ${preferred && renderRow(preferred)}
    ${current.map(renderRow)}
    ${available.length > 0 && html`
      <div className="ap-disclosure ap-service-picker">
        <button
          type="button"
          className="ap-disclosure-trigger"
          aria-expanded=${expanded}
          aria-controls=${id}
          ref=${toggle}
          onClick=${() => {
            setExpanded(!expanded)
            setQuery('')
          }}
        >
          미연결 서비스 (${available.length})
          <${ShellIcon} name="chevron" />
        </button>
        <div id=${id} hidden=${!expanded} onKeyDown=${onKeyDown}>
          ${expanded && html`
            <div className="ap-disclosure-body">
              <input
                ref=${search}
                type="search"
                className="ap-input"
                aria-label="미연결 서비스 검색"
                placeholder="서비스 이름 또는 ID"
                value=${query}
                onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)}
              />
              <span className="ap-service-note" role="status">
                ${terms.length > 0 && (matches.length ? `검색 결과 ${matches.length}개` : '일치하는 서비스가 없습니다.')}
              </span>
              ${matches.map(renderRow)}
            </div>
          `}
        </div>
      </div>
    `}
  `
}
