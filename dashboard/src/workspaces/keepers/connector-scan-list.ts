import { useState, type Ref } from 'react'
import {
  ExternalLink, GitMerge, GitPullRequest, GitPullRequestClosed, GitPullRequestDraft,
} from 'lucide-react'
import { html } from '../../lib/html'
import {
  columnNames, serviceName, type ConnectorItem, type ConnectorPerson, type Dimension, type Service,
} from './connector-model'
import { AtlassianBody } from './connector-atlassian-body'
import {
  AtlassianDetails, issueTypeIcon, issueTypeTone, JiraThread, type IssueTypeTone,
} from './connector-atlassian-card'
import { ConnectorChangeView } from './connector-change-view'
import { bylines, ConnectorFiles, ConnectorPortrait } from './connector-people'
import { ConnectorProse } from './connector-prose'
import { statusVisual } from './connector-scan-status'
import './connector-scan-list.css'

export { statusVisual } from './connector-scan-status'

export const SCAN_PREVIEW_ROWS = 8

type ScanMarkTone = IssueTypeTone | 'merged' | 'open' | 'draft' | 'closed'

export function isScannableList(items: readonly ConnectorItem[]): boolean {
  return items.length >= 2 && items.every(item =>
    (item.kind === 'issue' || item.kind === 'pull_request')
    && Boolean(item.code)
    && !item.comment && !item.message && !item.mail && !item.agenda && !item.recording && !item.preview)
}

function scanSummary(item: ConnectorItem): string {
  const code = item.code
  if (!code) return item.title
  const prefix = code + ' · '
  const stripped = item.title.startsWith(prefix)
    ? item.title.slice(prefix.length).trim()
    : item.title === code ? '' : item.title.trim()
  if (stripped) return stripped
  return item.metadata.due ? '기한 ' + item.metadata.due : item.title
}

function rowMark(item: ConnectorItem): {
  readonly icon: typeof GitPullRequest
  readonly tone: ScanMarkTone
  readonly label: string
} {
  if (item.kind === 'pull_request') {
    const state = item.metadata.status?.trim().toLowerCase()
    if (state === 'merged') return { icon: GitMerge, tone: 'merged', label: '병합됨' }
    if (state === 'closed') return { icon: GitPullRequestClosed, tone: 'closed', label: '닫힘' }
    if (state === 'draft') return { icon: GitPullRequestDraft, tone: 'draft', label: '초안' }
    return { icon: GitPullRequest, tone: 'open', label: '열린 PR' }
  }
  const tone = issueTypeTone(item.metadata.type)
  const label = item.metadata.type
    ?? (tone === 'bug' ? '버그' : tone === 'story' ? '스토리' : tone === 'task' ? '작업' : '이슈')
  return { icon: issueTypeIcon(tone), tone, label }
}

function primaryPerson(item: ConnectorItem): ConnectorPerson | undefined {
  return item.people?.find(person => person.field === 'assignee')
    ?? item.people?.find(person => person.field === 'author')
    ?? item.people?.[0]
}

function codeColumnCh(items: readonly ConnectorItem[], showScope: boolean): number {
  let longestCode = 6
  let longestScope = 0
  for (const item of items) {
    const codeLen = (item.code?.length ?? 0) + 1
    if (codeLen > longestCode) longestCode = codeLen
    if (showScope) {
      const scopeLen = itemScope(item)?.length ?? 0
      if (scopeLen > longestScope) longestScope = scopeLen
    }
  }
  const code = Math.min(longestCode, 14)
  return showScope ? Math.min(code + longestScope + 4, 26) : code
}

export function itemScope(item: ConnectorItem): string | undefined {
  const raw = item.metadata.project ?? item.metadata.space
  if (!raw) return undefined
  const code = item.code
  if (code && code.toLowerCase().startsWith(raw.toLowerCase() + '-')) return undefined
  return raw
}

export function hasMultipleScopes(items: readonly ConnectorItem[]): boolean {
  const scopes = new Set<string>()
  for (const item of items) {
    const scope = itemScope(item)
    if (scope) scopes.add(scope)
    if (scopes.size > 1) return true
  }
  return false
}

function focusRevealedRow(button: HTMLButtonElement | null) {
  // Collapsing the last page can move its replacement above the chat viewport.
  button?.focus()
}

function ScanDetail({ item, service }: { readonly item: ConnectorItem; readonly service: Service }) {
  const fields = (Object.keys(item.metadata) as Dimension[]).filter(key =>
    key !== 'status'
    && !(key === 'comments' && item.comments?.length)
    && !(key === 'labels' && item.tags?.length))
  const destination = serviceName[service]
  return html`
    <div className="cr-scan-detail">
      <div className="cr-scan-detail-head">
        <strong className="cr-scan-detail-title"><bdi>${item.title}</bdi></strong>
        ${item.href && html`
          <a className="cr-scan-ext" href=${item.href} target="_blank" rel="noopener noreferrer"
            title=${item.href} aria-label=${`${item.title} · ${destination}에서 열기`}>
            <span>${destination}에서 열기</span>
            <${ExternalLink} size=${13} aria-hidden="true" />
          </a>
        `}
      </div>
      ${service === 'atlassian'
        ? html`<${AtlassianDetails} item=${item} fields=${fields} />`
        : html`
          ${item.body
            ? html`<${AtlassianBody} body=${item.body} href=${item.href} />`
            : item.bodyFormat && item.bodyText
              ? html`<${ConnectorProse} source=${item.bodyText} format=${item.bodyFormat} base=${item.href} fallback=${item.excerpt} />`
              : (item.bodyText || item.excerpt) && html`<p className="cr-scan-excerpt" dir="auto">${item.bodyText ?? item.excerpt}</p>`}
          ${fields.length > 0 && html`
            <dl className="cr-scan-facts">
              ${fields.map(key => html`
                <div key=${key}>
                  <dt>${columnNames[key]}</dt>
                  <dd>${bylines(item, key) ?? html`<bdi>${item.metadata[key]}</bdi>`}</dd>
                </div>`)}
            </dl>
          `}
          ${!!item.comments?.length && html`<${JiraThread} item=${item} />`}
        `}
      ${!!item.tags?.length && html`
        <div className="cr-scan-tags">
          ${item.tags.map((tag, i) => html`<span key=${`${tag}:${i}`}>${tag}</span>`)}
        </div>
      `}
      ${!!item.files?.length && html`<${ConnectorFiles} files=${item.files} />`}
      ${item.changes && html`<${ConnectorChangeView} changes=${item.changes} />`}
    </div>
  `
}

function ScanRow({ item, service, scope, hasAnyScope, hasAnyDiff, hasAnyPerson, activeStatus, onToggleStatus, toggleRef }: {
  readonly item: ConnectorItem
  readonly service: Service
  readonly scope?: string
  readonly hasAnyScope: boolean
  readonly hasAnyDiff: boolean
  readonly hasAnyPerson: boolean
  readonly activeStatus?: string
  readonly onToggleStatus?: (status: string) => void
  readonly toggleRef?: Ref<HTMLButtonElement>
}) {
  const [open, setOpen] = useState(false)
  const code = item.code ?? ''
  const summary = scanSummary(item)
  const mark = rowMark(item)
  const status = item.metadata.status
  const visual = status ? statusVisual(item) : null
  const person = primaryPerson(item)
  const added = item.kind === 'pull_request' ? item.metadata.added : undefined
  const deleted = item.kind === 'pull_request' ? item.metadata.deleted : undefined
  const diffLabel = [added && `추가 ${added}`, deleted && `삭제 ${deleted}`].filter(Boolean).join(', ')
  return html`
    <li className="cr-scan-item" data-open=${open}>
      <div className="cr-scan-row"
        data-has-diff=${hasAnyDiff || undefined}
        data-has-person=${hasAnyPerson || undefined}>
        <button
          ref=${toggleRef}
          type="button"
          className="cr-scan-toggle"
          data-has-scope=${hasAnyScope || undefined}
          aria-expanded=${open}
          aria-label=${(scope ? scope + ' · ' : '') + item.title + (open ? ' 접기' : ' 여기서 보기')}
          onClick=${() => setOpen(!open)}
        >
          <span className="cr-scan-type" data-type=${mark.tone} title=${mark.label} aria-hidden="true">
            <${mark.icon} size=${15} />
          </span>
          <span className="cr-scan-id">
            <span className="cr-scan-code">${code}</span>
            ${scope && html`<span className="cr-scan-scope" title=${scope}><bdi>${scope}</bdi></span>`}
          </span>
          <span className="cr-scan-title" title=${summary}><bdi>${summary}</bdi></span>
        </button>
        ${(added || deleted) && html`
          <span className="cr-scan-diff" aria-label=${diffLabel}>
            ${added && html`<span className="cr-scan-add">${added}</span>`}
            ${deleted && html`<span className="cr-scan-del">${deleted}</span>`}
          </span>
        `}
        ${status && visual && (onToggleStatus ? html`
          <button
            type="button"
            className="cr-status-pill"
            data-cat=${visual.category}
            aria-description=${visual.description}
            data-active=${activeStatus === status}
            aria-pressed=${activeStatus === status}
            title=${status + ' 상태로 목록 필터'}
            onClick=${() => onToggleStatus(status)}
          >
            <${visual.icon} size=${13} aria-hidden="true" />
            <span>${status}</span>
          </button>
        ` : html`
          <span className="cr-status-pill" data-cat=${visual.category} aria-description=${visual.description}>
            <${visual.icon} size=${13} aria-hidden="true" />
            <span>${status}</span>
          </span>
        `)}
        ${person && html`
          <span className="cr-scan-person" title=${`${columnNames[person.field]}: ${person.name}`}>
            <${ConnectorPortrait} key=${person.avatar ?? person.name} name=${person.name} avatar=${person.avatar} />
          </span>
        `}
      </div>
      ${open && html`<${ScanDetail} item=${item} service=${service} />`}
    </li>
  `
}

export interface ScanListProps {
  readonly items: readonly ConnectorItem[]
  readonly service: Service
  readonly showScope?: boolean
  readonly activeStatus?: string
  readonly onToggleStatus?: (status: string) => void
}

export function ScanList({ items, service, showScope, activeStatus, onToggleStatus }: ScanListProps) {
  const occurrences = new Map<string, number>()
  const rows = items.map(item => {
    const identity = JSON.stringify(item.href
      ?? [item.kind, item.metadata.project ?? item.metadata.space, item.code, item.title])
    const occurrence = occurrences.get(identity) ?? 0
    occurrences.set(identity, occurrence + 1)
    return { item, key: JSON.stringify([service, identity, occurrence]) }
  })
  const scope = JSON.stringify([service, activeStatus, rows.map(row => row.key)])
  type FocusTarget = number | 'more' | null
  const [preview, setPreview] = useState<{ scope: string; visible: number; focus: FocusTarget }>({
    scope, visible: SCAN_PREVIEW_ROWS, focus: null,
  })
  if (preview.scope !== scope) setPreview({ scope, visible: SCAN_PREVIEW_ROWS, focus: null })
  const visible = preview.scope === scope ? preview.visible : SCAN_PREVIEW_ROWS
  const focus = preview.scope === scope ? preview.focus : null
  const shown = rows.slice(0, visible)
  const hasAnyScope = showScope ?? hasMultipleScopes(items)
  const hasAnyDiff = items.some(item =>
    item.kind === 'pull_request' && Boolean(item.metadata.added || item.metadata.deleted))
  const hasAnyPerson = items.some(item => Boolean(primaryPerson(item)))
  const codeCh = codeColumnCh(items, hasAnyScope)
  return html`
    <div className="cr-scan-card" style=${{ '--cr-code-col': `${codeCh}ch` }}>
      ${items.length === 0
        ? html`<p className="cr-scan-empty">조건에 맞는 항목이 없습니다.</p>`
        : html`
          <ul className="cr-scan-list">
            ${shown.map(({ item, key }, index) => html`
              <${ScanRow}
                key=${key}
                item=${item}
                service=${service}
                scope=${hasAnyScope ? itemScope(item) : undefined}
                hasAnyScope=${hasAnyScope}
                hasAnyDiff=${hasAnyDiff}
                hasAnyPerson=${hasAnyPerson}
                activeStatus=${activeStatus}
                onToggleStatus=${onToggleStatus}
                toggleRef=${focus === index ? focusRevealedRow : undefined}
              />
            `)}
          </ul>
        `}
    </div>
    ${items.length > SCAN_PREVIEW_ROWS && html`
      <div className="connector-controls cr-scan-controls">
        ${items.length > visible && html`<button type="button" className="btn-ghost"
          ref=${focus === 'more' ? focusRevealedRow : undefined}
          onClick=${() => setPreview({ scope, visible: visible + SCAN_PREVIEW_ROWS, focus: visible })}>${items.length - visible <= SCAN_PREVIEW_ROWS
            ? `나머지 ${items.length - visible}건 보기`
            : `${SCAN_PREVIEW_ROWS}건 더 보기 · ${items.length - visible}건 남음`}</button>`}
        ${visible > SCAN_PREVIEW_ROWS && html`<button type="button" className="btn-ghost"
          onClick=${() => setPreview({ scope, visible: SCAN_PREVIEW_ROWS, focus: 'more' })}>접기</button>`}
      </div>
    `}
  `
}
