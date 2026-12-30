import { useEffect, useId, useRef, useState, type KeyboardEvent, type ReactElement, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { categoryName, groupByCategory, type ServiceCategory } from '../../lib/service-category'
import { isMobileViewport } from '../../shell/shell-state'
import { LinkedItemAbsent, MasterDetail } from '../primitives/master-detail'
import { IdentityMark } from './identity-mark'
import { RemoteMcpSetup } from './remote-mcp-setup'
import './oauth-service-list.css'

interface Service {
  readonly provider: string
  readonly provider_label?: string
  readonly mcp_url?: string
  readonly keywords?: readonly string[]
  readonly category?: ServiceCategory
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
  /** The service a link to this screen names. */
  readonly preferredProvider?: string
  /** A new object each time a link is followed, so that the same link opens its service again. */
  readonly linkRequest?: object
  /** The service that was shown before the list was last taken off the screen. */
  readonly lastProvider?: string
  readonly onPick?: (provider: string) => void
  /** Beside the service's name: whether the Keeper uses it. */
  readonly renderSwitch?: (provider: T) => ReactElement | null
  /** Without it the services are only shown, and none can be added. */
  readonly renderActions?: (provider: T) => ReactElement
  /** Drawn under the actions, such as the form of its app and its accounts. */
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

type Standing = 'attention' | 'on' | 'off' | 'available'

/** How a service stands: in a word or two for its row, and in full beside its name. */
function standingOf(service: Service): { readonly kind: Standing; readonly brief: string; readonly text: string } {
  const accounts = service.accounts ?? []
  const problem = service.problem || service.switch_problem || service.accounts_problem
  if (problem) return { kind: 'attention', brief: '확인 필요', text: `⚠ ${problem}` }
  if (!heldUnderAnyAccount(service)) return { kind: 'available', brief: '', text: '' }
  const count = hasOtherAccounts(service) ? `계정 ${accounts.length}개` : `도구 ${service.tools?.length ?? 0}개`
  const off = service.enabled === false
  const held = `${off ? '꺼짐' : '연결됨'} · ${count}`
  const ended = accounts.some(entry => entry.loginEndedAt !== undefined)
  const unread = accounts.some(entry => entry.problem !== undefined)
  if (ended || unread) {
    return {
      kind: 'attention',
      brief: ended ? '다시 로그인' : '계정 확인',
      text: `${held}${unread ? ' · ⚠ 계정 확인 필요' : ''}${ended ? ' · ⚠ 다시 로그인 필요' : ''}`,
    }
  }
  return { kind: off ? 'off' : 'on', brief: off ? '꺼짐' : count, text: held }
}

const labelOf = (service: Service): string => service.provider_label ?? service.provider

/** The pick that shows what can be added. No provider id has this character. */
const ADD = '+'

/**
 * The services of a Keeper as a list beside the one that is picked from it. What needs a person comes first. The
 * services that are not connected stand behind one button, to be searched.
 */
export function OAuthServiceList<T extends Service>(props: Props<T>) {
  const { providers, preferredProvider, linkRequest, renderActions } = props
  const attention: T[] = []
  const connected: T[] = []
  const available: T[] = []
  for (const provider of providers) {
    const { kind } = standingOf(provider)
    const place = kind === 'attention' ? attention : kind === 'available' ? available : connected
    place.push(provider)
  }
  const canAdd = renderActions !== undefined && available.length > 0
  const named = (id: string | undefined) => providers.find(entry => entry.provider === id)
  const first = attention[0] ?? connected[0]

  // Picked once and kept: a login that works again leaves 「확인 필요」, and the reader stays with it.
  const [picked, setPicked] = useState<string>(() =>
    preferredProvider ?? (named(props.lastProvider) ?? first)?.provider ?? ADD)
  const [followed, setFollowed] = useState({ preferredProvider, linkRequest })
  if (followed.preferredProvider !== preferredProvider || followed.linkRequest !== linkRequest) {
    setFollowed({ preferredProvider, linkRequest })
    if (preferredProvider !== undefined) setPicked(preferredProvider)
  }
  const pick = (provider: string) => {
    setPicked(provider)
    props.onPick?.(provider)
  }
  /** What a link names and the list does not hold. No other service is opened in its place. */
  const absent = picked === preferredProvider && named(picked) === undefined ? picked : undefined
  const shown = named(picked) ?? (absent !== undefined || (picked === ADD && canAdd) ? undefined : first)
  const adding = shown === undefined && absent === undefined && canAdd

  const [query, setQuery] = useState('')
  const search = useRef<HTMLInputElement>(null)
  const searchNext = useRef(false)
  const headingId = useId()
  useEffect(() => {
    if (!searchNext.current) return
    searchNext.current = false
    search.current?.focus()
  }, [picked])
  const add = () => {
    // A phone would cover the services with its keyboard.
    if (!isMobileViewport.peek()) {
      if (adding) search.current?.focus()
      else searchNext.current = true
    }
    setPicked(ADD)
  }

  // Every word typed must be found, as in Add connection: "구글 캘린더" finds
  // Google Calendar through its keywords, not only "google calendar". The name of a group finds the whole group.
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean)
  const matches = available.filter(entry => {
    const words = [
      entry.provider, entry.provider_label ?? '', ...(entry.keywords ?? []), entry.category ? categoryName(entry.category) : '',
    ].map(word => word.toLowerCase())
    return terms.every(term => words.some(word => word.includes(term)))
  })

  const row = (service: T) => {
    const { kind, brief } = standingOf(service)
    return html`
      <li key=${service.provider}>
        <button type="button" className="ap-service-item" data-opens-detail data-standing=${kind}
          aria-current=${service === shown ? 'true' : undefined}
          onClick=${() => pick(service.provider)}>
          <${IdentityMark} brand providerId=${service.provider} providerLabel=${labelOf(service)} />
          <span className="ap-service-name">${labelOf(service)}</span>
          <span className="ap-service-brief">${brief}</span>
        </button>
      </li>
    `
  }
  const group = (name: string, services: readonly T[], tone?: 'warn') => services.length > 0 && html`
    <h4 id=${`${headingId}-${tone ?? 'ok'}`} data-tone=${tone}>${name} ${services.length}</h4>
    <ul aria-labelledby=${`${headingId}-${tone ?? 'ok'}`}>${services.map(row)}</ul>
  `

  const list = html`
    <div className="ap-service-list">
      ${canAdd && html`
        <button type="button" className="btn-ghost btn-sm ap-service-add" data-opens-detail
          aria-current=${adding || (shown !== undefined && available.includes(shown)) ? 'true' : undefined}
          onClick=${add}>+ 서비스 추가</button>
      `}
      ${group('확인 필요', attention, 'warn')}
      ${group('연결됨', connected)}
      ${attention.length + connected.length === 0 && html`<p className="ap-service-note">연결된 서비스가 없습니다.</p>`}
    </div>
  `

  // `list-style: none` drops the list role in Safari, so each list states it.
  const picker = () => html`
    <div className="ap-service-head">
      <h4>서비스 추가</h4>
      <input
        ref=${search}
        type="search"
        className="ap-input"
        aria-label="추가할 서비스 검색"
        placeholder=${`${available.length}개 중에서 찾기`}
        value=${query}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)}
        onKeyDown=${(event: KeyboardEvent) => {
          if (!query || !isDismissEscape(event) || !isUnmodifiedKeyDown(event)) return
          event.preventDefault()
          event.stopPropagation()
          setQuery('')
        }}
      />
      <span className="ap-service-note" role="status">
        ${terms.length > 0 && (matches.length ? `검색 결과 ${matches.length}개` : '일치하는 서비스가 없습니다.')}
      </span>
    </div>
    <ul className="ap-service-choices" role="list" aria-label="추가할 서비스">
      ${groupByCategory(matches).map(({ name, services }) => html`
        <li key=${name}>
          <h5>${name}</h5>
          <ul role="list" aria-label=${name}>
            ${services.map(service => html`
              <li key=${service.provider}>
                <button type="button" className="ap-service-item" onClick=${() => pick(service.provider)}>
                  <${IdentityMark} brand providerId=${service.provider} providerLabel=${labelOf(service)} />
                  <span className="ap-service-name">${labelOf(service)}</span>
                </button>
              </li>
            `)}
          </ul>
        </li>
      `)}
    </ul>
  `

  const detail = (service: T) => {
    const { kind, text } = standingOf(service)
    const tools = service.tools ?? []
    return html`
      <div key=${service.provider} className="ap-service-detail" role="group" aria-label=${labelOf(service)}>
        ${kind === 'available' && canAdd && html`
          <button type="button" className="btn-subtle btn-sm ap-service-back" onClick=${() => setPicked(ADD)}>‹ 다른 서비스</button>
        `}
        <div className="ap-service-head">
          <${IdentityMark} brand providerId=${service.provider} providerLabel=${labelOf(service)} />
          <h4>${labelOf(service)}</h4>
          <span className="ap-service-note" data-standing=${kind}>${text}</span>
          ${props.renderSwitch?.(service)}
        </div>
        ${renderActions?.(service)}
        ${props.renderDetail?.(service)}
        <div className="ap-service-more">
          ${tools.length > 0 && html`
            <details>
              <summary>${hasOtherAccounts(service) ? `${DEFAULT_ACCOUNT} 계정 ` : ''}도구 ${tools.length}개 이름 보기</summary>
              <ul className="ap-service-tools">${tools.map(tool => html`<li key=${tool}><code>${tool}</code></li>`)}</ul>
            </details>
          `}
          ${renderActions && service.mcp_url && html`
            <${RemoteMcpSetup} provider=${service.provider} label=${labelOf(service)} url=${service.mcp_url} />
          `}
        </div>
      </div>
    `
  }

  return html`
    <${MasterDetail}
      className="ap-service-split"
      splitId="keeper-services"
      masterLabel="서비스 목록"
      detailLabel="서비스 설정"
      defaultMasterWidth=${264}
      minMasterWidth=${220}
      maxMasterWidth=${360}
      hasSelection=${shown !== undefined || absent !== undefined || adding}
      selectionKey=${shown?.provider ?? absent ?? (adding ? ADD : null)}
      linkedKey=${preferredProvider ?? null}
      linkRequest=${linkRequest}
      master=${list}
      detail=${shown !== undefined ? detail(shown)
        : absent !== undefined ? html`<${LinkedItemAbsent} kind="서비스" id=${absent} class="ap-service-note" />`
        : adding && picker()}
      emptyDetail=${html`<p className="ap-service-note">서비스 로그인은 관리자가 합니다.</p>`}
    />
  `
}
