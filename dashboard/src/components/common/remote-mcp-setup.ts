import { useState, type ChangeEvent, type SyntheticEvent } from 'react'
import setup from '../../../config/remote-mcp.toml'
import { html } from '../../lib/html'
import { copyToClipboard } from './copyable-code'
import './remote-mcp-setup.css'

const catalogs = new Map(Object.entries(setup.catalogs ?? {}))

function copyValue(client: typeof setup.clients[number], provider: string, url: string): string {
  switch (client.format) {
    case 'command':
      return client.argv.map(arg => {
        if (arg === '{provider}') return provider
        if (arg === '{url}') return url
        return arg
      }).join(' ')
    case 'json':
      return JSON.stringify({ [client.section]: { [provider]: { type: client.transport, url } } }, null, 2)
    case 'url':
      return url
  }
}

/** Only plain public endpoints and literal CLI arguments can be copied.
 * These templates never include credentials, callbacks or an active login. */
export function remoteMcpClients(provider: string, url: string) {
  if (typeof provider !== 'string' || !/^[a-z][a-z0-9_-]*$/.test(provider)
    || typeof url !== 'string' || !/^https:\/\/[a-zA-Z0-9.-]+(?::\d+)?(?:\/[a-zA-Z0-9._/-]*)?$/.test(url)) return []
  try {
    if (!new URL(url).hostname) return []
  } catch {
    return []
  }
  return setup.clients.map(client => ({
    id: client.id,
    label: client.label,
    value: copyValue(client, provider, url),
    help: client.help.replaceAll('{provider}', provider),
  }))
}

export function RemoteMcpSetup({ provider, label, url }: {
  readonly provider: string
  readonly label: string
  readonly url: string
}) {
  const [choice, setChoice] = useState('')
  const [copy, setCopy] = useState<{ value: string; status: string } | null>(null)
  const [expanded, setExpanded] = useState(false)
  const options = remoteMcpClients(provider, url)
  const selected = options.find(item => item.id === choice) ?? options[0]
  if (!selected) return null
  const catalog = catalogs.get(provider)
  const copySelected = async () => {
    const request = { value: selected.value, status: '' }
    setCopy(request)
    const copied = await copyToClipboard(request.value)
    // Either a client switch or a newer copy invalidates this request.
    setCopy(active => active === request
      ? { value: request.value, status: copied ? '복사했습니다.' : '아래 내용을 직접 복사하세요.' }
      : active)
  }
  return html`
    <div className="ap-remote-setup">
      ${catalog && html`
        <div className="ap-service-note">
          ${catalog.notice}${' '}
          <a href=${catalog.request_url} target="_blank" rel="noopener noreferrer"
            aria-label=${`${label} 클라이언트 등록 신청`}>클라이언트 등록 신청</a>
        </div>
      `}
      <details onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => setExpanded(e.currentTarget.open)}>
        <summary>${catalog ? '지원 클라이언트 설정' : '다른 앱에서 MCP 설정'}</summary>
        ${expanded && html`
          <div className="ap-remote-body">
            ${catalog ? html`
              <span><a href=${catalog.guide_url} target="_blank" rel="noopener noreferrer"
                >${label} 지원 클라이언트 안내</a>에서 사용할 앱을 확인하세요.</span>
            ` : html`
              <span>이 설정에는 서버 주소만 포함됩니다. 서비스에 따라 선택한 앱의 OAuth 클라이언트와 콜백 URL을 별도로 등록해야 합니다.</span>
            `}
            <div className="ap-service-actions">
              <select className="ap-input" aria-label=${`${label} MCP 클라이언트`} value=${selected.id}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  setChoice(e.currentTarget.value)
                  setCopy(null)
                }}>
                ${options.map(item => html`<option key=${item.id} value=${item.id}>${item.label}</option>`)}
              </select>
              <button type="button" className="btn-ghost" aria-label=${`${label} ${selected.label} 설정 복사`}
                onClick=${copySelected}>
                복사
              </button>
              <span role="status">${copy?.value === selected.value && copy.status}</span>
            </div>
            <pre><code>${selected.value}</code></pre>
            <span>${selected.help}</span>
            <span>인증은 선택한 앱에만 적용됩니다. Keeper 연결 상태는 그대로 유지됩니다.</span>
          </div>
        `}
      </details>
    </div>
  `
}
