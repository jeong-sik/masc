import { useMemo, type ReactNode } from 'react'
import { File, FileText, GitPullRequest, CircleDot, ExternalLink, Link2 } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { connectorResult, serviceName, type ConnectorItem, type ConnectorResult } from './connector-results'
import './connector-result-cards.css'

const iconFor = { page: FileText, issue: CircleDot, pull_request: GitPullRequest, file: File, reference: Link2 }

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
  return html`
    <li className="connector-row" key=${index}>
      <span className="connector-icon"><${Icon} size=${17} aria-hidden="true" /></span>
      <div className="connector-entry">
        ${item.href ? html`
          <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}>
            <bdi>${item.title}</bdi>
            <${ExternalLink} size=${14} aria-hidden="true" />
          </a>
        ` : html`<strong><bdi>${item.title}</bdi></strong>`}
        ${item.metadata.length > 0 && html`
          <div className="connector-meta">
            ${item.metadata.map((text, i) => html`<bdi key=${i}>${text}</bdi>`)}
          </div>
        `}
      </div>
      ${item.excerpt && html`<p dir="auto">${item.excerpt}</p>`}
    </li>
  `
}

function ConnectorResultCards({ result, showLabel = true }: {
  readonly result: ConnectorResult
  readonly showLabel?: boolean
}) {
  const { items, service, operation } = result
  const label = serviceName[service] + ' ' + operation
  return html`
    <section className="connector-results" aria-label=${label}>
      ${showLabel && html`<${ConnectorLabel} service=${service} operation=${operation} />`}
      ${items.length === 0
        ? html`<p>검색 결과가 없습니다.</p>`
        : html`<ul>${items.slice(0, PREVIEW_ROWS).map(resultRow)}</ul>`}
      ${items.length > PREVIEW_ROWS && html`
        <details>
          <summary>나머지 ${items.length - PREVIEW_ROWS}건 보기</summary>
          <ul>${items.slice(PREVIEW_ROWS).map(resultRow)}</ul>
        </details>
      `}
    </section>
  `
}

export function ConnectorOutput({ tool, text, inChat = false, children }: {
  readonly tool: string
  readonly text: string
  readonly inChat?: boolean
  readonly children: ReactNode
}) {
  const result = useMemo(() => connectorResult(tool, text), [tool, text])
  if (!result) return children
  return html`
    <${ConnectorResultCards} result=${result} showLabel=${!inChat} />
    <details className="connector-original">
      <summary>${inChat ? '입력과 결과 원문' : '결과 원문'}</summary>
      ${children}
    </details>
  `
}
