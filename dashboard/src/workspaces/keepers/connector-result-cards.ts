import { useState, type ReactNode } from 'react'
import {
  Activity, BookOpen, CalendarDays, ChevronUp, CircleDot, CodeXml, Database, ExternalLink, File, FileText, Folder,
  GitMerge, GitPullRequest, GitPullRequestClosed, GitPullRequestDraft, Link2, ListTodo, Mail, MessageSquare, Monitor, Music, Palette, Hash,
  CircleCheck, Circle, FileSpreadsheet, FileImage, FileAudio, FileVideo, Presentation, UserRound, GitBranch,
  CalendarClock, PanelsTopLeft, Paperclip, ArrowRight, MessagesSquare,
  Rocket, Server, Smartphone, TestTube2, TriangleAlert, Video,
} from 'lucide-react'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import type { AttachmentRef } from '../../api/attachments'
import { bylines, ConnectorFiles, itemPortrait } from './connector-people'
import { AtlassianCard } from './connector-atlassian-card'
import { ConnectorGallery } from './connector-gallery'
import { ToolResultGallery } from './tool-result-gallery'
import type { ConnectorPresentation } from './connector-recorded'
import { YoutubeEmbedCard } from '../../components/attachments/attachment-cards'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { ConnectorMetrics } from './connector-metric-view'
import { ConnectorReader } from './connector-reader'
import { ConnectorWideView } from './connector-wide-view'
import { columnNames, serviceName, type Clip, type Dimension, type Service, type ConnectorItem, type ConnectorResult } from './connector-model'
import { ConnectorItemViews, useConnectorItemView } from './connector-item-views'
import { isScannableList } from './connector-scan-list'
import { ConnectorSlackBody } from './connector-slack-body'
import { slackEmoji } from './connector-slack-text'
import { ActionSteps, LogOutput, OccurrenceChart, statusTone } from './connector-operation-views'
import { Artwork, FrameDiagram, RecordingRow } from './connector-studio-cards'
import { ConnectorProperties } from './connector-properties'
import { ConnectorLetter } from './connector-letter'
import { ConnectorAgenda } from './connector-agenda'
import { ConnectorProse } from './connector-prose'
import { ConnectorChangeView } from './connector-change-view'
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
      return html`
        ${preview.poster && html`<${Artwork} key=${preview.poster} src=${preview.poster} label=${item.title + ' 썸네일'} poster />`}
        <${YoutubeEmbedCard} key=${preview.videoId} videoId=${preview.videoId} label=${item.title} />
      `
    case 'code':
      return html`<pre dir="ltr" className="connector-snippet"><code>${preview.source}</code></pre>`
    case 'occurrences': return html`<${OccurrenceChart} period=${preview.period} buckets=${preview.buckets} />`
    case 'swatches':
      return html`
        ${preview.layout && html`<${FrameDiagram} title=${item.title} layout=${preview.layout} />`}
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

const localTime = new Intl.DateTimeFormat('ko-KR', {
  year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  timeZoneName: 'short',
})

function messageTime(timestamp: string) {
  const date = new Date(timestamp)
  return Number.isFinite(date.getTime()) ? localTime.format(date) : timestamp
}

function cardMetadata(field: Dimension, value: string | undefined) {
  if (value === undefined) return
  if (field === 'commit' && /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/i.test(value)) return value.slice(0, 8)
  if (field === 'size' && /^\d+ B$/.test(value)) {
    const bytes = Number(value.slice(0, -2))
    if (Number.isSafeInteger(bytes) && bytes >= 1024) {
      const units = ['KiB', 'MiB', 'GiB', 'TiB'] as const
      let index = 0
      let size = bytes / 1024
      while (size >= 1024 && index < units.length - 1) { size /= 1024; index++ }
      return size.toLocaleString(undefined, { maximumFractionDigits: 1 }) + ' ' + units[index]
    }
  }
  // Numeric diagnostic levels can use different scales across editors.
  // Keep the source value and label the field only in the card view.
  const label = field === 'step' || field === 'attempt' || field === 'likes' || field === 'parent' || field === 'subtasks' || field === 'approval' || field === 'due'
    || field === 'endExclusive' || field === 'count' || field === 'users' || field === 'clips'
    || field === 'replies' || field === 'files' || field === 'comments' || field === 'version'
    || field === 'runNumber' || field === 'words' || field === 'sections' || field === 'views' || field === 'messages' || field === 'attachments' || field === 'unread'
    || ((field === 'level' || field === 'code') && /^\d+$/.test(value))
  return label ? columnNames[field] + ' ' + value : value
}

function itemMark(item: ConnectorItem, index: number) {
  const { kind, metadata } = item
  const portrait = itemPortrait(item)
  if (portrait) return portrait
  if (item.titleEmoji) return html`<span className="connector-icon" aria-hidden="true">${item.titleEmoji}</span>`
  if (kind === 'track' && item.preview?.kind !== 'timeline') {
    return html`<span className="connector-index tnum" aria-hidden="true">${index + 1}</span>`
  }
  let Icon = iconFor[kind]
  if (kind === 'pull_request') {
    if (metadata.status === 'merged') Icon = GitMerge
    if (metadata.status === 'closed') Icon = GitPullRequestClosed
    if (metadata.status === 'draft') Icon = GitPullRequestDraft
  }
  const alertTone = kind === 'alert' ? statusTone(metadata.status) : undefined
  if (kind === 'alert') {
    if (alertTone === 'ok') Icon = CircleCheck
    else if (!alertTone) Icon = Activity
  }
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
  return html`<span className="connector-icon" data-state=${kind === 'pull_request' || kind === 'issue' ? metadata.status : undefined}
    data-tone=${alertTone}><${Icon} size=${18} aria-hidden="true" /></span>`
}

const fieldIcons: Partial<Record<Dimension, typeof UserRound>> = {
  assignee: UserRound, author: UserRound, owner: UserRound, sender: UserRound, channel: Hash,
  updated: CalendarClock, branch: GitBranch, head: GitBranch, space: PanelsTopLeft,
  attachments: Paperclip, replies: MessagesSquare, base: ArrowRight,
}

function ChangeBar({ item }: { readonly item: ConnectorItem }) {
  const { added, deleted } = item.metadata
  if (!added || !deleted) return null
  const additions = Number(added.slice(1))
  const deletions = Number(deleted.slice(1))
  const total = additions + deletions
  if (!Number.isSafeInteger(total) || !total) return null
  return html`<span className="cr-changes" role="img" aria-label=${'추가 ' + additions + '줄, 삭제 ' + deletions + '줄'}>
    <i style=${{ flexGrow: additions }}></i><i style=${{ flexGrow: deletions }}></i>
  </span>`
}

function Metadata({ item, fields }: { readonly item: ConnectorItem; readonly fields: readonly Dimension[] }) {
  const { head, base } = item.metadata
  const refs = item.kind === 'pull_request' && head && base
  return html`
    <div className="connector-meta">
      ${item.timestamp && html`<time dateTime=${item.timestamp} title=${item.timestamp}>${messageTime(item.timestamp)}</time>`}
      ${fields.map(field => {
        if (refs && field === 'base') return null
        if (refs && field === 'head') return html`<span key=${field} className="cr-branch-pair" dir="ltr">
          <span data-field="head" title=${columnNames.head}><${GitBranch} size=${13} aria-hidden="true" /><bdi>${head}</bdi></span>
          <span data-field="base" title=${columnNames.base}><${ArrowRight} size=${13} aria-hidden="true" /><bdi>${base}</bdi></span>
        </span>`
        const people = bylines(item, field, true)
        if (people) return people
        const value = item.metadata[field]
        if (field === 'labels' && item.tags?.length) return html`<span key=${field} className="cr-labels">
          ${item.tags.map((tag, i) => html`<span key=${i}>${tag}</span>`)}
        </span>`
        const Symbol = field === 'channel' && item.kind === 'message' ? undefined : fieldIcons[field]
        const operational = ['deployment', 'test', 'log', 'alert'].includes(item.kind)
        // Adjacent log records can differ only in their subsecond timestamp.
        const stamp = operational && item.kind !== 'log' && (field === 'start' || field === 'end' || field === 'updated')
          && value && /^\d{4}-\d\d-\d\dT.+(?:Z|[+-]\d\d:\d\d)$/.test(value) ? value : undefined
        return html`<span key=${field} data-field=${field} title=${field === 'commit' || stamp ? value : columnNames[field]}
          data-tone=${operational && (field === 'status' || field === 'level') ? statusTone(value) : undefined}
          data-value=${field === 'status' || field === 'level' ? value : undefined}>
          ${Symbol && html`<${Symbol} size=${13} aria-hidden="true" />`}
          ${(field === 'firstSeen' || field === 'lastSeen') && html`<small>${columnNames[field]}</small>`}
          ${((item.kind === 'task' && field === 'start') || (operational && ['start', 'end', 'elapsed', 'environment', 'source'].includes(field)))
            && html`<small>${columnNames[field]}</small>`}
          ${stamp ? html`<time dateTime=${stamp}>${messageTime(stamp)}</time>` : html`<bdi>${cardMetadata(field, value)}</bdi>`}
        </span>`
      })}
      ${item.kind === 'pull_request' && html`<${ChangeBar} item=${item} />`}
    </div>
  `
}

function ResultRow({ item, service, index }: {
  readonly item: ConnectorItem
  readonly service: Service
  readonly index: number
}) {
  const [open, setOpen] = useState(false)
  if (item.recording) return html`<${RecordingRow} item=${item} recording=${item.recording} index=${index} />`
  if (item.mail) return html`<${ConnectorLetter} item=${item} mail=${item.mail} />`
  if (item.agenda) return html`<${ConnectorAgenda} item=${item} agenda=${item.agenda} />`
  const ops = item.kind === 'deployment' || item.kind === 'test' || item.kind === 'alert'
  const more = (item.bodyFormat || ops) && !item.excerpt ? '세부 정보' : '여기서 보기'
  const destination = serviceName[service]
  const repository = item.kind === 'pull_request' ? item.metadata.project : undefined
  const metadata = (Object.keys(item.metadata) as Dimension[]).filter(field =>
    !((field === 'host' || field === 'service') && item.metadata[field] === item.title))
  const detail = ops ? metadata.some(field => !['status', 'step', 'elapsed', 'attempt', 'runNumber'].includes(field)) : metadata.length > 0
  // In a lane a PR disclosure also reveals the description and diff. Put
  // its button before their links so Tab reaches the newly visible controls.
  const toggle = (item.excerpt || (!item.bodyFormat && item.bodyText) || detail || item.timestamp || (item.files?.length ?? 0) > PREVIEW_ROWS)
    && item.kind !== 'video' && html`
    <button type="button" className="connector-local" aria-expanded=${open}
      aria-label=${item.title + ' ' + (open ? '접기' : more)} aria-description=${repository} onClick=${() => setOpen(!open)}>
      <${open ? ChevronUp : BookOpen} size=${14} aria-hidden="true" />
      ${open ? '접기' : more}
    </button>`
  return html`
    <li className="connector-row" data-kind=${item.kind} data-open=${open}>
      ${itemMark(item, index)}
      <div className="connector-entry">
        ${item.preview?.kind === 'video' ? visual(item) : item.href ? html`
          <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}
            aria-label=${item.title} aria-description=${(repository ? repository + ' · ' : '') + destination + '에서 열기 · 새 탭'}>
            <bdi>${item.title}</bdi>
            <span className="connector-source"><span>${destination}에서 열기</span><${ExternalLink} size=${14} aria-hidden="true" /></span>
          </a>
        ` : html`<strong><bdi>${item.title}</bdi></strong>`}
        ${!open && (metadata.length > 0 || item.timestamp) && html`
          <${Metadata} item=${item} fields=${metadata} />
        `}
      </div>
      ${item.grids?.map((sheet, i) => html`<${ConnectorSheet} key=${i} sheet=${sheet} />`)}
      ${!!item.steps?.length && html`<${ActionSteps} steps=${item.steps} />`}
      ${!!item.properties?.length && html`<${ConnectorProperties} fields=${item.properties} />`}
      ${item.missingBlocks && html`<small className="ck-missing">일부 블록이 결과에 포함되지 않았습니다.</small>`}
      ${item.preview && item.preview.kind !== 'video' && visual(item)}
      ${item.quote && html`<blockquote className="cp-quote" dir="auto">
        ${item.quote.author && html`<strong>${item.quote.author}</strong>`}
        ${item.quote.source && html`<small> · ${item.quote.source}</small>`}
        ${item.quote.text && html`<p>${item.quote.text}</p>`}
        ${!!item.quote.files.length && html`<${ConnectorFiles} files=${item.quote.files} />`}
      </blockquote>`}
      ${item.message && html`<${ConnectorSlackBody} blocks=${item.message} />`}
      ${!item.message && item.excerpt && !open && html`<p dir="auto">${item.excerpt}</p>`}
      ${item.kind === 'pull_request' && toggle}
      ${item.bodyFormat && item.bodyText && !item.excerpt && html`<div className="cp-row">
        <${ConnectorProse} source=${item.bodyText} format=${item.bodyFormat} base=${item.href} />
      </div>`}
      ${item.changes && html`<div className="cp-row">
        <${ConnectorChangeView} changes=${item.changes} />
      </div>`}
      ${!!item.replies?.length && html`<details className="cp-replies">
        <summary>답글 ${item.replies.length}개</summary>
        <${Cards} items=${item.replies} service=${service} />
      </details>`}
      ${!!item.reactions?.length && html`<div className="cr-reactions" role="group" aria-label="메시지 반응">
        ${item.reactions.map(({ name, count }, i) => html`<span key=${i} title=${name}>
          ${service === 'slack' ? slackEmoji(name) : name} ${count}</span>`)}
      </div>`}
      ${!!item.files?.length && html`
        <${ConnectorFiles} files=${open ? item.files : item.files.slice(0, PREVIEW_ROWS)} />
        ${!open && item.files.length > PREVIEW_ROWS && html`<small className="cr-more-files">
          첨부 ${item.files.length}개 중 ${PREVIEW_ROWS}개 표시 · 여기서 보기로 모두 열기
        </small>`}
      `}
      ${item.kind !== 'pull_request' && toggle}
      ${toggle && open && html`
        <div className="connector-detail">
          ${!item.message && (item.excerpt || (!item.bodyFormat && item.bodyText)) && html`
            ${item.textLabel && html`<small>${item.textLabel}</small>`}
            ${item.bodyFormat && item.bodyText
              ? html`<${ConnectorProse} source=${item.bodyText} format=${item.bodyFormat} base=${item.href}
                  fallback=${item.excerpt} />`
              : html`<p dir="auto">${item.bodyText ?? item.excerpt}</p>`}
          `}
          <dl>
            ${item.timestamp && html`<div><dt>시각 (UTC)</dt><dd>${item.timestamp}</dd></div>`}
            ${metadata.map(field => {
              return html`<div key=${field}><dt>${columnNames[field]}</dt>
                <dd>${bylines(item, field) ?? html`<bdi>${item.metadata[field]}</bdi>`}</dd></div>`
            })}
          </dl>
        </div>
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

function ConnectorResultCards({ result, showLabel = true, attachments, hasGallery, inTimeline, inChat }: {
  readonly inTimeline?: boolean
  readonly inChat?: boolean
  readonly result: ConnectorResult
  readonly hasGallery: boolean
  readonly showLabel?: boolean
  readonly attachments?: readonly AttachmentRef[]
}) {
  // Empty pages unmount the list and its wide view. Keep the selection
  // with this operation so it survives the next nonempty page.
  const scannable = result.kind === 'list' && isScannableList(result.items)
  const logs = inTimeline && result.kind === 'list' && result.items.every(item => item.kind === 'log')
  const selection = useConnectorItemView((inTimeline || inChat) && scannable ? 'scan' : 'cards')
  const { service, operation } = result
  const label = serviceName[service] + ' ' + operation
  const view = html`
    <section className="connector-results" tabIndex=${result.kind === 'list' ? -1 : undefined}
      data-in-timeline=${inTimeline || undefined} data-in-chat=${inChat || undefined}
      data-service=${service} data-view=${result.kind} aria-label=${label}>
      ${showLabel && html`<${ConnectorLabel} service=${service} operation=${operation} />`}
      ${result.truncated && html`<p className="cr-page-count" role="status">${serviceName[service]}에서 결과의 일부만 반환했습니다.</p>`}
      ${result.kind === 'images' && html`<${ConnectorGallery} images=${result.images} />`}
      ${result.kind === 'attachments' && html`
        ${result.title && html`<strong dir="auto">${result.title}</strong>`}
        <${AttachmentGallery} attachments=${[...(attachments ?? []), ...result.attachments]} compact=${!showLabel} />
      `}
      ${result.kind === 'changes' && html`<${ConnectorChangeView} changes=${result} />`}
      ${result.kind === 'metrics' && html`<${ConnectorMetrics} result=${result} />`}
      ${result.kind === 'sheet' && html`<${ConnectorSheet} sheet=${result} />`}
      ${result.kind === 'document' && html`<${ConnectorReader} doc=${result} />`}
      ${result.kind === 'list' && html`
        ${result.note && html`<p className="cr-page-count">${result.note}</p>`}
        ${result.page?.total !== undefined
          ? html`<p className="cr-page-count">현재 페이지 ${result.items.length.toLocaleString()}건 · ${result.page.incomplete ? '확인된' : '전체'} ${result.page.total.toLocaleString()}건</p>`
          : result.items.length === 0 && !result.page?.excluded && html`<p>${result.page
            ? '이 페이지에는 항목이 없습니다.' : result.emptyLabel ?? '검색 결과가 없습니다.'}</p>`}
        ${result.page?.excluded && html`<p className="cr-excluded">
          ${result.items.length === 0 && (result.page.excluded.drafts ? '표시할 임시 메일이 없습니다. ' : '표시할 대화가 없습니다. ')}
          ${result.page.excluded.minimum
            ? `Gmail이 정책에 따라 ${result.page.excluded.drafts ? '임시 메일' : '대화'} 최소 ${result.page.excluded.minimum.toLocaleString()}건을 제외했습니다.`
            : result.page.excluded.drafts ? 'Gmail이 정책에 따라 일부 임시 메일을 제외했습니다.' : 'Gmail이 정책에 따라 일부 대화를 제외했습니다.'}
          ${result.page.excluded.reasons?.length ? ' ' + result.page.excluded.reasons.join(' · ') : ''}
        </p>`}
        ${!result.truncated && result.page?.incomplete && html`<p>${result.page.unreadCount
          ? `일정 ${result.page.unreadCount}건을 읽지 못했습니다.` : '검색이 완료되지 않았습니다.'}</p>`}
        ${result.page?.more && html`<p>다음 페이지가 있습니다.</p>`}
        ${result.items.length > 0 && html`
          <${ConnectorItemViews} items=${result.items} service=${service} selection=${selection} inTimeline=${inTimeline} logs=${logs}>
            ${logs
              ? html`<${LogOutput} items=${result.items} pageSize=${PREVIEW_ROWS} />`
              : html`<${Cards} items=${result.items} service=${service} />`}
          <//>
        `}
      `}
      ${!hasGallery && result.supplementalImages && html`
        <div className="connector-companion"><${ConnectorGallery} images=${result.supplementalImages} /></div>
      `}
    </section>
  `
  if (result.kind === 'images' || result.kind === 'attachments'
    || (result.kind === 'list' && (!result.items.length || result.items.some(item => item.preview?.kind === 'video')))) return view
  return html`<${ConnectorWideView} title=${label}>${view}<//>`
}

export function ConnectorOutput({ result, inChat = false, inTimeline = false, attachments, gallery, view, template, originalLabel, children }: ConnectorPresentation & {
  readonly template?: Pick<ConnectorResult, 'service' | 'operation'>
  readonly inChat?: boolean
  readonly inTimeline?: boolean
  readonly originalLabel?: string
  readonly attachments?: readonly AttachmentRef[]
  readonly children: ReactNode
}) {
  const [readOriginal, setReadOriginal] = useState(false)
  return html`
    ${view && (view.schemaCheck !== 'undeclared' || view.appResource) && html`
      <div className="cr-output-contract">
        ${view.schemaCheck === 'validated' && html`<span>출력 스키마 일치</span>`}
        ${view.schemaCheck === 'unchecked' && html`<span>출력 스키마 검증 보류</span>`}
        ${view.appResource && html`<span>앱 참조 <code dir="ltr">${view.appResource}</code></span>`}
      </div>
    `}
    ${result && !(gallery && result.kind === 'images') && html`
      <${ConnectorResultCards} key=${result.service + ':' + result.operation} result=${result} showLabel=${!inChat && !inTimeline}
        attachments=${attachments} hasGallery=${!!gallery} inTimeline=${inTimeline} inChat=${inChat} />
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
