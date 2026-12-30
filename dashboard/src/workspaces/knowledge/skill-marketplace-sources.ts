import { useState, type SyntheticEvent } from 'react'
import { Asterisk, ChevronRight, FolderPlus, Orbit, RefreshCw, ShieldCheck, SquareTerminal } from 'lucide-react'
import { html } from '../../lib/html'
import { providers, type Inventory, type Location, type Provider, type Registered } from './skill-marketplace-api'

export type Source = Registered | (Location & { readonly label?: string })
type Entry = Inventory['discovered'][number] | Registered

export const identity = (item: Location) => JSON.stringify([item.provider, item.path])
const sourceName = (item: Entry) => 'id' in item ? item.id : item.label
const kinds: readonly Provider[] = ['codex', 'claude', 'antigravity']
const marks = { codex: SquareTerminal, claude: Asterisk, antigravity: Orbit }

export function ProviderIcon({ provider }: { provider: Provider }) {
  const icon = marks[provider]
  return html`<span className="sm-provider-icon" data-source=${provider}>
    <${icon} size=${20} aria-hidden="true" />
  </span>`
}

export function MarketSources({ inventory, active, busy, pick, refresh }: {
  inventory: Inventory
  active: Source | null
  busy: boolean
  pick: (source: Source | null) => void
  refresh: () => void
}) {
  const items = [...inventory.registered, ...inventory.discovered]
  const groups = kinds.map(provider => ({
    provider, entries: items.filter(item => item.provider === provider),
  })).filter(group => group.entries.length)
  const value = active ? identity(active) : ''
  const isListed = items.some(item => identity(item) === value)
  return html`
    <aside className="sm-sources" aria-label="마켓플레이스 출처">
      <div className="sm-source-head">
        <h2>출처 <span>${items.length}</span></h2>
        <button type="button" className="btn-ghost sm-icon" aria-label="다시 불러오기" title="다시 불러오기"
          disabled=${busy} onClick=${refresh}><${RefreshCw} size=${16} aria-hidden="true" /></button>
      </div>
      <select className="sm-picker" aria-label="출처 선택" value=${value} disabled=${busy}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
          pick(items.find(item => identity(item) === e.currentTarget.value) ?? null)}>
        ${!isListed && html`<option value=${value}>${active ? '직접 입력한 경로' : '출처 선택'}</option>`}
        ${groups.map(({ provider, entries }) => html`
          <optgroup label=${providers[provider]} key=${provider}>
            ${entries.map(item => html`<option key=${identity(item)} value=${identity(item)}>
              ${providers[provider]} · ${sourceName(item)}${'id' in item ? ' (등록됨)' : ''}
            </option>`)}
          </optgroup>
        `)}
      </select>
      <button type="button" className="btn-ghost sm-add" aria-label="직접 등록" title="직접 등록" aria-pressed=${!active}
        disabled=${busy} onClick=${() => pick(null)}>
        <${FolderPlus} size=${16} aria-hidden="true" /> <span>직접 등록</span>
      </button>
      <div className="sm-source-list">
        ${groups.map(({ provider, entries }) => html`
          <section key=${provider}>
            <h3><${ProviderIcon} provider=${provider} />${providers[provider]} <span>${entries.length}</span></h3>
            ${entries.map(item => html`
              <button type="button" className="sm-source" key=${identity(item)} title=${item.path}
                aria-pressed=${identity(item) === value} disabled=${busy} onClick=${() => pick(item)}
                aria-label=${`${providers[provider]} · ${sourceName(item)}${'id' in item ? ` · 등록됨 · ${item.plugins.length}개 선택` : ''}`}>
                <span><bdi>${sourceName(item)}</bdi></span>
                ${'id' in item
                  ? html`<span className="sm-source-count">${item.plugins.length ? `${item.plugins.length}개 선택` : '등록됨'}</span>`
                  : html`<${ChevronRight} size=${14} aria-hidden="true" />`}
              </button>
            `)}
          </section>
        `)}
        ${!items.length && html`<p>서버에서 발견한 출처가 없습니다.</p>`}
      </div>
      <div className="sm-trust">
        <strong><${ShieldCheck} size=${16} aria-hidden="true" /> 읽기 전용 연결</strong>
        <p>Keeper가 요청할 때 스킬 본문을 전달합니다. 앱 설정은 유지하며 MCP 서버와 훅은 실행하지 않습니다.</p>
      </div>
    </aside>
  `
}

const folderHints = {
  codex: '.agents/plugins/marketplace.json이 있는 루트 폴더',
  claude: '.claude-plugin/marketplace.json이 있는 루트 폴더',
  antigravity: 'plugin.json이 있는 플러그인 폴더 또는 여러 플러그인을 담은 상위 폴더',
} satisfies Record<Provider, string>

export function SourceForm({ initial, inspect }: { initial?: Location; inspect: (location: Location) => void }) {
  const [provider, setProvider] = useState<Provider>(initial?.provider ?? 'codex')
  const [path, setPath] = useState(initial?.path ?? '')
  return html`
    <form className="sm-form" onSubmit=${(event: SyntheticEvent) => {
      event.preventDefault()
      if (path.trim()) inspect({ provider, path: path.trim().replace(/\/$/, '') })
    }}>
      <div className="sm-form-head">
        <h2>새 출처 등록</h2>
        <p>서버에 내려받은 폴더를 확인한 뒤 연결할 플러그인을 선택하세요.</p>
      </div>
      <div role="group" aria-label="마켓플레이스 형식" className="sm-providers">
        ${kinds.map(key => html`
          <button type="button" key=${key} aria-pressed=${key === provider}
            onClick=${() => setProvider(key)}><${ProviderIcon} provider=${key} />${providers[key]}</button>
        `)}
      </div>
      <label className="sm-folder">MASC 서버의 폴더 경로
        <input required value=${path} autoComplete="off" spellCheck=${false} className="mono"
          aria-label="MASC 서버의 폴더 경로" placeholder="/home/user/plugins"
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => setPath(e.currentTarget.value)} />
        <small>${folderHints[provider]}</small>
      </label>
      <button type="submit" className="btn-primary" disabled=${!path.trim()}>
        목록 확인 <${ChevronRight} size=${16} aria-hidden="true" />
      </button>
    </form>
  `
}
