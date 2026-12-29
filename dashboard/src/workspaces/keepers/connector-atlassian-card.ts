import { useState } from 'react'
import {
  Flag, Bookmark, BookOpen, Bug, Calendar, CheckSquare, ChevronRight, ChevronUp,
  ExternalLink, Eye, FileText, Link2, MessageSquare, Sparkles, Tag,
} from 'lucide-react'
import { html } from '../../lib/html'
import { columnNames, type ConnectorComment, type ConnectorItem, type Dimension } from './connector-model'
import { AtlassianBody } from './connector-atlassian-body'
import { bylines, ConnectorByline, ConnectorFiles } from './connector-people'
import { statusVisual } from './connector-scan-status'
import './connector-atlassian.css'

export type IssueTypeTone = 'bug' | 'story' | 'task' | 'default'

export function issueTypeTone(type?: string): IssueTypeTone {
  switch (type?.trim().toLowerCase()) {
    case 'bug': case '버그': case 'defect': case '결함': case 'incident': case '장애':
      return 'bug'
    case 'story': case '스토리': case 'feature': case '기능': case 'epic': case '에픽':
      return 'story'
    case 'task': case '작업': case 'sub-task': case 'subtask': case '하위 작업':
      return 'task'
    default:
      return 'default'
  }
}

export function issueTypeIcon(tone: IssueTypeTone) {
  switch (tone) {
    case 'bug': return Bug
    case 'story': return Bookmark
    case 'task': return CheckSquare
    case 'default': return Sparkles
  }
}

function symbol(item: ConnectorItem) {
  switch (item.kind) {
    case 'page': return FileText
    case 'issue': return issueTypeIcon(issueTypeTone(item.metadata.type))
    default: return Link2
  }
}

const commentTime = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'short' })

function Comment({ comment, item }: { readonly comment: ConnectorComment; readonly item: ConnectorItem }) {
  const restricted = !!comment.restrictions?.length
  const body = html`<${AtlassianBody} body=${comment.body} href=${item.href} />`
  return html`<div className="ca-comment" data-reply=${!!comment.parentId}>
    <div className="ca-comment-by">
      ${comment.author && html`<${ConnectorByline} person=${comment.author} label=${false} />`}
      ${comment.parentId && html`<small>답글</small>`}
      ${comment.created && html`<time dateTime=${comment.created} title=${comment.created}>
        ${commentTime.format(new Date(comment.created))}
      </time>`}
      ${item.comment && (item.href
        ? html`<a href=${item.href} target="_blank" rel="noopener noreferrer">${item.title}</a>`
        : html`<small>${item.title}</small>`)}
    </div>
    ${restricted ? html`<details>
      <summary>${comment.restrictions!.join(' · ')} 보기</summary>${body}
    </details>` : body}
  </div>`
}

export function JiraThread({ item }: { readonly item: ConnectorItem }) {
  const comments = item.comments
  if (!comments?.length) return null
  const total = item.metadata.comments
  return html`<section className="ca-thread" aria-label="이슈 댓글">
    <h4><${MessageSquare} size=${15} aria-hidden="true" />댓글 ${comments.length}개
      ${total && Number(total) > comments.length && html`<small>전체 ${total}개 중</small>`}
    </h4>
    ${comments.map((comment, i) => html`<${Comment} key=${i} comment=${comment} item=${item} />`)}
  </section>`
}

export function AtlassianDetails({ item, fields }: { readonly item: ConnectorItem; readonly fields: readonly Dimension[] }) {
  const fallback = item.excerpt && html`
    ${item.textLabel && html`<small>${item.textLabel}</small>`}
    <p dir="auto">${item.excerpt}</p>`
  return html`<div className="ca-detail">
    ${item.body ? html`<${AtlassianBody} body=${item.body} href=${item.href}
      label=${item.kind === 'page' ? '문서 본문' : '설명'}>${fallback}<//>` : fallback}
    <dl>
      ${fields.map(key => html`
        <div key=${key}><dt>${columnNames[key]}</dt><dd>${bylines(item, key) ?? html`<bdi>${item.metadata[key]}</bdi>`}</dd></div>`)}
    </dl>
    <${JiraThread} item=${item} />
  </div>`
}

export function AtlassianCard({ item }: { readonly item: ConnectorItem }) {
  const [open, setOpen] = useState(false)
  if (item.comment) return html`<li className="ca-row" data-kind="message">
    <${Comment} item=${item} comment=${item.comment} />
  </li>`
  const { project, space, type, status, priority, updated, due, comments, views, version } = item.metadata
  const app = item.kind === 'page' ? 'Confluence' : item.kind === 'issue' ? 'Jira' : 'Atlassian'
  const Symbol = symbol(item)
  const issueTone = item.kind === 'issue' ? issueTypeTone(type) : undefined
  const statusInfo = status ? statusVisual(item) : null
  const context = item.kind === 'page' ? space : type
  const path = [project, item.parentTitle].filter(value => value && value !== context)
  const site = item.href && new URL(item.href).hostname
  const fields = (Object.keys(item.metadata) as Dimension[]).filter(key =>
    !['project', 'space', 'type', 'status'].includes(key) && !item.people?.some(person => person.field === key)
    && !(key === 'comments' && item.comments?.length))
  const hasDetails = item.body || item.excerpt || fields.length > 0 || !!item.comments?.length
  const count = item.files?.length ?? 0
  return html`
    <li className="ca-row" data-kind=${item.kind} data-open=${open}>
      <div className="ca-content">
        <div className="ca-head">
          <span className="ca-symbol" data-issue-type=${issueTone} aria-hidden="true">${item.titleEmoji ?? html`<${Symbol} size=${17} />`}</span>
          <div className="ca-path">
            <strong>${context ?? app}</strong>
            ${path.map((value, i) => html`<span key=${i}><${ChevronRight} size=${13} aria-hidden="true" /><bdi>${value}</bdi></span>`)}
          </div>
          ${status && statusInfo && html`
            <span className="ca-status" data-category=${statusInfo.category} aria-description=${statusInfo.description}>
              <${statusInfo.icon} size=${13} aria-hidden="true" />
              <span>${status}</span>
            </span>`}
        </div>
        <div className="ca-title">
          ${item.href ? html`<a href=${item.href} aria-label=${item.title} title=${item.href}
            aria-description=${app + '에서 열기 · 새 탭'} target="_blank" rel="noopener noreferrer">
            <bdi>${item.title}</bdi><${ExternalLink} size=${15} aria-hidden="true" />
          </a>` : html`<strong><bdi>${item.title}</bdi></strong>`}
        </div>
        ${!open && (item.body && item.textLabel !== '검색 발췌' && item.textLabel !== '문서 요약'
          ? html`<${AtlassianBody} body=${item.body} href=${item.href} preview=${true}>
              ${item.excerpt && html`<p className="ca-excerpt" dir="auto">${item.excerpt}</p>`}
            <//>`
          : item.excerpt && html`<p className="ca-excerpt" dir="auto">${item.excerpt}</p>`)}
        ${!!item.tags?.length && html`<div className="ca-tags">
          <${Tag} size=${13} aria-hidden="true" />${item.tags.map(tag => html`<span key=${tag}>${tag}</span>`)}
        </div>`}
        <div className="ca-facts">
          ${item.people?.map(person => html`<${ConnectorByline} key=${person.field} person=${person} />`)}
          ${!open && html`
            ${priority && html`<span title="우선순위"><${Flag} size=${14} aria-hidden="true" />${priority}</span>`}
            ${updated && html`<span title="수정일"><${Calendar} size=${13} aria-hidden="true" />${updated}</span>`}
            ${due && html`<span>기한 ${due}</span>`}
            ${version && html`<span>v${version}</span>`}
            ${views && html`<span title="조회 수"><${Eye} size=${14} aria-hidden="true" />${views}</span>`}
            ${comments && html`<span title="댓글"><${MessageSquare} size=${14} aria-hidden="true" />${comments}</span>`}
          `}
        </div>
        ${open && html`<${AtlassianDetails} item=${item} fields=${fields} />`}
      </div>
      ${count > 0 && html`<${ConnectorFiles} files=${open ? item.files : item.files!.slice(0, 3)} />`}
      ${(site || !!hasDetails || count > 3) && html`<div className="ca-foot">
        ${site && html`<bdi>${site}</bdi>`}
        ${!open && count > 3 && html`<small>첨부 ${count}개 중 3개</small>`}
        ${(!!hasDetails || count > 3) && html`<button type="button" className="connector-local" aria-expanded=${open}
          aria-label=${item.title + (open ? ' 접기' : ' 여기서 보기')} onClick=${() => setOpen(!open)}>
          <${open ? ChevronUp : BookOpen} size=${14} aria-hidden="true" />${open ? '접기' : '여기서 보기'}
        </button>`}
      </div>`}
    </li>`
}
