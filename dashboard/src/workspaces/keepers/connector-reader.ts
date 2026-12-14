import { useState, type ChangeEvent } from 'react'
import { ChevronLeft, ChevronRight, ExternalLink } from 'lucide-react'
import { ConnectorCode, ConnectorProse } from './connector-prose'
import { html } from '../../lib/html'
import type { DocumentResult } from './connector-model'

function sourceLine(href: string | null) {
  const match = href?.match(/#L([1-9]\d*)(?:-L[1-9]\d*)?$/)
  return match && Number.isSafeInteger(Number(match[1])) ? Number(match[1]) : undefined
}

export function ConnectorReader({ doc }: { readonly doc: DocumentResult }) {
  const [current, setCurrent] = useState(0)
  const index = current < doc.pages.length ? current : 0
  const [raw, setRaw] = useState(false)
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
        ${page.format === 'markdown' ? html`<button type="button" className="btn-ghost"
          aria-pressed=${raw} onClick=${() => setRaw(!raw)}>${raw ? '서식 보기' : '소스 보기'}</button>`
          : html`<span>${page.language === 'diff' ? '코드 변경' : page.format === 'code' ? '코드' : '텍스트 미리보기'}</span>`}
      </header>
      ${doc.note && html`<p className="cr-page-count">${doc.note}</p>`}
      <div key=${index} className=${page.format ? 'cp-paper' : 'connector-paper'} tabIndex=${0}>
        ${page.title !== doc.title && html`<strong dir="auto">${page.title}</strong>`}
        ${page.format === 'markdown' && !raw && page.text
          ? html`<${ConnectorProse} source=${page.text} base=${doc.href} />`
          : page.format && page.text
            ? html`<${ConnectorCode} source=${page.text} language=${page.language ?? 'markdown'} firstLine=${sourceLine(doc.href)} />`
            : html`<p dir="auto">${page.text || '추출한 텍스트가 없습니다.'}</p>`}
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
