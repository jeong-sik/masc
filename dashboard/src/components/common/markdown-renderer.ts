// Markdown renderer core — uses `marked` + `dompurify` (GFM tables, callouts,
// math, syntax-highlighted code fences, <think> blocks, authenticated lazy
// workspace media hydration, YouTube click-to-play cards, and typed Obsidian embeds).

import './markdown-embeds.css'
import { html } from '../../lib/html'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import type { MouseEvent as ReactMouseEvent } from 'react'
import { decorateColorLiterals } from './color-swatch'
import { Marked, Renderer, type TokenizerObject, type Tokens } from 'marked'
import { enhanceRichCode } from './rich-code-preview'
import { hydrateExternalLinkPreviews } from './markdown-link-previews'
import {
  clearEmbedMetadataCache,
  hydrateEmbedCards,
  hydrateMathSlots,
  hydrateWorkspaceMediaSlots,
  hydrateYoutubeSlots,
  type MarkdownLightboxRequest,
} from './markdown-embed-runtime'
import { hydrateLinkPreviewSlots } from './link-preview-runtime'
import { MediaLightbox, type MediaLightboxContent } from './media-lightbox'
import { useVirtualRowPinContext } from '../primitives/virtual-row-pin'
import { authSession, canWriteWorkspaceContent, sessionEpoch } from '../../core/auth'
import { sanitizeHtml } from '../../lib/dompurify'
import { escapeHtml } from '../../lib/html-escape'
import { cjkMarkdownExtension, inlineMathMaskHook } from '../../lib/markdown-cjk'
import {
  hasWorkspaceMediaPrefix,
  isValidPublishedArtifactId,
  isValidWikiSlug,
  isValidYoutubeVideoId,
  isWorkspaceMediaPath,
  parseObsidianEmbed,
  parseYoutubeUrl,
  type WorkspaceEmbed,
} from '../../lib/keeper-media'
import { memoizeLru } from '../../lib/lru-cache'
import { parseUrl } from '../../lib/parse-url'
import {
  acquireWorkspaceMediaObjectUrl,
  peekWorkspaceMediaObjectUrl,
  type WorkspaceMediaObjectUrlLease,
} from '../../lib/workspace-media-cache'

export { clearEmbedMetadataCache }

export type CalloutKind = 'note' | 'tip' | 'important' | 'warning' | 'caution'

const CALLOUT_META: Readonly<Record<CalloutKind, { readonly label: string; readonly glyph: string }>> = {
  note: { label: 'Note', glyph: 'ℹ' },
  tip: { label: 'Tip', glyph: '✦' },
  important: { label: 'Important', glyph: '◈' },
  warning: { label: 'Warning', glyph: '⚠' },
  caution: { label: 'Caution', glyph: '⛔' },
}

const CALLOUT_MARKER_RE = /^<p>\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:\s*<br\s*\/?>\s*|\s*\n|\s*)(<\/p>)?/i

export function parseCalloutKind(raw: string | null | undefined): CalloutKind | null {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'note':
      return 'note'
    case 'tip':
      return 'tip'
    case 'important':
      return 'important'
    case 'warning':
      return 'warning'
    case 'caution':
      return 'caution'
    default:
      return null
  }
}

const MASC_EMBED_DATA_ATTRS = [
  'data-masc-media-src',
  'data-masc-media-alt',
  'data-masc-embed-kind',
  'data-masc-embed-target',
  'data-masc-embed-label',
  'data-masc-embed-scheme',
  'data-masc-callout-kind',
  'data-masc-youtube-id',
  'data-masc-youtube-start',
  'data-masc-math-mode',
  'data-masc-math-tex',
  'data-masc-link-preview-url',
] as const

function renderWorkspaceMediaSlotHtml(path: string, alt: string, isBlockEmbed: boolean): string {
  const kindAttr = isBlockEmbed ? ' data-masc-embed-kind="media"' : ''
  return `<span class="masc-media-slot"${kindAttr} data-masc-media-src="${escapeHtml(path)}" data-masc-media-alt="${escapeHtml(alt)}"></span>`
}

function renderYoutubeSlotHtml(
  videoId: string,
  startSec: number | null,
  label: string | null,
  block: boolean,
  fallbackHref?: string,
): string {
  const tag = block ? 'div' : 'span'
  const startAttr = startSec && startSec > 0 ? ` data-masc-youtube-start="${startSec}"` : ''
  const labelAttr = label ? ` data-masc-embed-label="${escapeHtml(label)}"` : ''
  const canonicalUrl = `https://www.youtube.com/watch?v=${encodeURIComponent(videoId)}${startSec && startSec > 0 ? `&t=${startSec}` : ''}`
  const href = fallbackHref ?? canonicalUrl
  const linkText = label || fallbackHref || canonicalUrl
  return `<${tag} class="masc-youtube-slot" data-masc-embed-kind="youtube" data-masc-youtube-id="${escapeHtml(videoId)}"${startAttr}${labelAttr}><a href="${escapeHtml(href)}" target="_blank" rel="noopener noreferrer">${escapeHtml(linkText)}</a></${tag}>`
}

function renderMathSlotHtml(tex: string, mode: 'inline' | 'display'): string {
  const tag = mode === 'display' ? 'div' : 'span'
  const rawPreview = mode === 'display' ? `$$${tex}$$` : `$${tex}$`
  // Percent-encode TeX inside the data attribute so formulas containing colons
  // (e.g. "$f: A \to B$") are never stripped as unknown URI schemes by DOMPurify.
  const encodedTex = encodeURIComponent(tex)
  return `<${tag} class="masc-math-slot masc-math-slot--${mode}" data-masc-math-mode="${mode}" data-masc-math-tex="${escapeHtml(encodedTex)}"><code class="masc-math-fallback">${escapeHtml(rawPreview)}</code></${tag}>`
}

function renderInvalidEmbedHtml(rawTarget: string): string {
  return `<span class="masc-embed-invalid" data-masc-embed-kind="invalid" data-masc-embed-target="${escapeHtml(rawTarget)}">잘못된 임베드: ${escapeHtml(rawTarget)}</span>`
}

function renderObsidianEmbedHtml(embed: WorkspaceEmbed): string {
  switch (embed.kind) {
    case 'media':
      return renderWorkspaceMediaSlotHtml(embed.path, embed.caption ?? '', true)
    case 'wiki': {
      const displayLabel = embed.label ?? embed.slug
      const href = `#/knowledge/wiki/${encodeURIComponent(embed.slug)}`
      return `<a class="masc-embed-card masc-embed-card--wiki" href="${escapeHtml(href)}" data-masc-embed-kind="wiki" data-masc-embed-target="${escapeHtml(embed.slug)}" data-masc-embed-label="${escapeHtml(embed.label ?? '')}"><span class="masc-embed-card-head"><span class="masc-embed-badge">Wiki</span><span class="masc-embed-title">${escapeHtml(displayLabel)}</span><span class="masc-embed-meta">/knowledge/wiki/${escapeHtml(embed.slug)}</span></span></a>`
    }
    case 'artifact': {
      const displayLabel = embed.label ?? embed.id
      const href = `#/knowledge/artifacts/${encodeURIComponent(embed.id)}`
      return `<a class="masc-embed-card masc-embed-card--artifact" href="${escapeHtml(href)}" data-masc-embed-kind="artifact" data-masc-embed-target="${escapeHtml(embed.id)}" data-masc-embed-label="${escapeHtml(embed.label ?? '')}"><span class="masc-embed-card-head"><span class="masc-embed-badge">Artifact</span><span class="masc-embed-title">${escapeHtml(displayLabel)}</span><span class="masc-embed-meta">/knowledge/artifacts/${escapeHtml(embed.id)}</span></span></a>`
    }
    case 'youtube':
      return renderYoutubeSlotHtml(embed.videoId, embed.startSec, embed.label, false)
    case 'invalid':
      return renderInvalidEmbedHtml(embed.rawTarget || embed.raw)
    case 'unsupported':
      return `<span class="masc-embed-unsupported" data-masc-embed-kind="unsupported" data-masc-embed-scheme="${escapeHtml(embed.scheme)}" data-masc-embed-target="${escapeHtml(embed.rawTarget)}">지원되지 않는 임베드(${escapeHtml(embed.scheme)}): ${escapeHtml(embed.rawTarget)}</span>`
  }
}

interface ObsidianEmbedToken extends Tokens.Generic {
  type: 'obsidianEmbed'
  raw: string
  embed: WorkspaceEmbed
}

const obsidianEmbedExtension = {
  name: 'obsidianEmbed',
  level: 'inline' as const,
  start(source: string) {
    const idx = source.indexOf('![[')
    return idx === -1 ? undefined : idx
  },
  tokenizer(source: string): ObsidianEmbedToken | undefined {
    const match = /^!\[\[([^\r\n]+?)\]\]/.exec(source)
    if (!match) return undefined
    const inner = match[1] ?? ''
    if (inner.includes('[[') || inner.includes(']]')) return undefined
    return {
      type: 'obsidianEmbed',
      raw: match[0],
      embed: parseObsidianEmbed(inner, match[0]),
    }
  },
  renderer(token: Tokens.Generic): string {
    const embedToken = token as ObsidianEmbedToken
    return renderObsidianEmbedHtml(embedToken.embed)
  },
}

interface MathBlockToken extends Tokens.Generic {
  type: 'mathBlock'
  raw: string
  tex: string
}

const blockMathExtension = {
  name: 'mathBlock',
  level: 'block' as const,
  start(source: string) {
    const match = /(?:^|\n) {0,3}\$\$/.exec(source)
    return match ? match.index + (match[0].startsWith('\n') ? 1 : 0) : undefined
  },
  tokenizer(source: string): MathBlockToken | undefined {
    const match = /^ {0,3}\$\$([\s\S]+?)\$\$[ \t]*(?:\n+|$)/.exec(source)
    if (!match) return undefined
    const tex = (match[1] ?? '').trim()
    if (!tex) return undefined
    return { type: 'mathBlock', raw: match[0], tex }
  },
  renderer(token: Tokens.Generic): string {
    const mathToken = token as MathBlockToken
    return renderMathSlotHtml(mathToken.tex, 'display')
  },
}

interface MathInlineToken extends Tokens.Generic {
  type: 'mathInline'
  raw: string
  tex: string
}

const inlineMathExtension = {
  name: 'mathInline',
  level: 'inline' as const,
  start(source: string) {
    let from = 0
    while (from < source.length) {
      const idx = source.indexOf('$', from)
      if (idx === -1) return undefined
      if (source[idx + 1] === '$') {
        from = idx + 2
        continue
      }
      if (idx > 0 && /[A-Za-z0-9_\\]/.test(source[idx - 1]!)) {
        from = idx + 1
        continue
      }
      return idx
    }
    return undefined
  },
  tokenizer(source: string, tokens: Tokens.Generic[]): MathInlineToken | undefined {
    if (!source.startsWith('$') || source.startsWith('$$')) return undefined
    // Guard opening $ boundary against preceding ASCII identifier chars or backslash escapes.
    const prevRaw = tokens.length > 0 ? tokens[tokens.length - 1]?.raw ?? '' : ''
    const charBefore = prevRaw.length > 0 ? prevRaw[prevRaw.length - 1]! : ''
    if (charBefore && /[A-Za-z0-9_\\]/.test(charBefore)) return undefined
    // Avoid currency literals such as "$5 and $10": opening $ must not be followed by whitespace.
    const next = source[1]
    if (!next || /\s/.test(next)) return undefined
    let i = 1
    while (i < source.length) {
      const ch = source[i]!
      if (ch === '\n') return undefined
      if (ch === '\\') {
        i += 2
        continue
      }
      if (ch === '$') {
        // Closing $ must not be preceded by whitespace or followed by ASCII word/digit/'_'/'{'
        // (guards currency "$5 and $10" and shell env-var paths like "$FOO/$BAR",
        // "$XDG_DATA_HOME/$KEEPER_NAME", "$XDG_CONFIG_HOME/$APP/config", "$PATH:$HOME",
        // while preserving Korean postpositions like "$a$는" and punctuation like "$E = mc^2$.").
        const prev = source[i - 1]!
        const after = source[i + 1] ?? ''
        if (/\s/.test(prev) || /[A-Za-z0-9_{]/.test(after)) return undefined
        const tex = source.slice(1, i)
        if (!tex.trim()) return undefined
        // Reject plain numeric currency spans like "$100$" or "$12.50$" unless math operators appear.
        if (/^\d+(?:[.,]\d+)?$/.test(tex.trim())) return undefined
        return { type: 'mathInline', raw: source.slice(0, i + 1), tex }
      }
      i += 1
    }
    return undefined
  },
  renderer(token: Tokens.Generic): string {
    const mathToken = token as MathInlineToken
    return renderMathSlotHtml(mathToken.tex, 'inline')
  },
}

function tryStandaloneYoutubeParagraph(token: Tokens.Paragraph): string | null {
  const raw = token.text.trim()
  if (!raw || /\s/.test(raw)) return null
  if (!raw.startsWith('http://') && !raw.startsWith('https://')) return null
  const parsed = parseYoutubeUrl(raw)
  if (!parsed) return null
  return renderYoutubeSlotHtml(parsed.videoId, parsed.startSec, null, true, raw)
}

// A chat line that is one bare http(s) URL gets a link preview slot that keeps
// the plain link; a card mounts into it after render. A URL inside a sentence
// or written as a markdown link stays an ordinary paragraph.
const STANDALONE_LINK_RE = /^https?:\/\/[^\s<>"'`]+$/i
const MAX_PREVIEW_URL_LENGTH = 2048

export function isStandaloneLinkUrl(raw: string): boolean {
  return raw.length <= MAX_PREVIEW_URL_LENGTH && STANDALONE_LINK_RE.test(raw)
}

function renderLinkPreviewSlotHtml(url: string): string {
  return `<div class="masc-link-preview-slot" data-masc-link-preview-url="${escapeHtml(url)}"><a href="${escapeHtml(url)}" target="_blank" rel="noopener noreferrer">${escapeHtml(url)}</a></div>`
}

const documentRenderer = {
  image(this: Renderer, token: Tokens.Image) {
    const href = token.href?.trim() ?? ''
    const alt = token.text ?? ''
    if (hasWorkspaceMediaPrefix(href)) {
      return isWorkspaceMediaPath(href)
        ? renderWorkspaceMediaSlotHtml(href, alt, false)
        : renderInvalidEmbedHtml(href)
    }
    return Renderer.prototype.image.call(this, token)
      .replace(/^<img /, '<img loading="lazy" decoding="async" referrerpolicy="no-referrer" ')
  },
  checkbox({ checked }: Tokens.Checkbox) {
    return checked ? '☑ ' : '☐ '
  },
  link(this: Renderer, token: Tokens.Link) {
    const rendered = Renderer.prototype.link.call(this, token)
    const href = token.href?.trim() ?? ''
    if (!href || href.startsWith('#')) return rendered
    return rendered.replace(/^<a /, '<a target="_blank" rel="noopener noreferrer" ')
  },
  paragraph(this: Renderer, token: Tokens.Paragraph) {
    const youtubeHtml = tryStandaloneYoutubeParagraph(token)
    if (youtubeHtml) return youtubeHtml
    return Renderer.prototype.paragraph.call(this, token)
  },
  blockquote(this: Renderer, token: Tokens.Blockquote) {
    const body = this.parser.parse(token.tokens)
    const match = CALLOUT_MARKER_RE.exec(body.trimStart())
    if (!match) {
      return `<blockquote>\n${body}</blockquote>\n`
    }
    const kind = parseCalloutKind(match[1])
    if (!kind) {
      return `<blockquote>\n${body}</blockquote>\n`
    }
    const meta = CALLOUT_META[kind]
    const trimmed = body.trimStart()
    const stripped = match[2]
      ? trimmed.slice(match[0].length)
      : `<p>${trimmed.slice(match[0].length)}`
    return `<blockquote class="masc-callout masc-callout--${kind}" data-masc-callout-kind="${kind}"><div class="masc-callout-title"><span class="masc-callout-glyph" aria-hidden="true">${meta.glyph}</span><span>${meta.label}</span></div><div class="masc-callout-body">${stripped}</div></blockquote>\n`
  },
  // A box that scrolls sideways when the table's words do not fit, so cells
  // wrap only between words. The table itself keeps its display and semantics.
  table(this: Renderer, token: Tokens.Table) {
    return `<div class="markdown-table-scroll">${Renderer.prototype.table.call(this, token)}</div>`
  },
}

// Chat with link previews keeps every document override and adds the slot.
const chatRendererWithLinkPreviews = {
  ...documentRenderer,
  paragraph(this: Renderer, token: Tokens.Paragraph) {
    const youtubeHtml = tryStandaloneYoutubeParagraph(token)
    if (youtubeHtml) return youtubeHtml
    const raw = token.text.trim()
    if (isStandaloneLinkUrl(raw)) return renderLinkPreviewSlotHtml(raw)
    return Renderer.prototype.paragraph.call(this, token)
  },
}

// In a Marked tokenizer override, false delegates to the original rule and
// undefined lets the lexer try its next token. A table or setext heading
// requires a second line. HTML blocks and blockquotes allow leading spaces.
function multilineBlock(source: string): false | undefined {
  return source.includes('\n') ? false : undefined
}

const blockTokenizer: TokenizerObject = {
  html(source) {
    return source[0] === '<' || source[0] === ' ' ? false : undefined
  },
  blockquote(source) {
    return source[0] === '>' || source[0] === ' ' ? false : undefined
  },
  table: multilineBlock,
  lheading: multilineBlock,
  paragraph(source) {
    if (!source || source.includes('\n')) return false
    // Higher-priority blocks have already run. Marked's paragraph rule
    // consumes this entire line, then queues it for full inline tokenization.
    return { type: 'paragraph', raw: source, text: source, tokens: this.lexer.inline(source) }
  },
}

const md = new Marked({ gfm: true, breaks: false }).use(cjkMarkdownExtension, inlineMathMaskHook, {
  tokenizer: blockTokenizer,
  renderer: documentRenderer,
  extensions: [blockMathExtension, inlineMathExtension, obsidianEmbedExtension],
})

const PURIFY_CONFIG = {
  ALLOWED_TAGS: [
    'p', 'br', 'strong', 'em', 'del', 'code', 'pre', 'blockquote',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
    'ul', 'ol', 'li', 'hr', 'a', 'img',
    'table', 'thead', 'tbody', 'tr', 'th', 'td',
    'details', 'summary', 'div', 'span',
  ],
  ALLOWED_ATTR: [
    'href', 'title', 'target', 'rel', 'src', 'alt', 'class',
    'align', 'start', 'loading', 'decoding', 'referrerpolicy', 'aria-hidden',
    ...MASC_EMBED_DATA_ATTRS,
  ],
  ALLOW_DATA_ATTR: false,
}

const DOCUMENT_PURIFY_CONFIG = {
  USE_PROFILES: { html: true },
  FORBID_TAGS: ['script', 'style', 'iframe', 'object', 'embed', 'form'],
  ALLOW_DATA_ATTR: false,
  ADD_ATTR: ['target', 'aria-hidden', ...MASC_EMBED_DATA_ATTRS],
}

function allDocumentLinksAlreadyNormalized(sanitizedHtml: string): boolean {
  let pos = 0
  while (true) {
    const start = sanitizedHtml.indexOf('<a', pos)
    if (start === -1) return true
    const nextCh = sanitizedHtml.charCodeAt(start + 2)
    if (nextCh !== 32 && nextCh !== 62 && nextCh !== 9 && nextCh !== 10) {
      pos = start + 2
      continue
    }
    const end = sanitizedHtml.indexOf('>', start + 2)
    if (end === -1) return false
    const tag = sanitizedHtml.slice(start, end + 1)
    const hrefAttrIdx = tag.indexOf(' href="')
    const hrefStart = hrefAttrIdx !== -1 ? hrefAttrIdx + 7 : -1
    const hrefEnd = hrefStart !== -1 ? tag.indexOf('"', hrefStart) : -1
    const hrefTrimmed = hrefStart !== -1 && hrefEnd !== -1
      ? tag.slice(hrefStart, hrefEnd).trim()
      : ''
    const isExternalNormalized =
      hrefTrimmed.length > 0
      && !hrefTrimmed.startsWith('#')
      && tag.includes(' target="_blank"')
      && tag.includes(' rel="noopener noreferrer"')
    const isLocalAnchorNormalized =
      !tag.includes('target=')
      && (hrefAttrIdx !== -1
        ? (hrefTrimmed.length === 0 || hrefTrimmed.startsWith('#'))
        : !tag.includes('href='))
    if (!isExternalNormalized && !isLocalAnchorNormalized) return false
    pos = end + 1
  }
}

/**
 * Post-sanitize DOM normalizer running inside an inert `<template>`:
 * 1. Rewrites any surviving raw HTML `<img src="/api/v1/media/...">` into a non-fetching
 *    `.masc-media-slot` (or invalid notice) so `dangerouslySetInnerHTML` NEVER triggers
 *    unauthenticated browser GET 401s.
 * 2. Strips forged `data-masc-*` attributes from raw HTML elements whose values fail
 *    strict canonical validation.
 * 3. Normalizes external vs hash links when `normalizeLinks` is true.
 */
function normalizeSanitizedHtml(sanitizedHtml: string, normalizeLinks: boolean): string {
  const needsImgPass = sanitizedHtml.includes('<img')
  const needsDataPass = sanitizedHtml.includes('data-masc-')
  const needsLinkPreviewPass = sanitizedHtml.includes('masc-link-preview-slot')
  const needsTableScrollPass = sanitizedHtml.includes('markdown-table-scroll') || sanitizedHtml.includes('<table')
  const needsLinkPass = normalizeLinks && sanitizedHtml.includes('<a') && !allDocumentLinksAlreadyNormalized(sanitizedHtml)
  if (!needsImgPass && !needsDataPass && !needsLinkPreviewPass && !needsTableScrollPass && !needsLinkPass) return sanitizedHtml

  const template = window.document.createElement('template')
  template.innerHTML = sanitizedHtml

  // DOMPurify drops a data attribute whose value is not an allowed URL, which
  // leaves a forged slot with only its class. A slot without a valid URL is
  // not a slot.
  if (needsLinkPreviewPass) {
    for (const el of template.content.querySelectorAll('.masc-link-preview-slot')) {
      if (!isStandaloneLinkUrl(el.getAttribute('data-masc-link-preview-url')?.trim() ?? '')) {
        el.removeAttribute('data-masc-link-preview-url')
        el.classList.remove('masc-link-preview-slot')
      }
    }
  }

  if (needsImgPass) {
    for (const img of [...template.content.querySelectorAll('img')]) {
      const rawSrc = img.getAttribute('src')?.trim() ?? ''
      if (!hasWorkspaceMediaPrefix(rawSrc)) continue
      const replacement = window.document.createElement('span')
      if (isWorkspaceMediaPath(rawSrc)) {
        replacement.className = 'masc-media-slot'
        replacement.setAttribute('data-masc-media-src', rawSrc)
        replacement.setAttribute('data-masc-media-alt', img.getAttribute('alt') ?? '')
      } else {
        replacement.className = 'masc-embed-invalid'
        replacement.setAttribute('data-masc-embed-kind', 'invalid')
        replacement.setAttribute('data-masc-embed-target', rawSrc)
        replacement.textContent = `잘못된 임베드: ${rawSrc}`
      }
      img.replaceWith(replacement)
    }
  }

  if (needsDataPass) {
    for (const el of template.content.querySelectorAll('[data-masc-media-src]')) {
      const src = el.getAttribute('data-masc-media-src')?.trim() ?? ''
      if (!isWorkspaceMediaPath(src)) {
        el.removeAttribute('data-masc-media-src')
        el.removeAttribute('data-masc-media-alt')
        el.classList.remove('masc-media-slot')
      }
    }
    for (const el of template.content.querySelectorAll('[data-masc-callout-kind]')) {
      if (!parseCalloutKind(el.getAttribute('data-masc-callout-kind'))) {
        el.removeAttribute('data-masc-callout-kind')
        el.classList.remove('masc-callout')
      }
    }
    for (const el of template.content.querySelectorAll('[data-masc-math-mode]')) {
      const mode = el.getAttribute('data-masc-math-mode')
      const rawTex = el.getAttribute('data-masc-math-tex') ?? ''
      let decoded = ''
      try {
        decoded = decodeURIComponent(rawTex)
      } catch {
        decoded = ''
      }
      if ((mode !== 'inline' && mode !== 'display') || !decoded.trim()) {
        el.removeAttribute('data-masc-math-mode')
        el.removeAttribute('data-masc-math-tex')
        el.classList.remove('masc-math-slot', 'masc-math-slot--inline', 'masc-math-slot--display')
      }
    }
    for (const el of template.content.querySelectorAll('[data-masc-link-preview-url]')) {
      if (!isStandaloneLinkUrl(el.getAttribute('data-masc-link-preview-url')?.trim() ?? '')) {
        el.removeAttribute('data-masc-link-preview-url')
        el.classList.remove('masc-link-preview-slot')
      }
    }
    for (const el of template.content.querySelectorAll('[data-masc-embed-kind]')) {
      const kind = el.getAttribute('data-masc-embed-kind')
      const target = el.getAttribute('data-masc-embed-target') ?? ''
      const href = el.getAttribute('href')?.trim() ?? ''
      const ytId = el.getAttribute('data-masc-youtube-id')?.trim() ?? ''
      const ytStart = el.getAttribute('data-masc-youtube-start')
      const ytStartValid = ytStart === null || /^\d+$/.test(ytStart)
      const valid =
        (kind === 'media' && isWorkspaceMediaPath(el.getAttribute('data-masc-media-src')))
        || (kind === 'wiki' && el.tagName === 'A' && isValidWikiSlug(target)
          && href === `#/knowledge/wiki/${encodeURIComponent(target)}`)
        || (kind === 'artifact' && el.tagName === 'A' && isValidPublishedArtifactId(target)
          && href === `#/knowledge/artifacts/${encodeURIComponent(target)}`)
        || (kind === 'youtube' && isValidYoutubeVideoId(ytId) && ytStartValid)
        || kind === 'invalid'
        || kind === 'unsupported'
      if (!valid) {
        for (const attr of MASC_EMBED_DATA_ATTRS) el.removeAttribute(attr)
        el.classList.remove('masc-embed-card', 'masc-embed-card--wiki', 'masc-embed-card--artifact', 'masc-youtube-slot')
      }
    }
  }

  if (needsTableScrollPass) {
    for (const table of [...template.content.querySelectorAll('table')]) {
      const parent = table.parentElement
      if (parent?.tagName === 'DIV' && parent.classList.contains('markdown-table-scroll')) continue
      if (parent?.closest('table')) continue
      const wrapper = window.document.createElement('div')
      wrapper.className = 'markdown-table-scroll'
      table.parentNode?.insertBefore(wrapper, table)
      wrapper.append(table)
    }
    for (const el of template.content.querySelectorAll('div.markdown-table-scroll')) {
      if (!Array.from(el.children).some((child) => child.tagName === 'TABLE')) continue
      el.setAttribute('tabindex', '0')
      el.setAttribute('role', 'region')
      el.setAttribute('aria-label', '표')
    }
  }

  if (needsLinkPass) {
    for (const anchor of template.content.querySelectorAll('a')) {
      const href = anchor.getAttribute('href')?.trim() ?? ''
      if (!href || href.startsWith('#')) {
        anchor.removeAttribute('target')
      } else {
        anchor.setAttribute('target', '_blank')
        anchor.setAttribute('rel', 'noopener noreferrer')
      }
    }
  }

  return template.innerHTML
}

function sanitize(raw: string): string {
  return normalizeSanitizedHtml(sanitizeHtml(raw, PURIFY_CONFIG), false)
}

const thinkBlock = {
  name: 'thinkBlock',
  level: 'block' as const,
  start(source: string) {
    const match = /\n {0,3}<think>/i.exec(source)
    return match ? match.index + 1 : undefined
  },
  tokenizer(source: string) {
    const match = /^ {0,3}<think>([\s\S]*?)<\/think\s*>/i.exec(source)
    if (!match) return undefined
    return { type: 'thinkBlock', raw: match[0], text: (match[1] ?? '').trim() }
  },
  renderer(token: { type: string; raw: string; text?: string }) {
    return `<details class="think-block rounded-[var(--r-1)]"><summary>생각 중...</summary><div>${chatMarkdown.parse(token.text ?? '')}</div></details>`
  },
}

const chatMarkdown = new Marked({ gfm: true, breaks: true }).use(cjkMarkdownExtension, inlineMathMaskHook, {
  tokenizer: blockTokenizer,
  renderer: documentRenderer,
  extensions: [thinkBlock, blockMathExtension, inlineMathExtension, obsidianEmbedExtension],
})

function renderMarkdownUncached(text: string): string {
  return sanitize(chatMarkdown.parse(text, { async: false }))
}

const MARKDOWN_CACHE_MAX = 256
export const renderMarkdown = memoizeLru(renderMarkdownUncached, { max: MARKDOWN_CACHE_MAX })

// The same chat grammar, with a link preview slot for a line that is one bare
// URL. Text inside a <think> block still renders through `chatMarkdown`, so
// those lines keep the plain link.
const chatMarkdownWithLinkPreviews = new Marked({ gfm: true, breaks: true }).use(cjkMarkdownExtension, inlineMathMaskHook, {
  tokenizer: blockTokenizer,
  renderer: chatRendererWithLinkPreviews,
  extensions: [thinkBlock, blockMathExtension, inlineMathExtension, obsidianEmbedExtension],
})

export const renderMarkdownWithLinkPreviews = memoizeLru(
  (text: string) => sanitize(chatMarkdownWithLinkPreviews.parse(text, { async: false })),
  { max: MARKDOWN_CACHE_MAX },
)

const renderMarkdownDocument = memoizeLru(
  (text: string) => normalizeSanitizedHtml(
    sanitizeHtml(md.parse(text, { async: false }), DOCUMENT_PURIFY_CONFIG),
    true,
  ),
  { max: MARKDOWN_CACHE_MAX },
)

function handleDocumentClick(
  event: ReactMouseEvent<HTMLDivElement>,
  onNavigate?: (path: string) => void,
) {
  if (event.defaultPrevented || event.button !== 0
    || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  const root = event.currentTarget
  const link = event.target instanceof Element
    ? event.target.closest<HTMLAnchorElement>('a[href^="#"]')
    : null
  if (!link || !root.contains(link) || (link.target && link.target !== '_self')) return

  const fragment = link.getAttribute('href')?.slice(1) ?? ''
  if (fragment.startsWith('/')) {
    if (onNavigate && link.classList.contains('masc-embed-card')) {
      event.preventDefault()
      onNavigate(fragment)
    }
    return
  }

  // The application routes on window.location.hash, so fragments in a
  // document must stay scoped to that document.
  event.preventDefault()
  if (!fragment) {
    root.scrollIntoView({ block: 'start' })
    return
  }
  let anchor = fragment
  try {
    anchor = decodeURIComponent(fragment)
  } catch {
    // An explicit anchor can contain a literal percent sign.
  }
  const targets = Array.from(root.querySelectorAll<HTMLElement>('[id], a[name]'))
  const findTarget = (id: string) =>
    targets.find((element) => element.id === id || element.getAttribute('name') === id)
  const target = findTarget(anchor) ?? (anchor !== fragment ? findTarget(fragment) : undefined)
  target?.scrollIntoView({ block: 'start' })
}

function linkUnloadedImages(container: HTMLElement) {
  const cleanups: Array<() => void> = []
  for (const image of container.querySelectorAll('img[src]')) {
    if (!(image instanceof HTMLImageElement) || image.closest('a') || image.closest('.masc-media-slot')) continue
    const url = parseUrl(image.src, container.ownerDocument.baseURI)
    if (!url || (url.protocol !== 'https:' && url.protocol !== 'http:')) continue
    const showOriginal = () => {
      const link = container.ownerDocument.createElement('a')
      link.href = url.href
      link.target = '_blank'
      link.rel = 'noopener noreferrer'
      link.textContent = image.alt ? `${image.alt} · 이미지 열기` : '이미지 열기'
      image.replaceWith(link)
      cleanups.push(() => {
        if (link.parentNode) link.replaceWith(image)
      })
    }
    if (image.complete && image.naturalWidth === 0) showOriginal()
    else {
      image.addEventListener('error', showOriginal, { once: true })
      cleanups.push(() => image.removeEventListener('error', showOriginal))
    }
  }
  return () => cleanups.forEach(cleanup => cleanup())
}

/** Where a document link goes instead of its written target. */
export type LinkRewrite = { readonly href: string; readonly title?: string }

const REWRITTEN_ATTRS = ['href', 'target', 'rel', 'title'] as const

function rewriteLinks(container: HTMLElement, rewrites: ReadonlyMap<string, LinkRewrite>) {
  const restores: Array<() => void> = []
  for (const anchor of container.querySelectorAll('a[href]')) {
    const rewrite = rewrites.get(anchor.getAttribute('href') ?? '')
    if (!rewrite) continue
    const saved = REWRITTEN_ATTRS.map(name => [name, anchor.getAttribute(name)] as const)
    anchor.setAttribute('href', rewrite.href)
    anchor.removeAttribute('target')
    anchor.removeAttribute('rel')
    if (rewrite.title) anchor.setAttribute('title', rewrite.title)
    restores.push(() => {
      for (const [name, value] of saved) {
        if (value === null) anchor.removeAttribute(name)
        else anchor.setAttribute(name, value)
      }
    })
  }
  return () => restores.forEach(restore => restore())
}

interface LightboxState {
  readonly alt: string
  readonly content: MediaLightboxContent
}

export function MarkdownContent({
  text,
  class: className,
  document = false,
  streaming = false,
  linkPreviews = false,
  linkRewrites,
  onNavigate,
}: {
  text: string
  class?: string
  document?: boolean
  streaming?: boolean
  /** Chat: a line that is one bare URL shows a link preview card. */
  linkPreviews?: boolean
  /** Links whose written target is a key open the value instead, in this tab. */
  linkRewrites?: ReadonlyMap<string, LinkRewrite>
  onNavigate?: (path: string) => void
}) {
  const root = useRef<HTMLDivElement>(null)
  const epoch = sessionEpoch.value
  const rowPin = useVirtualRowPinContext()
  const previewLinks = document && !streaming && canWriteWorkspaceContent(authSession.value)
  const lightboxLeaseRef = useRef<WorkspaceMediaObjectUrlLease | null>(null)
  // The request whose answer the lightbox may still show; a newer open or a
  // close replaces it, so a late answer releases its lease instead.
  const lightboxRequestRef = useRef<AbortController | null>(null)
  const [lightbox, setLightbox] = useState<LightboxState | null>(null)

  const closeLightbox = useCallback(() => {
    lightboxRequestRef.current?.abort()
    lightboxRequestRef.current = null
    const previous = lightboxLeaseRef.current
    lightboxLeaseRef.current = null
    previous?.release()
    setLightbox(null)
  }, [])

  const openLightbox = useCallback(({ path, alt }: MarkdownLightboxRequest) => {
    closeLightbox()
    const hot = peekWorkspaceMediaObjectUrl(path)
    if (hot) {
      lightboxLeaseRef.current = hot
      setLightbox({ alt, content: { kind: 'image', src: hot.url, alt } })
      return
    }
    const controller = new AbortController()
    lightboxRequestRef.current = controller
    setLightbox({ alt, content: { kind: 'loading', label: '원본 이미지 불러오는 중…' } })
    void acquireWorkspaceMediaObjectUrl(path, { signal: controller.signal }).then((res) => {
      if (lightboxRequestRef.current !== controller) {
        if (res.ok) res.value.release()
        return
      }
      lightboxRequestRef.current = null
      if (!res.ok) {
        setLightbox({ alt, content: { kind: 'error', message: '원본 이미지를 불러올 수 없습니다' } })
        return
      }
      lightboxLeaseRef.current = res.value
      setLightbox({ alt, content: { kind: 'image', src: res.value.url, alt } })
    })
  }, [closeLightbox])

  useEffect(() => {
    return () => {
      closeLightbox()
    }
  }, [closeLightbox, epoch])

  const htmlStr = useMemo(
    () => (document
      ? renderMarkdownDocument
      : linkPreviews ? renderMarkdownWithLinkPreviews : renderMarkdown)(text),
    [document, linkPreviews, text],
  )

  useEffect(() => {
    const element = root.current
    if (!element) return undefined
    const restoreImages = htmlStr.includes('<img ') ? linkUnloadedImages(element) : undefined
    const restoreMedia = htmlStr.includes('masc-media-slot')
      ? hydrateWorkspaceMediaSlots(element, epoch, openLightbox, rowPin)
      : undefined
    const restoreYoutube = !streaming && htmlStr.includes('masc-youtube-slot')
      ? hydrateYoutubeSlots(element, rowPin)
      : undefined
    const restoreMath = htmlStr.includes('masc-math-slot')
      ? hydrateMathSlots(element)
      : undefined
    const restoreEmbeds = !streaming && htmlStr.includes('masc-embed-card')
      ? hydrateEmbedCards(element, epoch)
      : undefined
    const restoreLinkPreviews = linkPreviews && !streaming && htmlStr.includes('masc-link-preview-slot')
      ? hydrateLinkPreviewSlots(element)
      : undefined
    const restoreFences = !streaming && htmlStr.includes('<pre')
      ? enhanceRichCode(element, rowPin ? { document, rowPin } : { document })
      : undefined
    const restoreColors = decorateColorLiterals(element)
    return () => {
      restoreImages?.()
      restoreMedia?.()
      restoreYoutube?.()
      restoreMath?.()
      restoreEmbeds?.()
      restoreLinkPreviews?.()
      restoreFences?.()
      restoreColors()
    }
  }, [document, epoch, htmlStr, openLightbox, rowPin, streaming])
  // Apart from the enhancers, so a new rewrite map does not rebuild diagrams;
  // before paint, so no click reaches a link that is not rewritten yet.
  useLayoutEffect(() => {
    const element = root.current
    if (!element || !linkRewrites || !htmlStr.includes('<a')) return undefined
    return rewriteLinks(element, linkRewrites)
  }, [htmlStr, linkRewrites])

  useEffect(() => {
    const element = root.current
    if (!element || !previewLinks || !htmlStr.includes('<a')) return undefined
    return hydrateExternalLinkPreviews(element, epoch)
  }, [epoch, htmlStr, linkRewrites, previewLinks])

  const classes = ['markdown-content', className].filter(Boolean).join(' ')
  return html`
    <div
      ref=${root}
      className=${classes}
      onClick=${(event: ReactMouseEvent<HTMLDivElement>) => handleDocumentClick(event, onNavigate)}
      dangerouslySetInnerHTML=${{ __html: htmlStr }}
    ></div>
    ${lightbox && html`
      <${MediaLightbox}
        title=${lightbox.alt}
        content=${lightbox.content}
        onClose=${closeLightbox}
      />
    `}
  `
}
