import { useEffect, useId, useRef, useState, type ChangeEvent, type Dispatch, type SetStateAction } from 'react'
import { createPortal } from 'react-dom'
import { ArrowRight, BellRing, Check, CircleStop, Settings2, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { IdentityMark } from '../../components/common/identity-mark'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { html } from '../../lib/html'
import { keeperToolsPath } from '../../routes/paths'
import { changeAccounts, changeLabels, endingLabels, type AccountList, type Agreement } from './connector-change-stream'
import { changeWindow, serviceKey, type ChangeFeed, type ConnectorChanges } from './connector-change-feed'
import type { AccountCoordinate } from './connector-timeline-scope'
import { validMcpUri } from './connector-mcp-uri'
import './connector-setup.css'
import './connector-change-panel.css'

function agreedLabels(value: Agreement) {
  return [
    ...(['tools', 'prompts', 'resources'] as const).flatMap(key => value[key] ? [changeLabels[key]] : []),
    ...value.slots.map(slot => '리소스 #' + (slot + 1)),
  ]
}

function Subscription({ feed, changes }: { feed: ChangeFeed; changes: ConnectorChanges }) {
  const { account, keeper, label, provider, agreed, requested, ending, rows } = feed
  const title = [label, keeper, account].join(' · ')
  const count = rows[0]?.seq ?? 0
  const status = ending ? endingLabels[ending] : agreed ? '수신 중' : '확인 중…'
  return html`<li className="cc-feed" data-state=${ending ? 'ended' : agreed ? 'live' : 'opening'}>
    <div className="cc-feed-head">
      <${IdentityMark} providerId=${provider} providerLabel=${label} />
      <strong><bdi>${title}</bdi></strong>
      <button type="button" onClick=${() => ending ? changes.remove(feed.key) : changes.stop(feed.key)}
        aria-label=${title + (ending ? ' 기록 지우기' : ' 구독 중지')}>
        <${ending ? X : CircleStop} size=${14} aria-hidden="true" />${ending ? '지우기' : '중지'}
      </button>
    </div>
    <div className="cc-feed-state" role="status">
      <span>${status}</span>
      ${agreed && html`<span>${count.toLocaleString()}건${count > rows.length && ' · 최근 ' + rows.length + '건 표시'}</span>`}
    </div>
    ${agreed && html`
      <div className="cc-kinds">${agreedLabels(agreed).map(text => html`<span key=${text}><${Check} size=${12} aria-hidden="true" />${text}</span>`)}</div>
      ${agreed.slots.length < requested && html`<small>선택한 리소스 ${requested}개 중 ${agreed.slots.length}개만 승인됐습니다.</small>`}`}
    ${ending && ending !== 'stopped' && html`<a href=${'#' + keeperToolsPath(keeper, provider)}>
      <${Settings2} size=${14} aria-hidden="true" />계정과 도구 확인</a>`}
  </li>`
}

function resourceError(values: readonly string[], limits: AccountList['limits']) {
  if (values.length > limits.max_resources) return '리소스는 최대 ' + limits.max_resources + '개까지 선택할 수 있습니다.'
  const seen = new Set<string>()
  const encoder = new TextEncoder()
  for (const [i, uri] of values.entries()) {
    const prefix = '리소스 #' + (i + 1) + ' · '
    if (encoder.encode(uri).length > limits.max_uri_bytes) return prefix + limits.max_uri_bytes + '바이트를 초과했습니다.'
    if (!validMcpUri(uri) || isSecretJsonValue(uri)) return prefix + '인증 정보가 없는 전체 URI를 입력하세요.'
    if (seen.has(uri)) return prefix + '이미 입력한 URI입니다.'
    seen.add(uri)
  }
  return null
}

function Accounts({ changes, target, chosen, setChosen }: {
  changes: ConnectorChanges; target: string; chosen: string; setChosen: Dispatch<SetStateAction<string>>
}) {
  const { keeper, provider } = changes.choices.get(target)!
  const [read, setRead] = useState<AccountList | null>()
  const [version, setVersion] = useState(0)
  const [draft, setDraft] = useState('')
  const id = useId()
  useEffect(() => {
    const controller = new AbortController()
    void changeAccounts(keeper, provider, controller.signal, changes.observerInstance).then(value => {
      if (controller.signal.aborted) return
      // Pin a sole default once. A later response cannot silently replace it.
      if (value?.accounts.length === 1) setChosen(alias => alias || value.accounts[0]!.account)
      setRead(value)
    })
    return () => controller.abort()
  }, [keeper, provider, version, changes.observerInstance, setChosen])
  if (read === undefined) return html`<p role="status">연결 계정을 확인하고 있습니다…</p>`
  function retry() {
    setDraft('')
    setRead(undefined)
    setVersion(previous => previous + 1)
  }
  if (!read?.accounts.length) return html`<div className="cc-empty">
    <span role="status">${read ? '연결된 계정이 없습니다.' : '계정 목록을 읽지 못했습니다.'}</span>
    <button type="button" onClick=${retry}>다시 확인</button>
  </div>`
  const retired = !!chosen && !read.accounts.some(entry => entry.account === chosen)
  const selection = retired ? '' : chosen
  const selected = read.accounts.find(row => row.account === selection)
  const item = selected && 'revision' in selected ? selected : null
  const previous = changes.feeds.find(feed => serviceKey(feed) === target && feed.account === selection)
  const current = previous && !previous.ending
  const resources = draft.split(/\r?\n/).map(s => s.trim()).filter(Boolean)
  const issue = resourceError(resources, read.limits)
  const missing = selected && 'unavailable' in selected ? selected.unavailable : ''
  const unavailable = Object.hasOwn(endingLabels, missing)
    ? endingLabels[missing as keyof typeof endingLabels] : endingLabels.unavailable
  const start = () => {
    if (!item || current || issue) return
    changes.start({ keeper, provider, account: item.account, instance: read.instance,
      revision: item.revision, discovered_at: item.discovered_at, resources })
    setDraft('')
  }
  return html`<div className="cc-picker">
    <label htmlFor=${id}>연결 계정</label>
    <div className="cc-account">
      <select id=${id} value=${selection} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
        setChosen(e.currentTarget.value)
        setDraft('')
      }}>
        ${(retired || read.accounts.length > 1) && html`<option value="" disabled>계정을 선택하세요</option>`}
        ${read.accounts.map(row => html`<option key=${row.account} value=${row.account}>
          ${row.account} · ${'tools' in row ? '도구 ' + row.tools + '개' : '확인 필요'}
        </option>`)}
      </select>
      <button type="button" onClick=${retry}>다시 확인</button>
    </div>
    ${retired && html`<small role="status">선택한 계정이 없습니다. 다른 계정을 선택하세요.</small>`}
    ${missing && html`<small role="alert">${unavailable}</small>`}
    ${current ? html`<p>이미 구독 중인 계정입니다.</p>` : item && html`
      <details key=${item.account}>
        <summary>개별 리소스도 받기 · 선택${resources.length ? ' (' + resources.length + ')' : ''}</summary>
        <label>리소스 URI
          <textarea rows=${3} spellCheck=${false} value=${draft} placeholder="docs://team/project"
            onChange=${(e: ChangeEvent<HTMLTextAreaElement>) => setDraft(e.currentTarget.value)} />
        </label>
        <small>한 줄에 하나씩, 토큰 없이 입력하세요. 이 주소는 선택한 서비스에 전달됩니다.</small>
      </details>
      ${issue && html`<span role="alert">${issue}</span>`}
      ${!!previous?.rows.length && html`<small>다시 시작하면 이 계정의 임시 기록이 새로 시작됩니다.</small>`}
      <button type="button" className="cc-submit" disabled=${!!issue} onClick=${start}>
        ${previous ? '다시 구독' : '구독 시작'}<${ArrowRight} size=${15} aria-hidden="true" />
      </button>
    `}
  </div>`
}

function Picker({ changes, close, preferred }: {
  changes: ConnectorChanges; close: () => void; preferred?: AccountCoordinate
}) {
  const title = useId()
  const select = useRef<HTMLSelectElement>(null)
  // The dialog owns only the intended names. While the catalog refreshes,
  // unmount Accounts to retire its request, revision and resource draft.
  const [target, selectService] = useState(() => preferred ? serviceKey(preferred)
    : changes.choices.size === 1 ? [...changes.choices.keys()][0]! : '')
  const [chosen, setChosen] = useState(preferred?.account ?? '')
  const service = changes.choices.get(target)
  return createPortal(html`<${DialogOverlay} labelledBy=${title} initialFocusRef=${select} onClose=${close}
    overlayClass="cs-overlay" panelClass="cs-panel cc-panel">
    <header className="cs-header">
      <div className="cs-title">
        <h2 id=${title}>변경 알림 구독</h2>
        <button type="button" aria-label="닫기" onClick=${close}><${X} size=${18} aria-hidden="true" /></button>
      </div>
      <p>도구·프롬프트·리소스 목록이 바뀌면 알려줍니다. 메시지나 이슈 같은 업무 이벤트는 웹훅으로 연결하세요.</p>
    </header>
    <div className="cc-body">
      ${changes.choices.size > 0 ? html`<div className="cc-select">
        <label>서비스 · Keeper
          <span className="cc-service">
            ${service && html`<${IdentityMark} providerId=${service.provider} providerLabel=${service.label} />`}
            <select ref=${select} value=${service ? target : ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const key = e.currentTarget.value
              selectService(key)
              setChosen(preferred && serviceKey(preferred) === key ? preferred.account : '')
            }}>
              <option value="" disabled>연결을 선택하세요</option>
              ${[...changes.choices.entries()].map(([id, source]) => html`<option key=${id} value=${id}>${source.label} · ${source.keeper}</option>`)}
            </select>
          </span>
        </label>
        ${service && html`<${Accounts} key=${target} target=${target} changes=${changes}
          chosen=${chosen} setChosen=${setChosen} />`}
      </div>` : html`<p role="status">연결 목록 확인 중에는 기존 구독만 관리할 수 있습니다.</p>`}
      ${!!changes.feeds.length && html`<ul className="cc-feeds" aria-label="구독 상태">
        ${changes.feeds.map(feed => html`<${Subscription} key=${feed.key} feed=${feed} changes=${changes} />`)}
      </ul>`}
    </div>
    <footer>타임라인을 벗어나면 구독이 종료됩니다. 이 화면에서는 계정별 최근 ${changeWindow}건을 보관합니다. 본문은 가져오지 않습니다.</footer>
  <//>`, document.body)
}

export function ChangeManager({ changes, preferred, open, setOpen }: {
  changes: ConnectorChanges; preferred?: AccountCoordinate; open: boolean; setOpen: (open: boolean) => void
}) {
  const { live, opening, alert } = changes
  return html`
    <button type="button" className="cc-open" aria-label="변경 구독" aria-haspopup="dialog" title="변경 알림 구독"
      data-live=${!!live} data-warning=${alert} onClick=${() => setOpen(true)}>
      <${BellRing} size=${15} aria-hidden="true" /><span>변경 구독</span>
      ${(live || opening || alert) ? html`<b>${alert ? '!' : live || '…'}</b>` : null}
    </button>
    ${open && html`<${Picker} key=${changes.observerInstance} changes=${changes} preferred=${preferred} close=${() => setOpen(false)} />`}
  `
}
