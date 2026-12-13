import { useId, useRef, useState, type ChangeEvent } from 'react'
import { createPortal } from 'react-dom'
import { ArrowRight, ChevronRight, MessagesSquare, Radio, Search, Webhook, Wrench, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { keeperPath, patchbayTriggerSetupPath, ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { filterWizardTriggers, type WizardTriggerChoice } from '../lanes/patchbay-trigger-wizard'
import { providerAliases, providers } from './external-activity'
import type { TimelineSource } from './connector-timeline-model'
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
  readonly sources: readonly TimelineSource[]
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

export function ConnectorSetup({ operators, sources, onClose }: SetupProps) {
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
  const toolText = '외부 도구 OAuth Keeper 검색 문서 도구 호출'
  const toolMatch = show('tools') && tokens.length ? sources
    .filter(source => operators.includes(source.name))
    .flatMap(source => source.connections)
    .find(c => matches(`${toolText} ${c.providerId} ${c.providerLabel}`)) : undefined
  const tools = show('tools') && (matches(toolText) || !!toolMatch)
  const activeKeeper = operators.includes(keeper) ? keeper : operators.length === 1 ? operators[0] : undefined
  const empty = !choices.length && !chats.length && !tools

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
      <div className="cs-results" key=${JSON.stringify([group, query])}>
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
        ${tools && html`
          <section className="cs-section">
            <h3><${Wrench} size=${16} aria-hidden="true" />외부 도구</h3>
            <p>${toolMatch ? toolMatch.providerLabel : '서비스'} 계정과 사용할 도구를 Keeper별로 설정합니다.</p>
            <div className="cs-keeper">
              ${operators.length > 0 && html`
                <select aria-label="외부 도구를 사용할 Keeper" value=${activeKeeper ?? ''}
                  onChange=${(e: ChangeEvent<HTMLSelectElement>) => setKeeper(e.currentTarget.value)}>
                  <option value="">Keeper 선택</option>
                  ${operators.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
                </select>
              `}
              ${activeKeeper || !operators.length
                ? html`<a href=${'#' + (activeKeeper ? keeperPath(activeKeeper, 'config') : ROUTE.keepers)}>
                    ${activeKeeper ? '도구 설정' : 'Keeper 목록'} <${ArrowRight} size=${14} aria-hidden="true" />
                  </a>`
                : html`<button type="button" disabled>도구 설정 <${ArrowRight} size=${14} aria-hidden="true" /></button>`}
            </div>
          </section>
        `}
        <${TriggerGroup} type="webhook" choices=${choices.filter(c => c.source === 'webhook')} />
        <${TriggerGroup} type="signal" choices=${choices.filter(c => c.source === 'signal')} />
      </div>
    <//>
  `, document.body)
}
