import { useState, type ReactNode } from 'react'
import {
  Activity, BookOpen, CalendarDays, ChevronUp, CircleDot, CodeXml, Database, ExternalLink, File, FileText, Folder,
  GitPullRequest, Link2, ListTodo, Mail, MessageSquare, Monitor, Music, Palette,
  Rocket, Server, Smartphone, TestTube2, TriangleAlert, Video,
} from 'lucide-react'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import type { AttachmentRef } from '../../api/attachments'
import { ConnectorGallery } from './connector-gallery'
import { ToolResultGallery } from './tool-result-gallery'
import type { ToolImagePage } from './tool-result-images'
import { YoutubeEmbedCard } from '../../components/attachments/attachment-cards'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { ConnectorMetrics } from './connector-metric-view'
import { ConnectorReader } from './connector-reader'
import { ConnectorWideView } from './connector-wide-view'
import { columnNames, serviceName, type Clip, type Dimension, type Service, type ConnectorItem, type ConnectorResult } from './connector-model'
import { ConnectorItemViews } from './connector-item-views'
import { ConnectorSheet } from './connector-sheet'
import './connector-result-cards.css'

const iconFor = {
  page: FileText, issue: CircleDot, pull_request: GitPullRequest, file: File, reference: Link2,
  deployment: Rocket, instance: Server, log: Activity, alert: TriangleAlert, database: Database,
  track: Music, video: Video, design: Palette, diagnostic: CodeXml, device: Smartphone, browser: Monitor, test: TestTube2,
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

// Release each lane when its clip ends. A touching pair can share a lane,
// while simultaneous clips remain separately visible and accessible.
function timeline(clips: readonly Clip[]) {
  const starts = [...clips].sort((a, b) => a.start - b.start)
  const ends = [...clips].sort((a, b) => (a.start + a.duration) - (b.start + b.duration))
  const assigned = new Map<Clip, number>()
  const free: number[] = []
  let next = 0
  let lanes = 0
  for (const clip of starts) {
    while (next < ends.length && ends[next]!.start + ends[next]!.duration <= clip.start) {
      free.push(assigned.get(ends[next++]!)!)
    }
    assigned.set(clip, free.pop() ?? lanes++)
  }
  return { assigned, lanes }
}

function visual(item: ConnectorItem) {
  const preview = item.preview
  if (!preview) return null
  switch (preview.kind) {
    case 'video':
      return html`<${YoutubeEmbedCard} key=${preview.videoId} videoId=${preview.videoId} label=${item.title} />`
    case 'code':
      return html`<pre dir="ltr" className="connector-snippet"><code>${preview.source}</code></pre>`
    case 'swatches':
      return html`
        <div className="connector-swatches" role="group" aria-label="채우기 색상">
          ${preview.colors.map(color => html`<span key=${color} className="mono">
            <i style=${{ backgroundColor: color }} aria-hidden="true" />${color}
          </span>`)}
        </div>
      `
    case 'timeline': {
      const { assigned, lanes } = timeline(preview.clips)
      return html`
        <div className="connector-timeline" dir="ltr">
          <div role="group" aria-label=${`${item.title} · 0–${preview.end}초`}
            style=${{ '--clip-lanes': Math.max(lanes, 1) }}>
            ${preview.clips.map((clip, i) => {
              const label = `${clip.name} · ${clip.start}초부터 ${clip.duration}초`
              return html`<span key=${i} role="img" aria-label=${label} title=${label}
                style=${{ '--clip-lane': assigned.get(clip), left: `${clip.start / preview.end * 100}%`, width: `${clip.duration / preview.end * 100}%` }}>
                  ${clip.name}
                </span>`
            })}
          </div>
          <small className="tnum">${preview.end}초</small>
        </div>
      `
    }
  }
}

function cardMetadata(field: Dimension, value: string | undefined) {
  if (value === undefined) return
  // Numeric diagnostic levels can use different scales across editors.
  // Keep the source value and label the field only in the card view.
  const label = field === 'endExclusive' || field === 'count' || field === 'users' || field === 'clips'
    || ((field === 'level' || field === 'code') && /^\d+$/.test(value))
  return label ? columnNames[field] + ' ' + value : value
}

function ResultRow({ item, service }: { readonly item: ConnectorItem; readonly service: Service }) {
  const [open, setOpen] = useState(false)
  const destination = service === 'atlassian'
    ? (item.kind === 'page' ? 'Confluence' : item.kind === 'issue' ? 'Jira' : 'Atlassian')
    : serviceName[service]
  const Icon = iconFor[item.kind]
  const metadata = (Object.keys(item.metadata) as Dimension[]).filter(field =>
    !((field === 'host' || field === 'service') && item.metadata[field] === item.title))
  return html`
    <li className="connector-row" data-kind=${item.kind} data-open=${open}>
      <span className="connector-icon"><${Icon} size=${17} aria-hidden="true" /></span>
      <div className="connector-entry">
        ${item.preview?.kind === 'video' ? visual(item) : item.href ? html`
          <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}
            aria-label=${item.title} aria-description=${destination + '에서 열기 · 새 탭'}>
            <bdi>${item.title}</bdi>
            <span className="connector-source">${destination}에서 열기 <${ExternalLink} size=${14} aria-hidden="true" /></span>
          </a>
        ` : html`<strong><bdi>${item.title}</bdi></strong>`}
        ${(metadata.length > 0 || item.timestamp) && html`
          <div className="connector-meta">
            ${item.timestamp && html`<time dateTime=${item.timestamp}>${item.timestamp}</time>`}
            ${metadata.map(field => html`
              <bdi key=${field} data-field=${field} title=${columnNames[field]}>${cardMetadata(field, item.metadata[field])}</bdi>
            `)}
          </div>
        `}
      </div>
      ${item.preview && item.preview.kind !== 'video' && visual(item)}
      ${item.excerpt && !open && html`<p dir="auto">${item.excerpt}</p>`}
      ${(item.excerpt || metadata.length > 0 || item.timestamp) && item.kind !== 'video' && html`
        <button type="button" className="connector-local" aria-expanded=${open}
          aria-label=${item.title + (open ? ' 접기' : ' 여기서 보기')} onClick=${() => setOpen(!open)}>
          <${open ? ChevronUp : BookOpen} size=${14} aria-hidden="true" />
          ${open ? '접기' : '여기서 보기'}
        </button>
        ${open && html`
          <div className="connector-detail">
            ${item.excerpt && html`<p dir="auto">${item.excerpt}</p>`}
            <dl>
              ${item.timestamp && html`<div><dt>시각 (UTC)</dt><dd>${item.timestamp}</dd></div>`}
              ${metadata.map(field => html`<div key=${field}><dt>${columnNames[field]}</dt>
                <dd><bdi>${item.metadata[field]}</bdi></dd></div>`)}
            </dl>
          </div>
        `}
      `}
    </li>
  `
}

function Cards({ items, service }: { readonly items: readonly ConnectorItem[]; readonly service: Service }) {
  const [visible, setVisible] = useState(PREVIEW_ROWS)
  return html`
    <ul>${items.slice(0, visible).map((item, index) => html`
      <${ResultRow} item=${item} service=${service} key=${index} />
    `)}</ul>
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

function ConnectorResultCards({ result, showLabel = true, attachments }: {
  readonly result: ConnectorResult
  readonly showLabel?: boolean
  readonly attachments?: readonly AttachmentRef[]
}) {
  const { service, operation } = result
  const label = serviceName[service] + ' ' + operation
  const view = html`
    <section className="connector-results" data-service=${service} data-view=${result.kind} aria-label=${label}>
      ${showLabel && html`<${ConnectorLabel} service=${service} operation=${operation} />`}
      ${result.kind === 'images' && html`<${ConnectorGallery} images=${result.images} />`}
      ${result.kind === 'attachments' && html`
        ${result.title && html`<strong dir="auto">${result.title}</strong>`}
        <${AttachmentGallery} attachments=${[...(attachments ?? []), ...result.attachments]} compact=${!showLabel} />
      `}
      ${result.kind === 'metrics' && html`<${ConnectorMetrics} result=${result} />`}
      ${result.kind === 'sheet' && html`<${ConnectorSheet} sheet=${result} />`}
      ${result.kind === 'document' && html`<${ConnectorReader} doc=${result} />`}
      ${result.kind === 'list' && html`
        ${result.items.length === 0 && html`<p>${result.page
          ? '이 페이지에는 항목이 없습니다.' : '검색 결과가 없습니다.'}</p>`}
        ${result.page?.incomplete && html`<p>검색이 완료되지 않았습니다.</p>`}
        ${result.page?.more && html`<p>다음 페이지가 있습니다.</p>`}
        ${result.items.length > 0 && html`
          <${ConnectorItemViews} items=${result.items}>
            <${Cards} items=${result.items} service=${service} />
          <//>
        `}
      `}
    </section>
  `
  if (result.kind === 'images' || result.kind === 'attachments'
    || (result.kind === 'list' && (!result.items.length || result.items.some(item => item.preview?.kind === 'video')))) return view
  return html`<${ConnectorWideView} title=${label}>${view}<//>`
}

export function ConnectorOutput({ result, inChat = false, attachments, gallery, template, children }: {
  readonly result: ConnectorResult | null
  readonly gallery?: ToolImagePage
  readonly template?: Pick<ConnectorResult, 'service' | 'operation'>
  readonly inChat?: boolean
  readonly attachments?: readonly AttachmentRef[]
  readonly children: ReactNode
}) {
  return html`
    ${result && !(gallery && result.kind === 'images') && html`
      <${ConnectorResultCards} result=${result} showLabel=${!inChat} attachments=${attachments} />
    `}
    ${gallery && html`
      <${ToolResultGallery} gallery=${gallery} label=${
        !inChat && template && (!result || result.kind === 'images')
          ? html`<${ConnectorLabel} service=${template.service}
              operation=${`${template.operation} · ${gallery.images.length}장`} />`
          : undefined
      } />
    `}
    <details className="connector-original">
      <summary>${inChat ? '입력과 결과 원문' : '결과 원문'}</summary>
      ${children}
    </details>
  `
}
