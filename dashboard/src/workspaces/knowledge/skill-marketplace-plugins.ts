import { memo, useDeferredValue, useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { Check, ChevronRight, CircleAlert, Layers, Search, SearchX } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import type { Plugin } from './skill-marketplace-api'
import { MarketDialog } from './skill-marketplace-dialog'

interface Props {
  readonly plugins: readonly Plugin[]
  readonly saved: readonly string[]
  readonly chosen: readonly string[]
  readonly toggle: (name: string) => void
}

type Filter = 'available' | 'chosen' | 'blocked'

function SearchBox({ label, value, update }: {
  label: string; value: string; update: (next: string) => void
}) {
  return html`<label className="sm-search">
    <${Search} size=${17} aria-hidden="true" />
    <input type="search" aria-label=${label} placeholder=${label} value=${value}
      onInput=${(e: SyntheticEvent<HTMLInputElement>) => update(e.currentTarget.value)} />
  </label>`
}

const includes = (value: string, term: string) => value.toLocaleLowerCase().includes(term)
const labelOf = (plugin: Plugin) => plugin.display_name ?? plugin.name
const count = (n: number) => n.toLocaleString('ko-KR')

/** Only the open plugin has a package list in the DOM. The listing contains
 * directory names and optional manifest text, never SKILL.md contents. */
function Packages({ plugin, initialQuery, checked, toggle, close }: {
  plugin: Plugin; initialQuery: string; checked: boolean; toggle: () => void; close: () => void
}) {
  const [query, setQuery] = useState(initialQuery)
  const term = query.trim().toLocaleLowerCase()
  const names = plugin.packages.filter(name => includes(name, term))
  return html`
    <${MarketDialog} title=${labelOf(plugin)} close=${close}>
      <div className="sm-package-info">
        ${labelOf(plugin).toLowerCase() !== plugin.name.toLowerCase() && html`<code>${plugin.name}</code>`}
        ${plugin.description && html`<p>${plugin.description}</p>`}
        <p>이 플러그인을 선택하면 아래 폴더의 스킬을 함께 연결합니다.</p>
        <${SearchBox} label="포함된 스킬 검색" value=${query} update=${setQuery} />
      </div>
      <ul className="sm-package-list" aria-label="포함된 스킬 폴더">
        ${names.map((name, index) => html`
          <li key=${index}><${Layers} size=${14} aria-hidden="true" /><bdi>${name}</bdi></li>
        `)}
        ${!names.length && html`<li>검색 결과가 없습니다.</li>`}
      </ul>
      <div className="sm-dialog-actions">
        <span>스킬 폴더 ${count(plugin.packages.length)}개</span>
        <button type="button" className=${checked ? 'btn-ghost' : 'btn-primary'}
          onClick=${() => { toggle(); close() }}>${checked ? '선택 해제' : '플러그인 선택'}</button>
      </div>
    <//>
  `
}

function PluginCard({ plugin, checked, saved, term, toggle, inspect }: {
  plugin: Plugin; checked: boolean; saved: boolean; term: string
  toggle: () => void; inspect: (query: string) => void
}) {
  const enabled = plugin.state === 'available'
  const label = labelOf(plugin)
  const matched = term && plugin.packages.find(name => includes(name, term))
  const detail = matched || plugin.description || plugin.packages.slice(0, 2).join(' · ')
  return html`
    <article className="sm-plugin" data-chosen=${checked} data-available=${enabled}>
      <label className="sm-choice">
        <${IdentityMark} brand="tile" providerId=${plugin.name} providerLabel=${label} />
        <span className="sm-name">
          <strong title=${label}><bdi>${label}</bdi></strong>
          ${label.toLowerCase() !== plugin.name.toLowerCase() &&
            html`<small title=${plugin.name}><bdi>${plugin.name}</bdi></small>`}
        </span>
        ${enabled || saved
          ? html`<input type="checkbox" aria-label=${plugin.name} checked=${checked}
              disabled=${!enabled && !checked} onChange=${toggle} />`
          : html`<${CircleAlert} size=${16} className="sm-blocked-icon" aria-hidden="true" />`}
      </label>
      <p className=${enabled ? 'sm-description' : 'sm-reason'} title=${enabled ? detail : plugin.reason}>
        ${enabled ? html`<bdi>${detail}</bdi>` : plugin.reason}
      </p>
      <div className="sm-plugin-bottom">
        ${enabled && html`
          <button type="button" className="sm-inspect"
            aria-label=${`${plugin.name} 스킬 폴더 ${plugin.packages.length}개 보기`} aria-haspopup="dialog"
            onClick=${() => inspect(matched ? term : '')}>
            <${Layers} size=${14} aria-hidden="true" /> 스킬 ${count(plugin.packages.length)}개
            <${ChevronRight} size=${14} aria-hidden="true" />
          </button>
        `}
        ${saved && html`<span className="sm-saved" data-removed=${!checked}>
          <${Check} size=${14} aria-hidden="true" />${checked ? '저장됨' : '해제 예정'}
        </span>`}
      </div>
    </article>
  `
}

const labels = { available: '연결 가능', chosen: '선택', blocked: '연결 불가' } as const
const filters: readonly Filter[] = ['available', 'chosen', 'blocked']

// The search input updates synchronously. Only the list renders on the deferred query.
const Results = memo(function Results({ plugins, chosen, saved, term, toggle }: Props & { term: string }) {
  const [active, setActive] = useState<Filter>(() =>
    plugins.some(p => p.state === 'available') ? 'available' : 'blocked')
  const [detail, setDetail] = useState<{ plugin: Plugin; query: string } | null>(null)
  const selected = useMemo(() => new Set(chosen), [chosen])
  const stored = useMemo(() => new Set(saved), [saved])
  const missing: Plugin[] = saved.filter(name => !plugins.some(p => p.name === name)).map(name => ({
    name, state: 'unavailable', packages: [], reason: '현재 목록에 없습니다. 선택을 해제할 수 있습니다.',
  }))
  const inventory = [...missing, ...plugins]
  const broken = inventory.filter(p => p.state !== 'available' && selected.has(p.name))
  const matches = inventory.filter(p => !term || [p.name, labelOf(p), p.description ?? ''].some(v => includes(v, term))
    || p.packages.some(name => includes(name, term)))
  const groups = {
    available: matches.filter(p => p.state === 'available'),
    chosen: matches.filter(p => selected.has(p.name)),
    blocked: matches.filter(p => p.state !== 'available'),
  }
  const results = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (results.current) results.current.scrollTop = 0
  }, [term, active])
  const list = groups[active]
  const alternative = filters.find(key => key !== active && groups[key].length > 0)
  return html`
    <div className="sm-filters" role="group" aria-label="플러그인 표시">
      ${filters.map(key => html`
        <button type="button" key=${key} aria-pressed=${active === key} onClick=${() => setActive(key)}>
          ${labels[key]} <span>${count(groups[key].length)}</span>
        </button>
      `)}
    </div>
    ${broken.length > 0 && html`
      <p role="status" className="sm-issue">지금 연결할 수 없는 플러그인 ${broken.length}개가 선택돼 있습니다.
        ‘선택’에서 확인하세요.</p>
    `}
    <div ref=${results} className="sm-plugins" role="group" aria-label="플러그인 목록">
      ${list.map(plugin => html`
        <${PluginCard} key=${plugin.name} plugin=${plugin} checked=${selected.has(plugin.name)}
          saved=${stored.has(plugin.name)} term=${term} toggle=${() => toggle(plugin.name)}
          inspect=${(query: string) => setDetail({ plugin, query })} />
      `)}
      ${!list.length && html`
        <div className="sm-empty">
          <${SearchX} size=${26} aria-hidden="true" />
          <p role="status">${term ? '이 조건에 맞는 플러그인이 없습니다.'
            : active === 'chosen' ? '선택한 플러그인이 없습니다.'
            : active === 'blocked' ? '모든 플러그인을 연결할 수 있습니다.' : '연결 가능한 플러그인이 없습니다.'}</p>
          ${alternative && html`<button type="button" className="btn-ghost" onClick=${() => setActive(alternative)}>
            ${labels[alternative]} ${count(groups[alternative].length)}개 보기
          </button>`}
        </div>
      `}
    </div>
    ${detail && html`<${Packages} plugin=${detail.plugin} initialQuery=${detail.query}
      checked=${selected.has(detail.plugin.name)} toggle=${() => toggle(detail.plugin.name)}
      close=${() => setDetail(null)} />`}
  `
})

export function MarketplacePlugins(props: Props) {
  const [query, setQuery] = useState('')
  const term = useDeferredValue(query.trim().toLocaleLowerCase())
  return html`
    <div className="sm-browser">
      <${SearchBox} label="플러그인 또는 스킬 검색" value=${query} update=${setQuery} />
      <${Results} ...${props} term=${term} />
    </div>
  `
}
