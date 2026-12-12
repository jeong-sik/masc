import { useId, useRef, useState, type KeyboardEvent, type ReactElement, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { IdentityMark } from '../../components/common/identity-mark'
import { ShellIcon } from '../../shell/icons'
import type { KeeperAttachedProvider } from './types'

interface Props {
  readonly providers: readonly KeeperAttachedProvider[]
  readonly renderActions?: (provider: KeeperAttachedProvider) => ReactElement
}

// A connection that needs attention must remain visible even while the
// operator is searching for an unrelated service.
export function KeeperProviderList({ providers, renderActions }: Props) {
  const [expanded, setExpanded] = useState(false)
  const [query, setQuery] = useState('')
  const toggle = useRef<HTMLButtonElement>(null)
  const id = useId()
  const current: KeeperAttachedProvider[] = []
  const available: KeeperAttachedProvider[] = []
  for (const provider of providers) {
    if (provider.attached || provider.problem || provider.switch_problem) current.push(provider)
    else available.push(provider)
  }
  const term = query.trim().toLowerCase()
  const matches = term
    ? available.filter(p => p.provider_label.toLowerCase().includes(term) || p.provider.toLowerCase().includes(term))
    : available

  const renderRow = (prov: KeeperAttachedProvider) => html`
    <div key=${prov.provider} className="kp-field-row" role="group" aria-label=${prov.provider_label}>
      <div>
        <div className="identity-named">
          <${IdentityMark} providerId=${prov.provider} providerLabel=${prov.provider_label} />
          <div className="kp-roster-name">${prov.provider_label}</div>
        </div>
        ${(prov.attached || prov.problem || prov.switch_problem) && html`
          <div className="kp-service-note">
            ${prov.problem || prov.switch_problem
              ? `⚠ ${prov.problem || prov.switch_problem}`
              : `${prov.enabled === false ? '꺼짐' : '연결됨'} · 도구 ${prov.tools?.length ?? 0}개`}
          </div>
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
      return
    }
    setExpanded(false)
    toggle.current?.focus()
  }

  return html`
    ${current.map(renderRow)}
    ${available.length > 0 && html`
      <div className="ap-disclosure kp-service-picker">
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
                type="search"
                className="kp-input"
                aria-label="미연결 서비스 검색"
                placeholder="서비스 이름 또는 ID"
                value=${query}
                onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)}
              />
              <span className="kp-roster-sub" role="status">
                ${term && (matches.length ? `검색 결과 ${matches.length}개` : '일치하는 서비스가 없습니다.')}
              </span>
              ${matches.map(renderRow)}
            </div>
          `}
        </div>
      </div>
    `}
  `
}
