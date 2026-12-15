import { useState } from 'react'
import { ChevronDown, ExternalLink, MapPin, Paperclip, Repeat2, Users, Video } from 'lucide-react'
import { html } from '../../lib/html'
import { ConnectorProse } from './connector-prose'
import type { Agenda } from './connector-calendar'
import type { ConnectorItem } from './connector-model'
import './connector-agenda.css'

const weekday = new Intl.DateTimeFormat('ko-KR', { weekday: 'short', timeZone: 'UTC' })
const state = new Map([['confirmed', '확정'], ['tentative', '잠정'], ['cancelled', '취소']])

export function ConnectorAgenda({ item, agenda }: { readonly item: ConnectorItem; readonly agenda: Agenda }) {
  const [open, setOpen] = useState(false)
  const { location, organizer, status, start, end, endExclusive } = item.metadata
  const { guests, documents, meet, time, day, zone, calendarReply, omitted } = agenda
  const [, month, date] = day.split('-')
  const name = status && (state.get(status) ?? status)
  const replies = new Map<string, number>()
  for (const guest of guests) {
    const label = guest.reply ?? '응답 정보 없음'
    replies.set(label, (replies.get(label) ?? 0) + 1)
  }
  return html`
    <li className="cg-event" data-state=${status}>
      <time className="cg-day" dateTime=${day} aria-hidden="true">
        <span>${Number(month)}월</span><strong>${Number(date)}</strong><span>${weekday.format(new Date(day))}</span>
      </time>
      <div className="cg-event-body">
        <div className="cg-line cg-time">
          ${!agenda.range && html`<time dateTime=${day} className="cg-date">${day}</time>`}
          <strong>${time}</strong>${zone && html`<small>${zone}</small>`}
          ${agenda.repeat && html`<span><${Repeat2} size=${13} aria-hidden="true" />반복</span>`}
        </div>
        <div className="cg-line cg-heading">
          ${item.href ? html`<a href=${item.href} target="_blank" rel="noopener noreferrer">
              <bdi>${item.title}</bdi><${ExternalLink} size=${13} aria-hidden="true" /></a>` : html`<strong>${item.title}</strong>`}
          ${name && html`<small>${name}</small>`}
          ${calendarReply && html`<small>캘린더 응답 · ${calendarReply}</small>`}
        </div>
        ${(location || organizer) && html`<div className="cg-line">
          ${location && html`<span><${MapPin} size=${14} aria-hidden="true" /><bdi>${location}</bdi></span>`}
          ${organizer && html`<span>주최 <bdi>${organizer}</bdi></span>`}
        </div>`}
        ${(guests.length > 0 || omitted) && html`<div className="cg-line cg-responses">
          <${Users} size=${14} aria-hidden="true"/>
          ${Array.from(replies, ([label, count]) => html`<span key=${label} data-reply=${label}>${label} ${count}</span>`)}
          ${omitted && html`<small>일부 참석자만 표시</small>`}
        </div>`}
        ${documents.length > 0 && html`<div className="cg-line">
          ${documents.map((doc, i) => html`<span key=${i} className="cg-doc">
            <${Paperclip} size=${13} aria-hidden="true"/>
            ${doc.href ? html`<a href=${doc.href} target="_blank" rel="noopener noreferrer"><bdi>${doc.name}</bdi></a>` : doc.name}
          </span>`)}
        </div>`}
        <div className="cg-line cg-actions">
          ${meet && html`<a href=${meet} target="_blank" rel="noopener noreferrer">
            <${Video} size=${15} aria-hidden="true" />Google Meet 참여<${ExternalLink} size=${12} aria-hidden="true" /></a>`}
          <button aria-expanded=${open} type="button" onClick=${() => setOpen(!open)}
            aria-label=${item.title + (open ? ' 접기' : ' 일정 상세')}>
            ${open ? '접기' : '일정 상세'}<${ChevronDown} size=${14} aria-hidden="true" /></button>
        </div>
        ${open && html`<div className="cg-details">
          ${item.bodyText && (item.bodyFormat
            ? html`<${ConnectorProse} source=${item.bodyText} format=${item.bodyFormat} />`
            : html`<p className="cg-note" dir="auto">${item.bodyText}</p>`)}
          ${guests.length > 0 && html`<ul aria-label="참석자 응답">
            ${guests.map((guest, i) => html`<li key=${i}>
              <bdi>${guest.name}</bdi>${guest.optional && html`<small>선택</small>`}
              ${guest.resource && html`<small>리소스</small>`}
              ${guest.reply && html`<span>${guest.reply}</span>`}
            </li>`)}
          </ul>`}
          ${!endExclusive && html`<small>기록된 시각 · ${start}${end && ' – ' + end}</small>`}
        </div>`}
        ${endExclusive && html`<small className="cg-exclusive" hidden=${!open}>종료일(미포함) ${endExclusive}</small>`}
      </div>
    </li>
  `
}
