import { useState } from 'react'
import { ChevronDown, ExternalLink, Mail, Paperclip, Star } from 'lucide-react'
import { html } from '../../lib/html'
import { formatByteSize } from './tool-result-state'
import { ConnectorProse } from './connector-prose'
import type { ConnectorItem } from './connector-model'
import type { Letter } from './connector-mail'
import './connector-letter.css'

const stamp = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'short' })

function sentAt(sent: string) {
  const actual = /^\d{4}-\d\d-\d\dT.+(?:Z|[+-]\d\d:\d\d)$/.test(sent) && Number.isFinite(Date.parse(sent))
  return actual ? stamp.format(new Date(sent)) : sent
}

export function ConnectorLetter({ item, mail }: { readonly item: ConnectorItem; readonly mail: Letter }) {
  const [open, expand] = useState(false)
  const [formatted, setFormatted] = useState(false)
  const { sender, recipient, status, messages } = item.metadata
  const { labels: tags, sent, unread } = mail
  const files = item.files ?? []
  const initials = sender && Array.from(sender.replace(/^["']/, ''))[0]
  const parts = (formatted && mail.body?.formatted) || mail.body?.parts
  const content = parts || item.excerpt
  const more = content || mail.senderAddress || mail.recipientDetails || mail.cc || files.length > 3
  return html`
    <li className="cm-message" data-unread=${unread} data-open=${open}>
      <span className="cm-from" aria-hidden="true">${initials || html`<${Mail} size=${16}/>`}</span>
      <div className="cm-top">
        ${sender && html`<strong><bdi>${sender}</bdi></strong>`}
        ${mail.starred && html`<${Star} role="img" aria-label="별표" size=${14} />`}
        ${sent && html`<time title=${sent}>${sentAt(sent)}</time>`}
      </div>
      <div className="cm-subject">
        ${item.href ? html`<a href=${item.href} target="_blank" rel="noopener noreferrer" aria-label=${item.title}>
          <bdi>${item.title}</bdi><${ExternalLink} size=${13} aria-hidden="true"/></a>` : html`<strong>${item.title}</strong>`}
        ${messages && html`<small>대화 메일 수 ${messages}</small>`}
      </div>
      ${(recipient || (open && (mail.senderAddress || mail.cc))) && html`<div className="cm-destination">
        ${open && mail.senderAddress && html`<span>보낸 사람 <bdi>${mail.senderAddress}</bdi></span>`}
        ${recipient && html`<span>받는 사람 <bdi>${open ? mail.recipientDetails ?? recipient : recipient}</bdi></span>`}
        ${open && mail.cc && html`<span>참조 <bdi>${mail.cc}</bdi></span>`}
      </div>`}
      ${(status || tags.length > 0) && html`<div className="cm-tags">
        ${status && html`<span>${status}</span>`}
        ${tags.map((tag,i) => html`<span key=${i}>${tag}</span>`)}
      </div>`}
      ${!open && item.excerpt && html`<div className="cm-excerpt" dir="auto">${item.excerpt}</div>`}
      ${open && content && html`<div className="cm-content" dir="auto">
        <div className="cm-reading">
          <small>${item.textLabel}</small>
          ${mail.body?.formatted && html`<button type="button" className="connector-local" onClick=${() => setFormatted(!formatted)}>
            ${formatted ? '일반 텍스트 보기' : '서식 보기'}
          </button>`}
        </div>
        ${parts ? parts.map((part, i) => part.format === 'missing'
          ? html`<small key=${i}>본문 일부를 표시할 수 없습니다.</small>`
          : part.format === 'html'
            ? html`<${ConnectorProse} key=${i} source=${part.text} format="html" />`
            : html`<div key=${i} className="cm-plain">${part.text}</div>`)
          : html`<div className="cm-plain">${item.excerpt}</div>`}
      </div>`}
      ${(files.length > 0 || mail.hasAttachment) && html`<div className="cm-attachments">
        ${mail.hasAttachment && html`<span><${Paperclip} size=${13} />첨부 있음</span>`}
        ${(open ? files : files.slice(0, 3)).map((file,i) => html`<span key=${i}><${Paperclip} size=${13} aria-hidden="true" />
          ${file.inline && html`<small>본문 삽입</small>`}
          <bdi>${file.name}</bdi>${file.bytes !== undefined && html`<small title=${file.bytes+' B'}>${formatByteSize(file.bytes)}</small>`}
        </span>`)}
        ${!open && files.length > 3 && html`<small>외 ${files.length - 3}개</small>`}
      </div>`}
      ${!!more && html`<button type="button" className="connector-local" aria-expanded=${open}
        aria-label=${item.title + (open ? ' 접기' : ' 여기서 보기')} onClick=${() => expand(!open)}>
        ${open ? '접기' : '여기서 보기'}<${ChevronDown} size=${13} aria-hidden="true" />
      </button>`}
    </li>
  `
}
