import { createElement, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { Marked } from 'marked'
import { sanitizeHtml } from '../../lib/dompurify'
import { html } from '../../lib/html'
import { cjkMarkdownExtension } from '../../lib/markdown-cjk'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'
import { codeElement, ConnectorCode, markdownCode } from './connector-prose'
import { atlassianLink } from './connector-atlassian'
import type { ConnectorBody } from './connector-model'

// Treat API formatting as document content. The full workspace Markdown
// renderer would hydrate embeds and fetch previews while reading a result.
const allowed = [
  'p', 'br', 'strong', 'em', 'b', 'i', 'u', 's', 'del', 'code', 'pre', 'blockquote',
  'ul', 'ol', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'a', 'hr',
  'table', 'thead', 'tbody', 'tr', 'th', 'td', 'mark', 'sub', 'sup',
]
const taskMark = (checked: boolean) => checked ? '☑ ' : '☐ '
const markdown = new Marked({
  async: false, gfm: true,
  renderer: { code: markdownCode, checkbox: ({ checked }) => taskMark(checked) },
}).use(cjkMarkdownExtension)

function integer(raw: unknown) {
  const value = typeof raw === 'string' && /^-?\d+$/.test(raw.trim()) ? Number(raw) : raw
  return typeof value === 'number' && Number.isSafeInteger(value) ? value : undefined
}

// HTML table cells accept at most 65534 rows and 1000 columns.
function cellSpans(row: unknown, column: unknown) {
  const rowSpan = integer(row)
  const colSpan = integer(column)
  return {
    rowSpan: rowSpan !== undefined && rowSpan > 0 && rowSpan <= 65534 ? rowSpan : undefined,
    colSpan: colSpan !== undefined && colSpan > 0 && colSpan <= 1000 ? colSpan : undefined,
  }
}

function calendarDate(raw: unknown) {
  const timestamp = integer(raw)
  if (timestamp === undefined) return
  const date = new Date(timestamp)
  const year = date.getUTCFullYear()
  return year >= 0 && year <= 9999 ? date.toISOString().slice(0, 10) : undefined
}

function link(text: ReactNode, target: unknown, base: string | null, key: number) {
  const address = asString(target)
  const absolute = address && base && address.startsWith('/') && !address.startsWith('//') && !address.includes('\\')
    ? parseUrl(address, base)?.href : address
  const href = atlassianLink(absolute)
  return href ? html`<a key=${key} href=${href} target="_blank" rel="noopener noreferrer"
    title=${href}>${text}</a>` : text
}

function ScrollableTable({ preview, label, children }: {
  readonly preview: boolean
  readonly label: string
  readonly children: ReactNode
}) {
  const ref = useRef<HTMLDivElement>(null)
  const [overflows, setOverflows] = useState(false)

  useLayoutEffect(() => {
    if (preview) {
      setOverflows(false)
      return
    }
    const el = ref.current
    if (!el) return
    const sync = () => {
      setOverflows(el.scrollWidth > el.clientWidth + 1)
    }
    sync()
    window.addEventListener('resize', sync)
    if (typeof ResizeObserver === 'undefined') {
      return () => window.removeEventListener('resize', sync)
    }
    const observer = new ResizeObserver(sync)
    observer.observe(el)
    const table = el.firstElementChild
    if (table) observer.observe(table)
    return () => {
      observer.disconnect()
      window.removeEventListener('resize', sync)
    }
  }, [preview, children])

  const focusable = !preview && overflows
  return html`<div
    ref=${ref}
    className="ca-table-scroll"
    role=${focusable ? 'region' : undefined}
    aria-label=${focusable ? label : undefined}
    tabIndex=${focusable ? 0 : undefined}
  >${children}</div>`
}

function markup(source: string, base: string | null, preview = false, tableLabel = '본문 표'): ReactNode {
  const fragment = document.createElement('template')
  fragment.innerHTML = sanitizeHtml(source, {
    ALLOWED_TAGS: allowed, ALLOWED_ATTR: ['href', 'rowspan', 'colspan', 'class'], ALLOW_DATA_ATTR: false, ALLOW_ARIA_ATTR: false,
  })
  // The shared sanitizer falls back to escaped text when DOMPurify is
  // unavailable. Do not present markup or a tracking pixel as a document.
  if (!fragment.content.textContent?.trim() ||
    (!fragment.content.children.length && fragment.content.textContent.trim() === source.trim() && source.includes('<'))) return null
  // Rebuild only semantic elements, validated links and cell dimensions.
  function render(node: ChildNode, key: number): ReactNode {
    if (node.nodeType === Node.TEXT_NODE) {
      if (!node.textContent?.trim() && node.parentElement?.matches('table,thead,tbody,tr')) return null
      return node.textContent
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return null
    const tag = node.nodeName.toLowerCase()
    if (!allowed.includes(tag)) return null
    const element = node as Element
    if (tag === 'pre') {
      if (preview) {
        const text = element.textContent ?? ''
        return text.trim() ? html`<pre key=${key} className="ca-preview-code"><code>${text}</code></pre>` : null
      }
      return codeElement(element, key)
    }
    const children = Array.from(node.childNodes, render)
    if (tag === 'a') return link(children, element.getAttribute('href'), base, key)
    if (tag === 'table') return html`<${ScrollableTable} key=${key} preview=${preview} label=${tableLabel}><table>${children}</table><//>`
    if (tag === 'th' || tag === 'td') {
      const spans = cellSpans(element.getAttribute('rowspan'), element.getAttribute('colspan'))
      return createElement(tag, { key, ...spans }, ...children)
    }
    return createElement(tag, { key }, ...children)
  }
  return Array.from(fragment.content.childNodes, render)
}

const blockTags = new Map([
  ['paragraph', 'p'], ['bulletList', 'ul'], ['orderedList', 'ol'], ['listItem', 'li'],
  ['blockquote', 'blockquote'], ['codeBlock', 'pre'], ['table', 'table'], ['tableRow', 'tr'],
  ['tableHeader', 'th'], ['tableCell', 'td'], ['panel', 'aside'], ['taskList', 'ul'], ['taskItem', 'li'],
])

function adf(nodes: readonly unknown[], base: string | null, preview = false, tableLabel = '본문 표'): ReactNode {
  // Empty wrappers, formatting and media IDs do not make a readable body.
  let readable = false
  function show(text: string | undefined) {
    if (text?.trim()) readable = true
    return text
  }
  function render(raw: unknown, key: number): ReactNode {
    const node = asRecord(raw)
    if (!node) return null
    const attrs = asRecord(node.attrs)
    switch (node.type) {
      case 'text': {
        let text: ReactNode = show(asString(node.text, ''))
        for (const rawMark of Array.isArray(node.marks) ? node.marks : []) {
          const mark = asRecord(rawMark)
          switch (mark?.type) {
            case 'strong': case 'em': case 'code': text = createElement(mark.type, { key }, text); break
            case 'strike': text = createElement('s', { key }, text); break
            case 'link': text = link(text, asRecord(mark.attrs)?.href, base, key); break
          }
        }
        return text
      }
      case 'codeBlock': {
        if (!Array.isArray(node.content) || node.content.some(raw => asRecord(raw)?.type !== 'text')) break
        const source = node.content.map(raw => asString(asRecord(raw)?.text, '')).join('')
        if (!source.trim()) return null
        readable = true
        if (preview) return html`<pre key=${key} className="ca-preview-code"><code>${source}</code></pre>`
        const language = asString(attrs?.language)?.toLowerCase() ?? ''
        return html`<${ConnectorCode} key=${key} source=${source} language=${language} />`
      }
      case 'emoji': return show(asString(attrs?.text) ?? asString(attrs?.shortName))
      case 'mention': return html`<mark key=${key}>${show(asString(attrs?.text))}</mark>`
      case 'status': return html`<strong key=${key}>${show(asString(attrs?.text))}</strong>`
      case 'date': return show(calendarDate(attrs?.timestamp))
      case 'inlineCard': case 'blockCard': return link(show(asString(attrs?.url)), attrs?.url, base, key)
      case 'hardBreak': return html`<br key=${key} />`
      case 'rule': return html`<hr key=${key} />`
      case 'media': return show(asString(attrs?.alt))
    }
    const children = Array.isArray(node.content) ? node.content.map(render) : []
    if (node.type === 'taskItem' && (attrs?.state === 'DONE' || attrs?.state === 'TODO')) {
      return createElement('li', { key }, show(taskMark(attrs.state === 'DONE')), children)
    }
    const tag = node.type === 'heading' ? 'h3' : blockTags.get(asString(node.type, ''))
    if (tag === 'table') return html`<${ScrollableTable} key=${key} preview=${preview} label=${tableLabel}><table><tbody>${children}</tbody></table><//>`
    if (tag === 'th' || tag === 'td') {
      return createElement(tag, { key, ...cellSpans(attrs?.rowspan, attrs?.colspan) }, children)
    }
    return tag ? createElement(tag, { key }, children) : children
  }
  const content = nodes.map(render)
  return readable ? content : null
}

export function AtlassianBody({ body, href, label, preview = false, children }: {
  readonly body: ConnectorBody
  readonly href: string | null
  readonly label?: string
  readonly preview?: boolean
  readonly children?: ReactNode
}) {
  const { format } = body
  const adfContent = format === 'adf' ? body.content : undefined
  const text = format === 'adf' ? '' : body.text
  const tableLabel = label ? `${label} 표` : '본문 표'
  const content = useMemo(() => {
    try {
      switch (format) {
        case 'adf': return adf(adfContent ?? [], href, preview, tableLabel)
        case 'markdown': return markup(markdown.parse(text, { async: false }), href, preview, tableLabel)
          ?? (!text.includes('<') ? text : null)
        case 'html': return markup(text, href, preview, tableLabel)
      }
    } catch {
      return null
    }
  }, [format, text, adfContent, href, preview, tableLabel])
  if (!content) return children ?? (preview ? null : html`<small>본문은 결과 원문에서 확인하세요.</small>`)
  return html`${!preview && label && html`<small>${label}</small>`}<div className=${preview ? 'ca-body ca-body--preview' : 'ca-body'} dir="auto">${content}</div>`
}
