import { useState } from 'react'
import { CopyIdButton } from '../../../components/common/short-id'
import { html } from '../../../lib/html'
import type { Edition } from './world-constitution'

// Only typography. Matching a short name in a sentence is never enough to
// resolve a Board target, follow a URL or infer agreement with an article.
const identifiers = /(?<!\w)((?:board:)?[acp]-[\da-f]{8,64}|ask[\da-f]{16,64}|[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}|(?=[\da-f]*[a-f])[\da-f]{12,64})(?!\w)/gi

function label(id: string) {
  const lower = id.toLowerCase().replace(/^board:/, '')
  if (lower.startsWith('a-')) return '조항'
  if (lower.startsWith('p-')) return '게시글'
  if (lower.startsWith('c-')) return '댓글'
  if (lower.startsWith('ask')) return '요청'
  return '식별자'
}

// Use plain words inside links, summaries and navigation buttons. Never
// nest a second interactive control in one of those elements.
export function readingLabel(text: string) {
  return text.replace(identifiers, id => `〔${label(id)}〕`)
}

function Reference({ value }: { value: string }) {
  const [shown, toggle] = useState(false)
  const name = label(value)
  return html`<button type="button" className="cb-note" aria-expanded=${shown}
    aria-label=${shown ? `${value} 접기` : `${name} 원문 표시`}
    onClick=${() => toggle(!shown)}>${shown ? value : name}</button>`
}

export function Passage({ text }: { text: string }) {
  return text.split(identifiers).map((part, i) => i % 2 === 0 ? part
    : html`<${Reference} key=${`${i}:${part}`} value=${part} />`)
}

export function LedgerNotes({ page }: { page: Edition }) {
  const { article } = page
  return html`<details className="cb-ledger">
    <summary>원장 정보</summary>
    <div className="cb-origin">
      <b>조항 ID</b>
      <div className="cb-line"><code>${article.articleId}</code>
        <${CopyIdButton} what="조항 ID" value=${article.articleId} />
      </div>
      ${readingLabel(article.text) !== article.text && html`<b>조문 원문</b><p>${article.text}</p>`}
      ${article.evidence.map(({ reference }, i) => html`<div key=${i}>
        <b>${article.evidence.length > 1 ? `근거 ${i + 1}` : '근거'}</b>
        <div className="cb-line"><code>${reference}</code>
          <${CopyIdButton} what="원장 근거" value=${reference} />
        </div>
      </div>`)}
      <b>기록된 사유</b>
      <p>${page.reason || '원장에 별도 사유가 없습니다.'}</p>
    </div>
  </details>`
}
