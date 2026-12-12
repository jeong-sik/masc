import { useState, type ChangeEvent } from 'react'
import { ChevronLeft, ChevronRight, ExternalLink } from 'lucide-react'
import { html } from '../../lib/html'
import type { DocumentResult } from './connector-model'

export function ConnectorReader({ doc }: { readonly doc: DocumentResult }) {
  const [current, setCurrent] = useState(0)
  const index = current < doc.pages.length ? current : 0
  const page = doc.pages[index]
  if (!page) return null
  return html`
    <article className="connector-reader" data-layout=${doc.layout} aria-label=${doc.title}>
      <header className="connector-controls">
        ${doc.href
          ? html`<a href=${doc.href} target="_blank" rel="noopener noreferrer">
              <bdi>${doc.title}</bdi><${ExternalLink} size=${14} aria-hidden="true" />
            </a>`
          : html`<strong dir="auto">${doc.title}</strong>`}
        <span>텍스트 미리보기</span>
      </header>
      <div key=${index} className="connector-paper" tabIndex=${0}>
        ${page.title !== doc.title && html`<strong dir="auto">${page.title}</strong>`}
        <p dir="auto">${page.text || '추출한 텍스트가 없습니다.'}</p>
      </div>
      ${doc.pages.length > 1 && html`
        <div className="connector-controls">
          <button type="button" className="btn-ghost" aria-label="이전 페이지" disabled=${index === 0}
            onClick=${() => setCurrent(index - 1)}><${ChevronLeft} size=${16} aria-hidden="true" /></button>
          <select aria-label="페이지 이동" value=${String(index)}
            onChange=${(event: ChangeEvent<HTMLSelectElement>) => setCurrent(Number(event.currentTarget.value))}>
            ${doc.pages.map((item, i) => html`<option key=${i} value=${String(i)}>${i + 1} / ${doc.pages.length} · ${item.title}</option>`)}
          </select>
          <button type="button" className="btn-ghost" aria-label="다음 페이지" disabled=${index === doc.pages.length - 1}
            onClick=${() => setCurrent(index + 1)}><${ChevronRight} size=${16} aria-hidden="true" /></button>
        </div>
      `}
    </article>
  `
}
