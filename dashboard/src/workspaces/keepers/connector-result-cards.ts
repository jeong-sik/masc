import { useState, type ReactNode } from 'react'
import {
  Activity, BookOpen, CalendarDays, ChevronUp, CircleDot, CodeXml, Database, ExternalLink, File, FileText, Folder,
  GitPullRequest, Link2, ListTodo, Mail, MessageSquare, Monitor, Music, Palette, Hash,
  CircleCheck, Circle, FileSpreadsheet, FileImage, FileAudio, FileVideo, Presentation, UserRound, GitBranch,
  CalendarClock, PanelsTopLeft, Paperclip, ArrowRight, MessagesSquare,
  Rocket, Server, Smartphone, TestTube2, TriangleAlert, Video,
} from 'lucide-react'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import type { AttachmentRef } from '../../api/attachments'
import { AtlassianCard } from './connector-atlassian-card'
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
import './connector-service-views.css'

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
    case 'occurrences': {
      const max = preview.buckets.reduce((peak, [, n]) => Math.max(peak, n), 1)
      const label = `${preview.period} · 발생 수 ${preview.buckets.map(([, n]) => n).join(', ')}`
      return html`
        <div className="connector-occurrences" role="img" aria-label=${label}>
          <small>${preview.period}</small>
          <div dir="ltr">${preview.buckets.map(([time, n]) => html`
            <span key=${time} title=${`${time} · ${n}건`}>
              <i style=${{ height: `${n / max * 100}%` }}></i>
            </span>`)}
          </div>
        </div>
      `
    }
    case 'swatches':
      return html`
        ${preview.layout && html`
          <figure className="connector-layout">
            <svg role="img" aria-label=${item.title + ' 단색 레이어 배치'}
              viewBox=${`0 0 ${preview.layout.width} ${preview.layout.height}`}>
              ${preview.layout.layers.map((layer, i) => html`<rect key=${i} ...${layer} />`)}
            </svg>
            <figcaption>단색 레이어 배치</figcaption>
          </figure>
        `}
        ${preview.colors.length > 0 && html`<div className="connector-swatches" role="group" aria-label="채우기 색상">
          ${preview.colors.map(color => html`<span key=${color} className="mono">
            <i style=${{ backgroundColor: color }} aria-hidden="true" />${color}
          </span>`)}
        </div>`}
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
    || field === 'replies' || field === 'files' || field === 'comments' || field === 'version'
    || field === 'runNumber' || field === 'words' || field === 'sections' || field === 'views' || field === 'messages' || field === 'attachments'
    || ((field === 'level' || field === 'code') && /^\d+$/.test(value))
  return label ? columnNames[field] + ' ' + value : value
}

function itemMark(item: ConnectorItem, index: number) {
  const { kind, metadata } = item
  if (kind === 'message') return html`<span className="connector-avatar" aria-hidden="true">${Array.from(item.title)[0]}</span>`
  if (kind === 'track' && item.preview?.kind !== 'timeline') {
    return html`<span className="connector-index tnum" aria-hidden="true">${index + 1}</span>`
  }
  if (kind === 'event' && metadata.start) {
    const parts = /^(\d{4})-(\d{2})-(\d{2})(?:T|$)/.exec(metadata.start)
    if (parts) return html`<span className="connector-date" aria-hidden="true">
      <small>${Number(parts[2])}월</small><b>${parts[3]}</b>
    </span>`
  }
  let Icon = iconFor[kind]
  if (kind === 'task' && metadata.status) Icon = metadata.status === '완료' ? CircleCheck : Circle
  if (kind === 'file') {
    const mime = metadata.type
    if (mime?.startsWith('audio/')) Icon = FileAudio
    else if (mime?.startsWith('image/')) Icon = FileImage
    else if (mime?.startsWith('video/')) Icon = FileVideo
    else if (mime === 'application/vnd.google-apps.document') Icon = FileText
    else if (mime === 'application/vnd.google-apps.spreadsheet') Icon = FileSpreadsheet
    else if (mime === 'application/vnd.google-apps.presentation') Icon = Presentation
  }
  return html`<span className="connector-icon"><${Icon} size=${18} aria-hidden="true" /></span>`
}

const fieldIcons: Partial<Record<Dimension, typeof UserRound>> = {
  assignee: UserRound, author: UserRound, owner: UserRound, sender: UserRound, channel: Hash,
  updated: CalendarClock, branch: GitBranch, head: GitBranch, space: PanelsTopLeft,
  attachments: Paperclip, replies: MessagesSquare, base: ArrowRight,
}

function Metadata({ item, fields }: { readonly item: ConnectorItem; readonly fields: readonly Dimension[] }) {
  return html`
    <div className="connector-meta">
      ${item.timestamp && html`<time dateTime=${item.timestamp} title=${item.timestamp}>${item.timestamp.slice(0, 16).replace('T', ' ')} UTC</time>`}
      ${fields.map(field => {
        const Symbol = field === 'channel' && item.kind === 'message' ? undefined : fieldIcons[field]
        const value = item.metadata[field]
        return html`<span key=${field} data-field=${field} title=${columnNames[field]}
          data-value=${field === 'status' || field === 'level' ? value : undefined}>
          ${Symbol && html`<${Symbol} size=${13} aria-hidden="true" />`}
          ${(field === 'firstSeen' || field === 'lastSeen') && html`<small>${columnNames[field]}</small>`}
          <bdi>${cardMetadata(field, value)}</bdi>
        </span>`
      })}
    </div>
  `
}

function ResultRow({ item, service, index }: {
  readonly item: ConnectorItem
  readonly service: Service
  readonly index: number
}) {
  const [open, setOpen] = useState(false)
  const destination = serviceName[service]
  const metadata = (Object.keys(item.metadata) as Dimension[]).filter(field =>
    !((field === 'host' || field === 'service') && item.metadata[field] === item.title))
  return html`
    <li className="connector-row" data-kind=${item.kind} data-open=${open}>
      ${itemMark(item, index)}
      <div className="connector-entry">
        ${item.preview?.kind === 'video' ? visual(item) : item.href ? html`
          <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}
            aria-label=${item.title} aria-description=${destination + '에서 열기 · 새 탭'}>
            <bdi>${item.title}</bdi>
            <span className="connector-source">${destination}에서 열기 <${ExternalLink} size=${14} aria-hidden="true" /></span>
          </a>
        ` : html`<strong><bdi>${item.title}</bdi></strong>`}
        ${!open && (metadata.length > 0 || item.timestamp) && html`
          <${Metadata} item=${item} fields=${metadata} />
        `}
      </div>
      ${item.preview && item.preview.kind !== 'video' && visual(item)}
      ${item.excerpt && !open && html`<p dir="auto">${item.excerpt}</p>`}
      ${(item.excerpt || item.bodyText || metadata.length > 0 || item.timestamp) && item.kind !== 'video' && html`
        <button type="button" className="connector-local" aria-expanded=${open}
          aria-label=${item.title + (open ? ' 접기' : ' 여기서 보기')} onClick=${() => setOpen(!open)}>
          <${open ? ChevronUp : BookOpen} size=${14} aria-hidden="true" />
          ${open ? '접기' : '여기서 보기'}
        </button>
        ${open && html`
          <div className="connector-detail">
            ${(item.bodyText || item.excerpt) && html`
              ${item.textLabel && html`<small>${item.textLabel}</small>`}
              <p dir="auto">${item.bodyText ?? item.excerpt}</p>
            `}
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
    <ul>${items.slice(0, visible).map((item, index) => service === 'atlassian'
      ? html`<${AtlassianCard} item=${item} key=${index} />`
      : html`<${ResultRow} item=${item} service=${service} index=${index} key=${index} />`)}</ul>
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

export function ConnectorOutput({ result, inChat = false, inTimeline = false, attachments, gallery, template, originalLabel, children }: {
  readonly result: ConnectorResult | null
  readonly gallery?: ToolImagePage
  readonly template?: Pick<ConnectorResult, 'service' | 'operation'>
  readonly inChat?: boolean
  readonly inTimeline?: boolean
  readonly originalLabel?: string
  readonly attachments?: readonly AttachmentRef[]
  readonly children: ReactNode
}) {
  const [readOriginal, setReadOriginal] = useState(false)
  return html`
    ${result && !(gallery && result.kind === 'images') && html`
      <${ConnectorResultCards} result=${result} showLabel=${!inChat && !inTimeline} attachments=${attachments} />
    `}
    ${gallery && html`
      <${ToolResultGallery} gallery=${gallery} inTimeline=${inTimeline} label=${
        !inChat && !inTimeline && template && (!result || result.kind === 'images')
          ? html`<${ConnectorLabel} service=${template.service}
              operation=${`${template.operation} · ${gallery.images.length}장`} />`
          : undefined
      } />
    `}
    <details className="connector-original" onToggle=${inTimeline
      ? (event: { currentTarget: HTMLDetailsElement }) => setReadOriginal(event.currentTarget.open)
      : undefined}>
      <summary>${inChat ? '입력과 ' : ''}${originalLabel ?? '결과 원문'}</summary>
      ${(!inTimeline || readOriginal) && children}
    </details>
  `
}
