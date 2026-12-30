import { createElement, useMemo, type ReactNode } from 'react'
import { Marked, Renderer, type Tokens } from 'marked'
import { HighlightedCodeBlock } from '../../components/common/rich-code-preview'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { sanitizeHtml } from '../../lib/dompurify'
import { html } from '../../lib/html'
import { cjkMarkdownExtension } from '../../lib/markdown-cjk'
import { parseUrl } from '../../lib/parse-url'
import { serviceLink } from './connector-model'
import './connector-prose.css'

// A recorded document should not hydrate workspace embeds, start a media
// request, register a form, or load a link preview. Rebuild a small static
// vocabulary and share only the read-only code and diff controls.
const tags = [
  'div', 'p', 'br', 'strong', 'b', 'em', 'i', 'u', 's', 'del', 'mark', 'sub', 'sup', 'pre', 'code',
  'blockquote', 'ol', 'ul', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'a', 'hr',
  'table', 'thead', 'tbody', 'tfoot', 'tr', 'th', 'td', 'details', 'summary', 'kbd', 'span',
]
// Remove only the terminator Marked adds to code tokens. HTML may carry
// intentional final line breaks, even inside a Markdown document.
const renderer = new Renderer()
export function markdownCode(token: Tokens.Code) {
  const markup = renderer.code(token)
  return token.text.endsWith('\n') ? markup : markup.replace('\n</code></pre>', '</code></pre>')
}

const parser = new Marked({
  async: false, gfm: true,
  renderer: {
    code: markdownCode,
    checkbox: ({ checked }) => `<span class="task-mark">${checked ? '☑' : '☐'}</span> `,
    image: ({ text }) => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;'),
  },
}).use(cjkMarkdownExtension)

// A link in a GitHub file resolves inside its repository. A leading slash
// names the repository root, not the root of github.com.
function relativeDocumentLink(target: string, base: string | null) {
  if (!base || target.startsWith('//') || target.includes('\\')) return
  const origin = parseUrl(base)
  if (!origin) return
  const blob = origin.hostname === 'github.com' && origin.pathname.match(/^\/([\w.-]+\/[\w.-]+)\/blob\/([^/]+)\//)
  if (!blob) {
    const link = target.startsWith('/') ? parseUrl(target, base) : null
    return link?.origin === origin.origin ? link.href : undefined
  }
  const root = blob[0]
  const link = parseUrl(target.startsWith('/') ? root + target.slice(1) : target, base)
  return link?.origin === origin.origin && link.pathname.startsWith(root) ? link.href : undefined
}

function destination(target: string | null, base: string | null) {
  if (!target) return
  for (const char of target) if (char < ' ' || char === '\u007f') return
  const resolved = parseUrl(target)?.href ?? relativeDocumentLink(target, base)
  return serviceLink(resolved, 'github.com', 'docs.google.com', 'drive.google.com', 'www.notion.so',
    'notion.so', '.notion.site', 'app.asana.com', '.atlassian.net', 'developer.apple.com', 'www.figma.com')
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

export function codeElement(element: Element, key: number) {
  const code = element.childNodes.length === 1 ? element.querySelector(':scope > code') : null
  element.querySelectorAll('br').forEach(br => br.replaceWith('\n'))
  const text = (code ?? element).textContent ?? ''
  const lang = code?.className.match(/^language-([a-z0-9_:+.-]+)$/i)?.[1]?.toLowerCase() ?? ''
  return html`<${ConnectorCode} key=${key} source=${text} language=${lang} />`
}

function prose(source: string, base: string | null, format: 'markdown' | 'html', outline: boolean) {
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
    if (tag === 'hr' || tag === 'br') return createElement(tag, { key })
    if (tag === 'span' && element.className === 'task-mark' && ['☑', '☐'].includes(element.textContent ?? '')) {
      const done = element.textContent === '☑'
      return html`<span key=${key} className="cp-check" role="img" aria-label=${done ? '완료' : '미완료'}
        data-done=${done}>${element.textContent}</span>`
    }
    if (tag === 'pre') return codeElement(element, key)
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
    if (!outline && element instanceof HTMLHeadingElement) return createElement('p', { key, className: 'cp-heading' }, children)
    return createElement(tag, { key }, children)
  }
  return Array.from(fragment.content.childNodes, build)
}

export function ConnectorProse({ source, base = null, format = 'markdown', outline = true, fallback }: {
  readonly source: string
  readonly base?: string | null
  readonly format?: 'markdown' | 'html'
  /** Whether its headings are headings of the page. In a list of short texts they are lines of text. */
  readonly outline?: boolean
  readonly fallback?: string
}) {
  const content = useMemo(() => {
    try { return prose(source, base, format, outline) } catch { return null }
  }, [source, base, format, outline])
  const plain = format === 'markdown' ? source : fallback
  return html`<div className="cp-prose" dir="auto">
    ${content ?? (plain ? html`<p className="cp-plain">${plain}</p>` : html`<small>본문은 결과 원문에서 확인하세요.</small>`)}
  </div>`
}
