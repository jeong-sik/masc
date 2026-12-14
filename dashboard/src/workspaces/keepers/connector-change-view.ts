import { memo, useState, type ChangeEvent } from 'react'
import { ExternalLink, FileDiff, Search } from 'lucide-react'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { html } from '../../lib/html'
import type { ChangeSet, FileChange } from './connector-model'
import './connector-change-view.css'

function stats(file: FileChange) {
  return html`<span className="cc-count tnum">
    ${file.added !== undefined && html`<span>+${file.added}</span>`}
    ${file.deleted !== undefined && html`<span>−${file.deleted}</span>`}
  </span>`
}

function language(path?: string) {
  return path?.match(/\.([a-z0-9]+)$/i)?.[1]?.toLowerCase()
}

// Mount one patch at a time. Filtering a file list never starts a new
// request, and changing the selection in wide view keeps it on return.
const ActivePatch = memo(UnifiedDiffView)

export function ConnectorChangeView({ changes }: { readonly changes: ChangeSet }) {
  const paths = JSON.stringify(changes.files.map(file => [file.filename, file.previous]))
  return html`<${FileReview} key=${paths} changes=${changes} />`
}

function FileReview({ changes }: { readonly changes: ChangeSet }) {
  const [query, setQuery] = useState('')
  const [selectedIndex, select] = useState(0)
  const selected = changes.files[selectedIndex]
  const search = query.trim().toLowerCase()
  const visible = search ? changes.files.filter(file => [file.filename, file.previous].some(
    path => path?.toLowerCase().includes(search))) : changes.files
  const current = selected && visible.includes(selected) ? selected : visible[0]
  const label = changes.files.every(file => file.filename) ? `변경 파일 ${changes.files.length}개` : '코드 변경'
  return html`
    <div className="cc-review" role="group" aria-label="코드 변경">
      <header>
        <${FileDiff} size=${16} aria-hidden="true" /><strong>${label}</strong>
        ${changes.href ? html`<a href=${changes.href} target="_blank" rel="noopener noreferrer">
          <bdi>${changes.title ?? 'GitHub에서 열기'}</bdi><${ExternalLink} size=${13} aria-hidden="true" /></a>`
          : changes.title && html`<bdi>${changes.title}</bdi>`}
        ${changes.page?.total !== undefined && html`<small>전체 ${changes.page.total.toLocaleString()}개</small>`}
        ${changes.page?.more && html`<small>다음 페이지가 있습니다.</small>`}
        ${changes.incomplete && html`<small>일부 변경만 받았습니다.</small>`}
      </header>
      <div className="cc-layout">
        ${changes.files.length > 1 && html`
          <div className="cc-files">
            <label><${Search} size=${14} aria-hidden="true" />
              <input type="search" placeholder="파일 찾기" aria-label="변경 파일 찾기" value=${query}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
            </label>
            <div>
              ${visible.map((file, i) => html`<button key=${i} type="button" aria-pressed=${file === current}
                onClick=${() => select(changes.files.indexOf(file))} title=${file.filename}>
                <bdi>${file.filename ?? '파일 이름 미제공'}</bdi>${stats(file)}
              </button>`)}
            </div>
          </div>
        `}
        ${!current ? html`<span role="status">일치하는 파일이 없습니다.</span>` : html`
          <div className="cc-patch">
            ${(current.filename || current.status) && html`<div className="cc-path">
              ${current.status && html`<small>${current.status}</small>`}
              ${current.previous && html`<bdi>${current.previous}</bdi> → `}
              <bdi>${current.filename}</bdi>${!current.patch && stats(current)}
            </div>`}
            ${current.patch
              ? html`<${ActivePatch} key=${changes.files.indexOf(current)} diffText=${current.patch}
                  language=${language(current.filename)} allowSplit />`
              : html`<p>변경 코드가 응답에 없습니다.</p>`}
          </div>
        `}
      </div>
    </div>
  `
}
