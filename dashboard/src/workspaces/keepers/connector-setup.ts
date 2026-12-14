import { useEffect, useId, useRef, useState, type ChangeEvent, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import { ArrowRight, ChevronRight, MessagesSquare, Radio, Search, Webhook, Wrench, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { IdentityMark } from '../../components/common/identity-mark'
import { heldUnderAnyAccount } from '../../components/common/oauth-service-list'
import { html } from '../../lib/html'
import { keeperToolsPath, patchbayTriggerSetupPath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { navigate } from '../../routes/router'
import { filterWizardTriggers, type WizardTriggerChoice } from '../lanes/patchbay-trigger-wizard'
import { providerAliases, providers } from './external-activity'
import { fetchKeeperOAuthAttachedToolsApi } from './keepers-api'
import type { KeeperAttachedProvider } from './types'
import './connector-setup.css'

const groups = [
  ['all', '전체'], ['webhook', 'Webhook'], ['signal', '기기·시스템'], ['chat', '메신저'], ['tools', '외부 도구'],
] as const
type Group = typeof groups[number][0]
type Messenger = Exclude<keyof typeof providers, 'webhook'>
const messengers = (Object.keys(providers) as (keyof typeof providers)[])
  .filter((id): id is Messenger => id !== 'webhook')

interface SetupProps {
  readonly operators: readonly string[]
  readonly onClose: () => void
}

function TriggerGroup({ choices, type }: {
  choices: readonly WizardTriggerChoice[]
  type: 'webhook' | 'signal'
}) {
  if (!choices.length) return null
  const webhook = type === 'webhook'
  return html`
    <section className="cs-section">
      <h3><${webhook ? Webhook : Radio} size=${16} aria-hidden="true" />
        ${webhook ? 'Webhook' : '기기·시스템'} <small>${choices.length}</small>
      </h3>
      <p>${webhook ? '외부 서비스의 이벤트를 받거나 작업 결과를 보냅니다.' : '신호를 감지할 컴퓨터에서 브리지를 실행해야 합니다.'}</p>
      <div className="cs-grid">
        ${choices.map(choice => html`
          <a key=${choice.id} className="cs-item" href=${'#' + patchbayTriggerSetupPath(choice.id)}>
            <span>
              <strong>${choice.label}</strong>
              <small>${webhook ? (choice.bidirectional ? '수신 또는 발신' : choice.defaultDirection === 'outbound' ? '발신' : '수신') : choice.category}</small>
            </span>
            <${ChevronRight} size=${16} aria-hidden="true" />
          </a>
        `)}
      </div>
    </section>
  `
}

// Query a single operator's available services, never every Keeper's OAuth
// settings. The key on this component drops the previous selection immediately.
function ToolChoices({ keeper, tokens }: { keeper: string; tokens: readonly string[] }) {
  const [catalog, setCatalog] = useState<readonly KeeperAttachedProvider[] | 'error' | null>(null)
  useEffect(() => {
    const abort = new AbortController()
    void fetchKeeperOAuthAttachedToolsApi(keeper, abort.signal).then(res => {
      if (!abort.signal.aborted) setCatalog(res.ok ? res.value.providers : 'error')
    })
    return () => abort.abort()
  }, [keeper])
  if (catalog === null) return html`<p role="status">연결 가능한 서비스 확인 중…</p>`
  if (catalog === 'error') return html`<p role="alert">목록을 읽지 못했습니다. 도구 설정에서 다시 확인하세요.</p>`
  const matches = catalog.filter(c => {
    const alias = messengers.find(id => id === c.provider)
    const label = `${c.provider} ${c.provider_label} ${(c.keywords ?? []).join(' ')} ${alias ? providerAliases[alias] : ''} 외부 도구 OAuth Keeper 검색`.toLowerCase()
    return tokens.every(t => label.includes(t))
  })
  if (!matches.length) return html`<p role="status">이 Keeper의 서비스 목록에서 찾지 못했습니다.</p>`
  return html`<div className="cs-grid cs-tools">
    ${matches.map(c => html`
      <a className="cs-item" key=${c.provider} href=${'#' + keeperToolsPath(keeper, c.provider)}>
        <${IdentityMark} providerId=${c.provider} providerLabel=${c.provider_label} />
        <strong>${c.provider_label}</strong>
        <small>${c.problem || c.switch_problem ? '확인 필요' : heldUnderAnyAccount(c) ? c.enabled === false ? '꺼짐' : '연결됨' : '설정'}</small>
      </a>
    `)}
  </div>`
}

export function ConnectorSetup({ operators, onClose }: SetupProps) {
  const title = useId()
  const search = useRef<HTMLInputElement>(null)
  const [query, setQuery] = useState('')
  const [group, setGroup] = useState<Group>('all')
  const [keeper, setKeeper] = useState('')
  const tokens = query.toLowerCase().split(/\s+/).filter(Boolean)
  const show = (id: Group) => group === 'all' || group === id
  const matches = (text: string) => tokens.every(tok => text.toLowerCase().includes(tok))
  const choices = filterWizardTriggers(query, 'all').filter(c => show(c.source))
  const chats = messengers.filter(id => show('chat') && matches(`메신저 대화 채팅방 채널 ${providers[id]} ${providerAliases[id]}`))
  // Device matches cannot rule out a service in the selected Keeper's catalog.
  const tools = show('tools')
  const webhooks = choices.filter(c => c.source === 'webhook')
  const signals = choices.filter(c => c.source === 'signal')
  const signalsFirst = signals.length > 0 && !webhooks.length && !chats.length
  const signalGroup = html`<${TriggerGroup} type="signal" choices=${signals} />`
  const results = useRef<HTMLDivElement>(null)
  useEffect(() => { if (results.current) results.current.scrollTop = 0 }, [query, group])
  const activeKeeper = operators.includes(keeper) ? keeper : operators.length === 1 ? operators[0] : undefined
  const empty = !choices.length && !chats.length && !tools

  // Leave the underlying timeline in history so Back from a setup screen
  // returns to the selected activity. New tabs keep the picker open here.
  const choose = (event: MouseEvent<HTMLDivElement>) => {
    if (event.defaultPrevented || event.button !== 0
      || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const link = event.target instanceof Element ? event.target.closest<HTMLAnchorElement>('a[href^="#/"]') : null
    if (!link || link.target) return
    event.preventDefault()
    onClose()
    navigate(link.hash.slice(1))
  }

  return createPortal(html`
    <${DialogOverlay} labelledBy=${title} initialFocusRef=${search} onClose=${onClose}
      overlayClass="cs-overlay" panelClass="cs-panel">
      <header className="cs-header">
        <div className="cs-title">
          <h2 id=${title}>연결 추가</h2>
          <button type="button" aria-label="닫기" onClick=${onClose}><${X} size=${18} aria-hidden="true" /></button>
        </div>
        <label className="cs-search">
          <${Search} size=${16} aria-hidden="true" />
          <input type="search" ref=${search} aria-label="연결 검색" value=${query}
            placeholder="GitHub, Slack, 파일 변경, MIDI…"
            onChange=${(e: ChangeEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
        </label>
        <div className="cs-groups" role="group" aria-label="연결 종류">
          ${groups.map(([id, name]) => html`
            <button key=${id} type="button" aria-pressed=${group === id} onClick=${() => setGroup(id)}>${name}</button>
          `)}
        </div>
      </header>
      <div className="cs-results" ref=${results} onClick=${choose}>
        ${empty && html`<div className="cs-empty">
          <span role="status">조건에 맞는 연결이 없습니다.</span>
          <button type="button" onClick=${() => { setGroup('all'); setQuery(''); search.current?.focus() }}>전체 보기</button>
        </div>`}
        ${chats.length > 0 && html`
          <section className="cs-section">
            <h3><${MessagesSquare} size=${16} aria-hidden="true" />메신저</h3>
            <p>대화방에 Keeper를 연결해 메시지를 주고받습니다.</p>
            <div className="cs-grid cs-chat">
              ${chats.map(id => html`
                <a key=${id} className="cs-item" data-provider=${id} href=${'#' + settingsConnectorsPath({ connector: id })}>
                  <${IdentityMark} providerId=${id} providerLabel=${providers[id]} />
                  <strong>${providers[id]}</strong>
                </a>
              `)}
            </div>
          </section>
        `}
        ${signalsFirst && signalGroup}
        ${tools && html`
          <section className="cs-section">
            <h3><${Wrench} size=${16} aria-hidden="true" />외부 도구</h3>
            <p>Keeper를 선택하면 처음 연결할 수 있는 서비스도 확인할 수 있습니다.</p>
            <div className="cs-keeper">
              ${operators.length > 0 && html`
                <select aria-label="외부 도구를 사용할 Keeper" value=${activeKeeper ?? ''}
                  onChange=${(e: ChangeEvent<HTMLSelectElement>) => setKeeper(e.currentTarget.value)}>
                  <option value="">Keeper 선택</option>
                  ${operators.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
                </select>
              `}
              ${activeKeeper || !operators.length
                ? html`<a href=${'#' + (activeKeeper ? keeperToolsPath(activeKeeper) : ROUTE.keepers)}>
                    ${activeKeeper ? '도구 설정' : 'Keeper 목록'} <${ArrowRight} size=${14} aria-hidden="true" />
                  </a>`
                : html`<button type="button" disabled>도구 설정 <${ArrowRight} size=${14} aria-hidden="true" /></button>`}
            </div>
            ${activeKeeper && (keeper !== '' || group === 'tools' || tokens.length > 0) && html`
              <${ToolChoices} key=${activeKeeper} keeper=${activeKeeper} tokens=${tokens} />
            `}
          </section>
        `}
        <${TriggerGroup} type="webhook" choices=${webhooks} />
        ${!signalsFirst && signalGroup}
      </div>
    <//>
  `, document.body)
}
