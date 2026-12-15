import { useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { copyToClipboard } from './copyable-code'
import './remote-mcp-setup.css'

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
  return [
    { id: 'claude', label: 'Claude Code', value: `claude mcp add --transport http ${provider} ${url}`,
      help: '프로젝트 터미널에서 실행하고 새 Claude Code 세션의 /mcp에서 인증하세요.' },
    { id: 'codex', label: 'Codex', value: `codex mcp add ${provider} --url ${url}`,
      help: `터미널에서 실행하세요. 이미 추가했다면 codex mcp login ${provider} 로 인증하세요.` },
    { id: 'cursor', label: 'Cursor', value: JSON.stringify({ mcpServers: { [provider]: { url } } }, null, 2),
      help: `Tools & MCP에서 mcp.json을 여세요. 새 파일에는 JSON 전체를 붙여 넣고, 기존 파일에는 mcpServers 안에 "${provider}" 항목만 추가하세요.` },
    { id: 'vscode', label: 'VS Code', value: JSON.stringify({ servers: { [provider]: { type: 'http', url } } }, null, 2),
      help: `명령 팔레트에서 MCP: Open User Configuration을 실행하세요. 새 파일에는 JSON 전체를 붙여 넣고, 기존 파일에는 servers 안에 "${provider}" 항목만 추가하세요.` },
    { id: 'url', label: '서버 URL', value: url,
      help: '지원되는 클라이언트에서 원격 HTTP 서버 주소로 사용하세요.' },
  ]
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
  const figma = provider === 'figma'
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
      ${figma && html`<div className="ap-service-note">Keeper 직접 연결에는 Figma의 MASC 승인이 필요합니다.</div>`}
      <details onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => setExpanded(e.currentTarget.open)}>
        <summary>${figma ? '지원 클라이언트 설정' : '다른 앱에서 MCP 설정'}</summary>
        ${expanded && html`
          <div className="ap-remote-body">
            ${figma ? html`
              <span>Figma는 <a href="https://developers.figma.com/docs/figma-mcp-server/remote-server-installation/"
                target="_blank" rel="noopener noreferrer">카탈로그에 등록된 클라이언트</a>만 허용합니다.</span>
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
