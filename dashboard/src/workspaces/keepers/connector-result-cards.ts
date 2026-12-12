import { useState, type ReactNode } from 'react'
import { Activity, Database, Server, Rocket, TriangleAlert, File, FileText, GitPullRequest, CircleDot, ExternalLink, Link2, CalendarDays, Folder, ListTodo, Mail, MessageSquare } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { ConnectorMetrics } from './connector-metric-view'
import { ConnectorReader } from './connector-reader'
import { columnNames, serviceName, type Dimension, type ConnectorItem, type ConnectorResult } from './connector-model'
import { ConnectorItemViews } from './connector-item-views'
import { ConnectorSheet } from './connector-sheet'
import './connector-result-cards.css'

const iconFor = {
  page: FileText, issue: CircleDot, pull_request: GitPullRequest, file: File, reference: Link2,
  deployment: Rocket, instance: Server, log: Activity, alert: TriangleAlert, database: Database,
  task: ListTodo, mail: Mail, message: MessageSquare, event: CalendarDays, folder: Folder,
}

// Keep long searches compact, with the rest of the received rows available locally.
const PREVIEW_ROWS = 3

export function ConnectorLabel({ service, operation }: Pick<ConnectorResult, 'service' | 'operation'>) {
  return html`
    <span className="connector-label">
      <${IdentityMark} providerId=${service} providerLabel=${serviceName[service]} />
      <strong>${serviceName[service]}</strong>
      <span>${operation}</span>
    </span>
  `
}

function resultRow(item: ConnectorItem, index: number) {
  const Icon = iconFor[item.kind]
  const metadata = Object.keys(item.metadata) as Dimension[]
  return html`
    <li className="connector-row" key=${index} data-kind=${item.kind}>
      <span className="connector-icon"><${Icon} size=${17} aria-hidden="true" /></span>
      <div className="connector-entry">
        ${item.href ? html`
          <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}>
            <bdi>${item.title}</bdi>
            <${ExternalLink} size=${14} aria-hidden="true" />
          </a>
        ` : html`<strong><bdi>${item.title}</bdi></strong>`}
        ${(metadata.length > 0 || item.timestamp) && html`
          <div className="connector-meta">
            ${item.timestamp && html`<time dateTime=${item.timestamp}>${item.timestamp}</time>`}
            ${metadata.map(field => html`
              <bdi key=${field} data-field=${field} title=${columnNames[field]}>${item.metadata[field]}</bdi>
            `)}
          </div>
        `}
      </div>
      ${item.excerpt && html`<p dir="auto">${item.excerpt}</p>`}
    </li>
  `
}

function Cards({ items }: { readonly items: readonly ConnectorItem[] }) {
  const [visible, setVisible] = useState(PREVIEW_ROWS)
  if (!items.length) return html`<p>검색 결과가 없습니다.</p>`
  return html`
    <ul>${items.slice(0, visible).map(resultRow)}</ul>
    ${items.length > PREVIEW_ROWS && html`
      <div className="connector-controls">
        ${items.length > visible && html`<button type="button" className="btn-ghost"
          onClick=${() => setVisible(visible + PREVIEW_ROWS)}>${items.length - visible <= PREVIEW_ROWS
            ? `나머지 ${items.length - visible}건 보기` : `${PREVIEW_ROWS}건 더 보기 · ${items.length - visible}건 남음`}</button>`}
        ${visible > PREVIEW_ROWS && html`<button type="button" className="btn-ghost"
          onClick=${() => setVisible(PREVIEW_ROWS)}>접기</button>`}
      </div>
    `}
  `
}

function ConnectorResultCards({ result, showLabel = true }: {
  readonly result: ConnectorResult
  readonly showLabel?: boolean
}) {
  const { service, operation } = result
  const label = serviceName[service] + ' ' + operation
  return html`
    <section className="connector-results" aria-label=${label}>
      ${showLabel && html`<${ConnectorLabel} service=${service} operation=${operation} />`}
      ${result.kind === 'metrics' && html`<${ConnectorMetrics} result=${result} />`}
      ${result.kind === 'sheet' && html`<${ConnectorSheet} sheet=${result} />`}
      ${result.kind === 'document' && html`<${ConnectorReader} doc=${result} />`}
      ${result.kind === 'list' && html`
        <${ConnectorItemViews} items=${result.items}>
          <${Cards} items=${result.items} />
        <//>
      `}
    </section>
  `
}

export function ConnectorOutput({ result, inChat = false, children }: {
  readonly result: ConnectorResult
  readonly inChat?: boolean
  readonly children: ReactNode
}) {
  return html`
    <${ConnectorResultCards} result=${result} showLabel=${!inChat} />
    <details className="connector-original">
      <summary>${inChat ? '입력과 결과 원문' : '결과 원문'}</summary>
      ${children}
    </details>
  `
}
