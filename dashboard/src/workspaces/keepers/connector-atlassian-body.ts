import { createElement, useMemo, type ReactNode } from 'react'
import { Marked } from 'marked'
import { sanitizeHtml } from '../../lib/dompurify'
import { html } from '../../lib/html'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'
import { atlassianLink } from './connector-atlassian'
import type { ConnectorBody } from './connector-model'

// Treat API formatting as document content. The full workspace Markdown
// renderer would hydrate embeds and fetch previews while reading a result.
const allowed = [
  'p', 'br', 'strong', 'em', 'b', 'i', 'u', 's', 'del', 'code', 'pre', 'blockquote',
  'ul', 'ol', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'a', 'hr',
  'table', 'thead', 'tbody', 'tr', 'th', 'td', 'mark', 'sub', 'sup',
]
const markdown = new Marked({ async: false, gfm: true })

function link(text: ReactNode, target: unknown, base: string | null, key: number) {
  const address = asString(target)
  const absolute = address && base && address.startsWith('/') && !address.startsWith('//') && !address.includes('\\')
    ? parseUrl(address, base)?.href : address
  const href = atlassianLink(absolute)
  return href ? html`<a key=${key} href=${href} target="_blank" rel="noopener noreferrer"
    title=${href}>${text}</a>` : text
}

function markup(source: string, base: string | null): ReactNode {
  const fragment = document.createElement('template')
  fragment.innerHTML = sanitizeHtml(source, {
    ALLOWED_TAGS: allowed, ALLOWED_ATTR: ['href'], ALLOW_DATA_ATTR: false, ALLOW_ARIA_ATTR: false,
  })
  // The shared sanitizer falls back to escaped text when DOMPurify is
  // unavailable. Do not present markup or a tracking pixel as a document.
  if (!fragment.content.textContent?.trim() ||
    (!fragment.content.children.length && fragment.content.textContent.trim() === source.trim() && source.includes('<'))) return null
  // Rebuild a small set of semantic elements. Only validated links retain
  // an attribute. No image source, styling, event, or embed reaches React.
  function render(node: ChildNode, key: number): ReactNode {
    if (node.nodeType === Node.TEXT_NODE) return node.textContent
    if (node.nodeType !== Node.ELEMENT_NODE) return null
    const tag = node.nodeName.toLowerCase()
    if (!allowed.includes(tag)) return null
    const children = Array.from(node.childNodes, render)
    if (tag === 'a') return link(children, (node as Element).getAttribute('href'), base, key)
    return createElement(tag, { key }, ...children)
  }
  return Array.from(fragment.content.childNodes, render)
}

const blockTags = new Map([
  ['paragraph', 'p'], ['bulletList', 'ul'], ['orderedList', 'ol'], ['listItem', 'li'],
  ['blockquote', 'blockquote'], ['codeBlock', 'pre'], ['table', 'table'], ['tableRow', 'tr'],
  ['tableHeader', 'th'], ['tableCell', 'td'], ['panel', 'aside'], ['taskList', 'ul'], ['taskItem', 'li'],
])

function adf(nodes: readonly unknown[], base: string | null): ReactNode {
  function render(raw: unknown, key: number): ReactNode {
    const node = asRecord(raw)
    if (!node) return null
    const attrs = asRecord(node.attrs)
    switch (node.type) {
      case 'text': {
        let text: ReactNode = typeof node.text === 'string' ? node.text : ''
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
      case 'emoji': return asString(attrs?.text) ?? asString(attrs?.shortName)
      case 'mention': return html`<mark key=${key}>${asString(attrs?.text)}</mark>`
      case 'status': return html`<strong key=${key}>${asString(attrs?.text)}</strong>`
      case 'inlineCard': case 'blockCard': return link(asString(attrs?.url), attrs?.url, base, key)
      case 'hardBreak': return html`<br key=${key} />`
      case 'rule': return html`<hr key=${key} />`
      case 'media': return asString(attrs?.alt)
    }
    const children = Array.isArray(node.content) ? node.content.map(render) : []
    const tag = node.type === 'heading' ? 'h3' : blockTags.get(asString(node.type, ''))
    if (tag === 'table') return html`<table key=${key}><tbody>${children}</tbody></table>`
    return tag ? createElement(tag, { key }, children) : children
  }
  return nodes.map(render)
}

export function AtlassianBody({ body, href, label, children }: {
  readonly body: ConnectorBody
  readonly href: string | null
  readonly label: string
  readonly children?: ReactNode
}) {
  const content = useMemo(() => {
    try {
      switch (body.format) {
        case 'adf': return adf(body.content, href)
        case 'markdown': return markup(markdown.parse(body.text, { async: false }), href)
          ?? (!body.text.includes('<') ? body.text : null)
        case 'html': return markup(body.text, href)
      }
    } catch {
      return null
    }
  }, [body, href])
  if (!content) return children ?? html`<small>본문은 결과 원문에서 확인하세요.</small>`
  return html`<small>${label}</small><div className="ca-body" dir="auto">${content}</div>`
}
