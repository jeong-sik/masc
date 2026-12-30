import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { Info, FolderOpen, Layers, RefreshCw, ShieldCheck, Unplug } from 'lucide-react'
import { html } from '../../lib/html'
import { inspectMarket, providers, type Catalog, type Change, type Plugin } from './skill-marketplace-api'
import type { MarketDraft } from './skill-marketplace-session'
import { MarketDialog } from './skill-marketplace-dialog'
import { MarketplacePlugins } from './skill-marketplace-plugins'
import { ProviderIcon, type Source } from './skill-marketplace-sources'

type Read = { phase: 'loading' } | { phase: 'failed'; message: string } | { phase: 'ready'; catalog: Catalog }

interface EditorProps {
  readonly source: Source
  readonly busy: boolean
  readonly current: () => boolean
  readonly save: (change: Change) => void
  readonly draft: MarketDraft | null
  readonly edit: (next: Pick<MarketDraft, 'id' | 'chosen'> | null) => void
  readonly editPath: () => void
}

const empty: readonly Plugin[] = []
const noSelection: readonly string[] = []
const count = (n: number) => n.toLocaleString('ko-KR')

export function MarketEditor({ source, busy, current, save, draft, edit, editPath }: EditorProps) {
  const registered = 'id' in source ? source : null
  const saved = registered?.plugins ?? noSelection
  const chosen = draft?.chosen ?? saved
  const infoButton = useRef<HTMLButtonElement>(null)
  const [panel, setPanel] = useState<'info' | 'remove' | null>(null)
  const [reading, setReading] = useState<Read>({ phase: 'loading' })
  const [reload, setReload] = useState(0)
  const { provider, path } = source

  useEffect(() => {
    const visit = new AbortController()
    setReading({ phase: 'loading' })
    void inspectMarket({ provider, path }, visit.signal).then(result => {
      if (visit.signal.aborted || !current()) return
      setReading(result.ok ? { phase: 'ready', catalog: result.value }
        : { phase: 'failed', message: result.error.message })
    })
    return () => visit.abort()
  }, [current, path, provider, reload])

  const catalog = reading.phase === 'ready' ? reading.catalog : null
  // Removed names must remain selectable for disconnection, and must
  // contribute to the same totals in the filters and the heading.
  const plugins = useMemo(() => {
    const present = catalog?.plugins ?? empty
    const found = new Set(present.map(plugin => plugin.name))
    const missing: Plugin[] = [...new Set([...saved, ...chosen])].filter(name => !found.has(name)).map(name => ({
      name, state: 'unavailable', packages: [], reason: '현재 목록에 없습니다. 선택을 해제할 수 있습니다.',
    }))
    return [...missing, ...present]
  }, [catalog, saved, chosen])
  const name = catalog?.title ?? ('id' in source ? source.id : source.label) ?? providers[provider]
  const suggested = `${provider}-${name.replace(/[^a-zA-Z0-9_-]+/g, '-')}`
  const id = registered?.id ?? draft?.id ?? suggested
  const idValid = /^[A-Za-z0-9_-]+$/.test(id)
  const changed = draft !== null
  const available = plugins.filter(plugin => plugin.state === 'available')
  const folders = available.reduce((sum, plugin) => sum + plugin.packages.length, 0)
  const picked = available.filter(plugin => chosen.includes(plugin.name))
  const pickedFolders = picked.reduce((sum, plugin) => sum + plugin.packages.length, 0)
  const emptyInstall = provider === 'antigravity' && catalog?.plugins.length === 0
  const canEdit = (catalog && !emptyInstall) || (reading.phase !== 'loading' && saved.length > 0)

  function update(nextId: string, plugins: readonly string[]) {
    const unchanged = nextId === (registered?.id ?? suggested)
      && plugins.length === saved.length && plugins.every((value, index) => value === saved[index])
    edit(unchanged ? null : { id: nextId, chosen: plugins })
  }

  function submit() {
    if (registered) save({ action: 'select', id: registered.id, plugins: chosen })
    else save({ action: 'register', id, provider, path, plugins: chosen })
  }

  return html`
    <fieldset className="sm-editor" disabled=${busy} aria-label="출처 설정">
      <header className="sm-editor-head">
        <${ProviderIcon} provider=${provider} />
        <div className="sm-identity">
          <div className="sm-title" data-repeated=${'label' in source && name === source.label}>
            <h2 title=${name}><bdi>${name}</bdi></h2>
            ${registered && html`<span className="sm-registered">등록됨</span>`}
          </div>
          <p><span>${providers[provider]}${catalog && ' · '}</span>${catalog && `플러그인 ${count(plugins.length)}개 · 스킬 폴더 ${count(folders)}개`}</p>
        </div>
        <button type="button" ref=${infoButton} className="sm-info btn-ghost" aria-haspopup="dialog"
          onClick=${() => setPanel('info')}><${Info} size=${15} aria-hidden="true" />출처 정보</button>
      </header>
      ${panel === 'info' && html`
        <${MarketDialog} returnTo=${infoButton} title="출처 정보" close=${() => setPanel(null)}>
          <div className="sm-info-body">
            <span>서버 경로</span><code dir="ltr">${path}</code>
            ${registered
              ? html`<span>출처 ID</span><code>${registered.id}</code>`
              : catalog && !emptyInstall && html`
                <label>출처 ID
                  <input className="mono" value=${id} spellCheck=${false}
                    onInput=${(e: SyntheticEvent<HTMLInputElement>) => update(e.currentTarget.value, chosen)} />
                </label>
              `}
            <p>연결한 스킬은 서버에서 검증합니다. Keeper에는 설정에 따라 이름이나 설명이 먼저 보이고, 본문은 요청할 때 전달됩니다.</p>
            <p>원본 앱은 변경하지 않으며 MCP 서버와 훅은 실행하지 않습니다.</p>
          </div>
          ${!idValid && html`<p role="alert">출처 ID에는 영문, 숫자, - 및 _ 만 쓸 수 있습니다.</p>`}
          <div className="sm-dialog-actions">
            ${registered && html`
              <button type="button" className="btn-ghost sm-remove" onClick=${() => setPanel('remove')}>
                <${Unplug} size=${15} aria-hidden="true" /> 등록 해제
              </button>
            `}
            <button className="btn-ghost" type="button" onClick=${() => setPanel(null)}>완료</button>
          </div>
        <//>
      `}
      ${panel === 'remove' && registered && html`
        <${MarketDialog} returnTo=${infoButton} title="출처 등록 해제" close=${() => setPanel(null)}>
          <p>‘${registered.id}’ 출처와 저장한 플러그인 ${saved.length}개의 연결을 MASC에서 해제합니다.
            원본 앱과 파일은 그대로 유지됩니다.</p>
          <div className="sm-dialog-actions">
            <button type="button" className="btn-ghost" onClick=${() => setPanel(null)}>취소</button>
            <button type="button" className="btn-ghost sm-remove" onClick=${() => {
              setPanel(null)
              save({ action: 'remove', id: registered.id })
            }}>해제 확인</button>
          </div>
        <//>
      `}
      ${reading.phase === 'loading' && html`
        <div role="status" className="sm-loading">플러그인 목록을 불러오는 중…</div>
      `}
      ${reading.phase === 'failed' && html`
        <div className="sm-issue">
          <p role="alert">${reading.message}</p>
          <button type="button" className="btn-ghost" onClick=${() => setReload(n => n + 1)}>다시 읽기</button>
          ${!registered && html`<button type="button" className="btn-ghost" onClick=${editPath}>경로 변경</button>`}
        </div>
      `}
      ${emptyInstall && html`
        <div className="sm-empty">
          <${FolderOpen} size=${30} aria-hidden="true" />
          <strong>이 폴더에 Antigravity 플러그인이 없습니다</strong>
          <p>플러그인을 설치한 뒤 다시 확인하거나 plugin.json이 있는 폴더를 선택하세요.</p>
          <div>
            <button type="button" className="btn-ghost" onClick=${() => setReload(n => n + 1)}>
              <${RefreshCw} size=${14} aria-hidden="true" /> 다시 확인
            </button>
            ${!registered && html`<button type="button" className="btn-ghost" onClick=${editPath}>경로 변경</button>`}
          </div>
        </div>
      `}
      ${catalog && catalog.warnings.length > 0 && html`
        <details className="sm-issue">
          <summary>읽지 못한 항목 ${catalog.warnings.length}개</summary>
          <ul>${catalog.warnings.map(warning => html`
            <li key=${warning.entry}><code>${warning.entry}</code> · ${warning.reason}</li>
          `)}</ul>
        </details>
      `}
      ${canEdit && html`
        <${MarketplacePlugins} plugins=${plugins} saved=${saved} chosen=${chosen}
          toggle=${(key: string) => update(id,
            chosen.includes(key) ? chosen.filter(item => item !== key) : [...chosen, key])} />
        <div className="sm-actions">
          <div className="sm-total" aria-live="polite">
            <${chosen.length ? Layers : ShieldCheck} size=${18} aria-hidden="true" />
            <span><strong>${idValid ? `플러그인 ${count(chosen.length)}개 선택` : '출처 정보에서 ID를 확인하세요'}</strong>
              ${chosen.length > 0
                ? html`<small>스킬 폴더 ${count(pickedFolders)}개</small>`
                : html`<small>${registered ? '선택한 플러그인만 연결합니다.' : '출처만 먼저 등록할 수 있어요.'}</small>`}
            </span>
          </div>
          ${changed && html`<button type="button" className="btn-ghost" onClick=${() => edit(null)}>변경 취소</button>`}
          <button type="button" className=${chosen.length || changed ? 'btn-primary' : 'btn-ghost'}
            disabled=${!idValid || (reading.phase === 'failed' && !changed)}
            onClick=${submit}>${busy ? '저장 중…' : registered
              ? changed ? '선택 저장' : '스킬 다시 적용'
              : chosen.length ? '등록하고 연결' : '출처만 등록'}</button>
        </div>
      `}
    </fieldset>
  `
}
