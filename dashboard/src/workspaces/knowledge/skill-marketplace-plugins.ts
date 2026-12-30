import { useState, type SyntheticEvent } from 'react'
import { Search } from 'lucide-react'
import { html } from '../../lib/html'
import type { Plugin } from './skill-marketplace-api'

interface Props {
  readonly plugins: readonly Plugin[]
  readonly saved: readonly string[]
  readonly chosen: readonly string[]
  readonly toggle: (name: string) => void
}

function PackageNames({ plugin }: { readonly plugin: Plugin }) {
  if (!plugin.packages.length) return html`<span className="sm-reason">${plugin.reason}</span>`
  if (plugin.packages.length === 1) return html`<span className="sm-reason mono">${plugin.packages[0]}</span>`
  return html`
    <details className="sm-packages">
      <summary>스킬 폴더 ${plugin.packages.length}개</summary>
      <div className="sm-tags">${plugin.packages.map(name => html`<code key=${name}>${name}</code>`)}</div>
    </details>
  `
}

export function MarketplacePlugins({ plugins, saved, chosen, toggle }: Props) {
  const [query, setQuery] = useState('')
  const [onlyChosen, setOnlyChosen] = useState(false)
  const term = query.trim().toLocaleLowerCase()
  // Keep a disconnected or missing plugin addressable, even when the
  // marketplace no longer lists it. Unchecking it removes that selection.
  const missing: Plugin[] = saved.filter(name => !plugins.some(p => p.name === name)).map(name => ({
    name, state: 'unavailable', packages: [], reason: '현재 목록에서 찾지 못했습니다. 선택을 해제할 수 있습니다.',
  }))
  const matches = [...missing, ...plugins].filter(plugin =>
    (!onlyChosen || chosen.includes(plugin.name))
    && (!term || [plugin.name, ...plugin.packages].some(name => name.toLocaleLowerCase().includes(term))),
  )
  const selectable = (p: Plugin) => p.state === 'available' || saved.includes(p.name)
  const rows = matches.filter(selectable)
  const blocked = matches.filter(p => !selectable(p))
  return html`
    <div className="sm-tools">
      <label className="sm-search">
        <${Search} size=${16} aria-hidden="true" />
        <input type="search" aria-label="플러그인 또는 스킬 검색" placeholder="플러그인 또는 스킬 검색"
          value=${query} onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
      </label>
      <button type="button" className="btn-ghost" aria-pressed=${onlyChosen}
        onClick=${() => setOnlyChosen(!onlyChosen)}>선택만 보기 · ${chosen.length}</button>
    </div>
    <div className="sm-plugins" role="group" aria-label="연결할 플러그인">
      ${rows.map(p => html`
        <div key=${p.name} className="sm-plugin" data-chosen=${chosen.includes(p.name)}>
          <label>
            <input type="checkbox" checked=${chosen.includes(p.name)} onChange=${() => toggle(p.name)} />
            <strong>${p.name}</strong>
          </label>
          <${PackageNames} plugin=${p} />
        </div>
      `)}
      ${!matches.length && html`<p className="dtable-absent">${onlyChosen && !chosen.length
        ? '선택한 플러그인이 없습니다.' : '조건에 맞는 플러그인이 없습니다.'}</p>`}
      ${blocked.length > 0 && html`
        <details className="sm-blocked" key=${term} open=${Boolean(term) || rows.length === 0}>
          <summary>연결할 수 없는 플러그인 ${blocked.length}개</summary>
          ${blocked.map(p => html`<div className="sm-plugin" key=${p.name}>
            <strong>${p.name}</strong><span className="sm-reason">${p.reason}</span>
          </div>`)}
        </details>
      `}
    </div>
  `
}
