import { createElement, useMemo, type ReactNode } from 'react'
import { Marked } from 'marked'
import { HighlightedCodeBlock } from '../../components/common/rich-code-preview'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { sanitizeHtml } from '../../lib/dompurify'
import { html } from '../../lib/html'
import { parseUrl } from '../../lib/parse-url'
import { serviceLink } from './connector-model'
import './connector-prose.css'

// A recorded document should not hydrate workspace embeds, start a media
// request, register a form, or load a link preview. Rebuild a small static
// vocabulary and share only the read-only code and diff controls.
const tags = [
  'p', 'br', 'strong', 'b', 'em', 'i', 'u', 's', 'del', 'mark', 'sub', 'sup', 'pre', 'code',
  'blockquote', 'ol', 'ul', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'a', 'hr',
  'table', 'thead', 'tbody', 'tfoot', 'tr', 'th', 'td', 'details', 'summary', 'kbd', 'span',
]
const parser = new Marked({
  async: false, gfm: true,
  renderer: {
    checkbox: ({ checked }) => `<span class="task-mark">${checked ? '☑' : '☐'}</span> `,
    image: ({ text }) => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;'),
  },
})

// A link in a GitHub file resolves inside its repository. A leading slash
// names the repository root, not the root of github.com.
function relativeDocumentLink(target: string, base: string | null) {
  if (!base || target.startsWith('//') || target.includes('\\')) return
  const origin = parseUrl(base)
  if (!origin) return
  const blob = origin.hostname === 'github.com' && origin.pathname.match(/^\/([\w.-]+\/[\w.-]+)\/blob\/([^/]+)\//)
  if (!blob) return target.startsWith('/') ? parseUrl(target, base)?.href : undefined
  const root = blob[0]
  const link = parseUrl(target.startsWith('/') ? root + target.slice(1) : target, base)
  if (link?.origin === origin.origin && link.pathname.startsWith(root)) return link.href
}

function destination(target: string | null, base: string | null) {
  if (!target) return
  const resolved = parseUrl(target)?.href ?? relativeDocumentLink(target, base)
  const url = serviceLink(resolved, 'github.com', 'docs.google.com', 'drive.google.com', 'www.notion.so',
    'notion.so', '.notion.site', 'app.asana.com', '.atlassian.net', 'developer.apple.com', 'www.figma.com')
  if (!url || isSecretJsonValue(url)) return
  for (const [key, value] of new URL(url).searchParams) {
    if (isSecretJsonKey(key) || isSecretJsonValue(value)) return
  }
  return url
}

export function ConnectorCode({ source, language, firstLine }: {
  readonly source: string
  readonly language: string
  readonly firstLine?: number | null
}) {
  if (language === 'diff' || language === 'patch' || language.startsWith('diff:')) {
    return html`<${UnifiedDiffView} diffText=${source} language=${language.split(':')[1]} allowSplit />`
  }
  return html`<${HighlightedCodeBlock} source=${source} rawLang=${language} firstLine=${firstLine} />`
}

function prose(source: string, base: string | null, format: 'markdown' | 'html') {
  const markup = format === 'markdown' ? parser.parse(source, { async: false }) : source
  const fragment = document.createElement('template')
  fragment.innerHTML = sanitizeHtml(markup, {
    ALLOWED_TAGS: tags, ALLOWED_ATTR: ['href', 'class', 'align', 'start', 'rowspan', 'colspan'],
    ALLOW_DATA_ATTR: false, ALLOW_ARIA_ATTR: false,
  })
  if (!fragment.content.children.length && markup.includes('<') && fragment.content.textContent === markup) return null
  if (!fragment.content.textContent?.trim()) return null
  function build(node: ChildNode, key: number): ReactNode {
    if (node.nodeType === Node.TEXT_NODE) {
      if (!node.textContent?.trim() && node.parentElement?.matches('table,thead,tbody,tfoot,tr')) return null
      return node.textContent
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return null
    const element = node as Element
    const tag = element.localName
    if (!tags.includes(tag)) return null
    if (tag === 'span' && element.className === 'task-mark' && ['☑', '☐'].includes(element.textContent ?? '')) {
      const done = element.textContent === '☑'
      return html`<span key=${key} className="cp-check" role="img" aria-label=${done ? '완료' : '미완료'}
        data-done=${done}>${element.textContent}</span>`
    }
    if (tag === 'pre') {
      const code = element.childNodes.length === 1 ? element.querySelector(':scope > code') : null
      const text = (code ?? element).textContent ?? ''
      const lang = code?.className.match(/^language-([a-z0-9_:+.-]+)$/i)?.[1]?.toLowerCase() ?? ''
      return html`<${ConnectorCode} key=${key} source=${text.replace(/\n$/, '')} language=${lang} />`
    }
    const children = Array.from(node.childNodes, build)
    if (tag === 'a') {
      const href = destination(element.getAttribute('href'), base)
      return href ? html`<a key=${key} href=${href} title=${href} target="_blank" rel="noopener noreferrer">${children}</a>`
        : createElement('span', { key }, children)
    }
    if (tag === 'table') return html`<div key=${key} className="cp-table" tabIndex=${0}><table>${children}</table></div>`
    if (tag === 'ol' && element.hasAttribute('start')) {
      const start = Number(element.getAttribute('start'))
      if (Number.isSafeInteger(start)) return createElement('ol', { key, start }, children)
    }
    if (tag === 'td' || tag === 'th') {
      const align = element.getAttribute('align')
      const cell = element as HTMLTableCellElement
      const style = align === 'left' || align === 'right' || align === 'center' ? { textAlign: align } : undefined
      return createElement(tag, { key, style, colSpan: cell.colSpan, rowSpan: cell.rowSpan }, children)
    }
    return createElement(tag, { key }, children)
  }
  return Array.from(fragment.content.childNodes, build)
}

export function ConnectorProse({ source, base = null, format = 'markdown' }: {
  readonly source: string
  readonly base?: string | null
  readonly format?: 'markdown' | 'html'
}) {
  const content = useMemo(() => {
    try { return prose(source, base, format) } catch { return null }
  }, [source, base, format])
  return html`<div className="cp-prose" dir="auto">
    ${content ?? (format === 'markdown' ? html`<p>${source}</p>` : html`<small>본문은 결과 원문에서 확인하세요.</small>`)}
  </div>`
}
