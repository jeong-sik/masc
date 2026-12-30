import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { FolderPlus, RefreshCw, Unplug } from 'lucide-react'
import { html } from '../../lib/html'
import { authSession, isEpochCurrent } from '../../core'
import { canManageWorkspaceContent } from '../../core/auth'
import { MarketplacePlugins } from './skill-marketplace-plugins'
import {
  inspectMarket, listMarkets, providers, saveMarket,
  type Catalog, type Change, type Inventory, type Location, type Provider, type Receipt, type Registered,
} from './skill-marketplace-api'
import './skill-marketplaces.css'

type Source = Registered | Location
const identity = (source: Source) => JSON.stringify([source.provider, source.path])
const current = (epoch: number) => isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
const folderHints = {
  codex: '루트에 .agents/plugins/marketplace.json이 있는 폴더',
  claude: '루트에 .claude-plugin/marketplace.json이 있는 폴더',
  antigravity: 'plugin.json이 있는 플러그인 폴더 또는 여러 플러그인을 담은 상위 폴더',
} satisfies Record<Provider, string>

function SourceForm({ inspect }: { readonly inspect: (location: Location) => void }) {
  const [provider, setProvider] = useState<Provider>('codex')
  const [path, setPath] = useState('')
  return html`
    <form className="sm-form" onSubmit=${(event: SyntheticEvent) => {
      event.preventDefault()
      inspect({ provider, path: path.trim().replace(/\/$/, '') })
    }}>
      <h3>새 출처 등록</h3>
      <div role="group" aria-label="마켓플레이스 형식" className="sm-tools">
        ${(Object.keys(providers) as Provider[]).map(key => html`
          <button type="button" key=${key} className="btn-ghost" aria-pressed=${key === provider}
            onClick=${() => setProvider(key)}>${providers[key]}</button>
        `)}
      </div>
      <label>MASC 서버의 폴더 경로
        <input required value=${path} autoComplete="off" spellCheck=${false} className="mono"
          placeholder="/home/user/plugins" onInput=${(e: SyntheticEvent<HTMLInputElement>) => setPath(e.currentTarget.value)} />
      </label>
      <p>${folderHints[provider]}를 선택하세요. 저장소는 서버에 먼저 내려받아야 합니다.</p>
      <button type="submit" className="btn-primary" disabled=${!path.trim()}>목록 확인</button>
    </form>
  `
}

type Read = { phase: 'loading' } | { phase: 'failed'; message: string } | { phase: 'ready'; catalog: Catalog }
interface EditorProps {
  readonly source: Source
  readonly epoch: number
  readonly busy: boolean
  readonly save: (change: Change) => void
  readonly dirty: (changed: boolean) => void
}

function MarketEditor({ source, epoch, busy, save, dirty }: EditorProps) {
  const registered = 'id' in source ? source : null
  const saved = registered?.plugins ?? []
  const [chosen, setChosen] = useState<readonly string[]>(saved)
  const [id, setId] = useState(registered?.id ?? '')
  const [confirm, setConfirm] = useState(false)
  const [reading, setReading] = useState<Read>({ phase: 'loading' })
  const [reload, setReload] = useState(0)
  const changed = chosen.length !== saved.length || chosen.some((name, i) => name !== saved[i])
  const { provider, path } = source
  useEffect(() => {
    const visit = new AbortController()
    setReading({ phase: 'loading' })
    void inspectMarket({ provider, path }, visit.signal).then(result => {
      if (visit.signal.aborted || !current(epoch)) return
      if (!result.ok) {
        setReading({ phase: 'failed', message: result.error.message })
        return
      }
      const suggested = result.value.title.replace(/[^a-zA-Z0-9_-]+/g, '-')
      setId(old => old || `${provider}-${suggested}`)
      setReading({ phase: 'ready', catalog: result.value })
    })
    return () => visit.abort()
  }, [epoch, path, provider, reload])

  function choose(next: readonly string[]) {
    setChosen(next)
    dirty(next.length !== saved.length || next.some((name, i) => name !== saved[i]))
  }

  function submit() {
    if (registered) save({ action: 'select', id: registered.id, plugins: chosen })
    else save({ action: 'register', id, provider, path, plugins: chosen })
  }

  return html`
    <fieldset className="sm-editor" disabled=${busy} aria-label="출처 설정">
      <div className="sm-head">
        <div className="sm-info">
          <div className="sm-tools">
            <span className="sm-provider">${providers[provider]}</span>
            <h3>${reading.phase === 'ready' ? reading.catalog.title : registered?.id ?? '출처 확인'}</h3>
          </div>
          <code className="sm-path">${path}</code>
        </div>
        ${registered && !confirm && html`<button type="button" className="btn-ghost"
          onClick=${() => setConfirm(true)}><${Unplug} size=${15} aria-hidden="true" /> 등록 해제</button>`}
      </div>
      ${registered && confirm ? html`
        <div className="sm-confirm">
          <p>이 출처와 선택한 플러그인 ${saved.length}개의 연결을 MASC에서 해제합니다. 원본 앱과 파일은 유지됩니다.</p>
          <div className="sm-tools">
            <button type="button" className="btn-ghost" onClick=${() => setConfirm(false)}>취소</button>
            <button type="button" className="btn-primary" onClick=${() => save({ action: 'remove', id: registered.id })}>해제 확인</button>
          </div>
        </div>
      ` : html`
        ${reading.phase === 'loading' && html`<p role="status">플러그인 목록을 읽고 있습니다.</p>`}
        ${reading.phase === 'failed' && html`
          <div className="sm-tools">
            <span role="alert">${reading.message}</span>
            <button type="button" className="btn-ghost" onClick=${() => setReload(value => value + 1)}>다시 읽기</button>
          </div>
        `}
        ${reading.phase === 'ready' && reading.catalog.warnings.length > 0 && html`
          <details className="sm-warnings">
            <summary>읽지 못한 항목 ${reading.catalog.warnings.length}개</summary>
            <ul>${reading.catalog.warnings.map(warning => html`
              <li key=${warning.entry}><code>${warning.entry}</code> · ${warning.reason}</li>
            `)}</ul>
          </details>
        `}
        ${reading.phase === 'ready' && !registered && html`
          <label className="sm-id">출처 ID
            <input value=${id} className="mono" spellCheck=${false}
              onInput=${(e: SyntheticEvent<HTMLInputElement>) => setId(e.currentTarget.value)} />
          </label>
        `}
        ${(reading.phase === 'ready' || (reading.phase === 'failed' && saved.length > 0)) && html`
          <${MarketplacePlugins} plugins=${reading.phase === 'ready' ? reading.catalog.plugins : []}
            saved=${saved} chosen=${chosen}
            toggle=${(name: string) => choose(chosen.includes(name)
              ? chosen.filter(p => p !== name) : [...chosen, name])} />
          <div className="sm-actions">
            <span>플러그인 ${chosen.length}개 선택</span>
            <div className="sm-tools">
              ${changed && html`<button type="button" className="btn-ghost" onClick=${() => choose(saved)}>변경 취소</button>`}
              <button type="button" className="btn-primary" disabled=${!id.trim() || (reading.phase === 'failed' && !changed)}
                onClick=${submit}>${busy ? '저장 중…' : registered
                  ? changed ? '선택 저장' : '스킬 다시 적용'
                  : chosen.length ? '등록하고 연결' : '출처만 등록'}</button>
            </div>
          </div>
        `}
      `}
    </fieldset>
  `
}

function message(change: Change, receipt: Receipt) {
  const counts = receipt.published
  const action = change.action === 'remove' ? '등록을 해제했습니다.' : '설정을 저장했습니다.'
  const detail = !counts || change.action === 'remove' || !change.plugins.length ? [] : [
    `스킬 ${counts.active}개 사용 가능`,
    counts.shadowed ? `기존 이름과 중복 ${counts.shadowed}개` : '',
    counts.rejected ? `문서 오류 ${counts.rejected}개` : '',
    counts.unavailable ? `읽지 못한 경로 ${counts.unavailable}개` : '',
  ].filter(Boolean)
  return [action, detail.join(' · '), ...receipt.warnings].filter(Boolean).join(' ')
}

interface Props { readonly epoch: number; readonly refreshSkills: () => void }
export function SkillMarketplaces({ epoch, refreshSkills }: Props) {
  const [inventory, setInventory] = useState<Inventory | null>(null)
  const [source, setSource] = useState<Source | null>(null)
  const [request, setRequest] = useState<{ focus?: string }>({})
  const [dirty, setDirty] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [busy, setBusy] = useState(false)
  const alive = useRef(true)
  const pending = useRef(false)
  useEffect(() => {
    alive.current = true
    return () => { alive.current = false }
  }, [])
  useEffect(() => {
    const visit = new AbortController()
    setInventory(null)
    setDirty(false)
    setError('')
    void listMarkets(visit.signal).then(result => {
      if (visit.signal.aborted || !current(epoch)) return
      if (!result.ok) return setError(result.error.message)
      const { registered, discovered } = result.value
      setSource(registered.find(m => m.id === request.focus) ?? registered[0] ?? discovered[0] ?? null)
      setInventory(result.value)
    })
    return () => visit.abort()
  }, [epoch, request])

  function select(next: Source | null) {
    setNotice('')
    setError('')
    setSource(next)
  }

  async function save(change: Change) {
    if (pending.current || !inventory || !current(epoch)) return
    pending.current = true
    setBusy(true)
    setError('')
    setNotice('')
    const result = await saveMarket(inventory.revision, change)
    pending.current = false
    if (!current(epoch)) return
    if (result.ok) refreshSkills()
    if (!alive.current) return
    setBusy(false)
    if (!result.ok) {
      setError(result.error.kind === 'conflict_cas'
        ? '설정이 변경되었습니다. 다시 불러온 뒤 선택을 확인하세요.' : result.error.message)
      return
    }
    setNotice(message(change, result.value))
    setRequest({ focus: change.id })
  }

  function row(item: Inventory['discovered'][number] | Registered) {
    const key = identity(item)
    const selected = source !== null && identity(source) === key
    return html`
      <button type="button" key=${key} aria-pressed=${selected} className="sm-source"
        disabled=${busy || (dirty && !selected)} onClick=${() => select(item)} title=${item.path}>
        <span>${providers[item.provider]}</span>
        <strong>${'id' in item ? item.id : item.label}</strong>
        ${'id' in item && html`<span className="sm-count">${item.plugins.length}개 연결</span>`}
      </button>
    `
  }

  function option(item: Inventory['discovered'][number] | Registered) {
    const key = identity(item)
    return html`<option key=${key} value=${key}>
      ${providers[item.provider]} · ${'id' in item ? item.id : item.label}
    </option>`
  }

  const items = inventory ? [...inventory.registered, ...inventory.discovered] : []
  const picked = source ? identity(source) : ''

  return html`
    <section className="skill-marketplace" aria-label="스킬 마켓플레이스">
      <div className="sm-head">
        <p>신뢰하는 플러그인의 스킬만 읽기 전용으로 연결합니다. 앱 설정은 유지되며 MCP 서버와 훅은 실행하지 않습니다.</p>
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => {
          setNotice('')
          setRequest({})
        }}>
          <${RefreshCw} size=${15} aria-hidden="true" /> ${dirty ? '변경을 버리고 다시 불러오기' : '다시 불러오기'}
        </button>
      </div>
      ${notice && html`<div className="sm-note" role="status">${notice}</div>`}
      ${error && html`<div className="ap-error" role="alert">${error}</div>`}
      ${inventory?.warnings.map(w => html`<div key=${w} className="ap-error sev-warn">${w}</div>`)}
      ${!inventory && !error && html`<p role="status">서버의 출처를 확인하고 있습니다.</p>`}
      ${inventory && html`<div className="sm-grid">
        <aside className="sm-list" aria-label="마켓플레이스 출처">
          <select className="sm-picker" aria-label="출처 선택" value=${picked}
            disabled=${busy || dirty} onChange=${(event: SyntheticEvent<HTMLSelectElement>) =>
              select(items.find(item => identity(item) === event.currentTarget.value) ?? null)}>
            ${!items.some(item => identity(item) === picked) && html`
              <option value=${picked}>${source ? '직접 입력한 경로' : '출처 선택'}</option>
            `}
            ${inventory.registered.length > 0 && html`
              <optgroup label="등록한 출처">${inventory.registered.map(option)}</optgroup>
            `}
            ${inventory.discovered.length > 0 && html`
              <optgroup label="이 서버에서 발견">${inventory.discovered.map(option)}</optgroup>
            `}
          </select>
          <button type="button" className="btn-ghost" aria-pressed=${!source} disabled=${busy || dirty}
            onClick=${() => select(null)}><${FolderPlus} size=${16} aria-hidden="true" /> 직접 등록</button>
          <h3>등록한 출처 · ${inventory.registered.length}</h3>
          ${inventory.registered.map(row)}
          <h3>이 서버에서 발견 · ${inventory.discovered.length}</h3>
          ${inventory.discovered.map(row)}
          ${dirty && html`<p>선택을 저장하거나 취소하면 다른 출처로 이동할 수 있습니다.</p>`}
        </aside>
        <div className="sm-detail">
          ${source
            ? html`<${MarketEditor} key=${identity(source)} source=${source} epoch=${epoch} busy=${busy}
                save=${save} dirty=${setDirty} />`
            : html`<${SourceForm} inspect=${(location: Location) =>
                select(inventory.registered.find(m => identity(m) === identity(location)) ?? location)} />`}
        </div>
      </div>`}
    </section>
  `
}
