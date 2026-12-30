// @vitest-environment jsdom
// jsdom: DOMPurify fails its smoke test under happy-dom and the renderer then
// escapes the whole body, so no link would reach the DOM.

import { Fragment, useLayoutEffect } from 'react'
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'

// Counts fence enhancement without loading a diagram renderer.
const enhanceRichCode = vi.hoisted(() => vi.fn(() => () => {}))
vi.mock('./rich-code-preview', () => ({ enhanceRichCode }))

import { clearLinkPreviewCache } from '../../api/link-previews'
import { MarkdownContent, type LinkRewrite } from './markdown-renderer'

/** Runs `read` in the layout phase of each commit. */
function AtLayout({ read }: { read: () => void }): null {
  useLayoutEffect(read)
  return null
}

describe('MarkdownContent linkRewrites', () => {
  const text = 'See [B](page-b.md).\n\n```mermaid\ngraph TD; A-->B\n```'
  const rewrites = (): ReadonlyMap<string, LinkRewrite> =>
    new Map([['page-b.md', { href: '#/knowledge/wiki/page-b', title: 'The second page' }]])

  it('rewrites before paint, leaves the fences alone when only the map changes, and restores the link', () => {
    const container = document.createElement('div')
    const link = () => container.querySelector('a')

    // A layout effect placed after the content runs in the same commit as the
    // content's own layout effects and before any after-paint effect, so what
    // it reads is what the first paint shows.
    let paintedHref: string | null | undefined
    let enhancedBeforePaint = -1
    const beforePaint = () => {
      paintedHref = link()?.getAttribute('href')
      enhancedBeforePaint = enhanceRichCode.mock.calls.length
    }
    const show = (linkRewrites?: ReadonlyMap<string, LinkRewrite>) => render(html`
      <${Fragment}>
        <${MarkdownContent} text=${text} document linkRewrites=${linkRewrites} />
        <${AtLayout} read=${beforePaint} />
      <//>
    `, { container })

    show(rewrites())
    expect(paintedHref).toBe('#/knowledge/wiki/page-b')
    expect(enhancedBeforePaint).toBe(0)
    expect(link()?.hasAttribute('target')).toBe(false)
    expect(link()?.getAttribute('title')).toBe('The second page')
    expect(enhanceRichCode).toHaveBeenCalledTimes(1)

    show(rewrites())
    expect(enhanceRichCode).toHaveBeenCalledTimes(1)
    expect(paintedHref).toBe('#/knowledge/wiki/page-b')

    show()
    expect(paintedHref).toBe('page-b.md')
    expect(link()?.getAttribute('target')).toBe('_blank')
    expect(link()?.hasAttribute('title')).toBe(false)
    render(null, { container })
  })
})

it('hydrates standalone external links through the member session and restores the link when that session changes', async () => {
  const container = document.createElement('div')
  const source = 'https://example.org/guide'
  const title = 'A guide <b>with plain text metadata</b>'
  const imageId = 'a'.repeat(64)
  const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    expect(String(input)).toBe('/api/v1/dashboard/link-previews')
    expect(new Headers(init?.headers).get('x-masc-csrf-token')).toBe('csrf-preview')
    expect(JSON.parse(String(init?.body))).toEqual({ urls: [source] })
    return Response.json({ previews: { [source]: { title, image_preview_id: imageId } } })
  })
  vi.stubGlobal('fetch', fetchMock)
  authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-preview' })
  const text = `[Guide](${source}#login)\n\nSome [inline context](https://example.org/inline).`
  try {
    act(() => { render(html`<${MarkdownContent} text=${text} document />`, { container }) })
    const card = () => container.querySelector('a.masc-link-preview')
    await vi.waitFor(() => expect(card()).not.toBeNull())
    expect(container.querySelector('.markdown-content > p > a.masc-link-preview')).toBe(card())
    expect(container.querySelector('.masc-link-preview-slot a.masc-link-preview')).toBeNull()
    expect(card()?.getAttribute('href')).toBe(`${source}#login`)
    expect(card()?.querySelector('strong')?.textContent).toBe(title)
    expect(card()?.querySelector('b')).toBeNull()
    expect(card()?.querySelector('img')?.getAttribute('src')).toBe(`/api/v1/dashboard/link-preview-image?id=${imageId}`)
    act(() => {
      authSession.value = makeSignedInSession({ role: 'worker', contentAccess: 'shared_read_only' })
      bumpSessionEpoch()
    })
    expect(card()).toBeNull()
    expect(container.querySelector('a')?.textContent).toBe('Guide')
    expect(fetchMock).toHaveBeenCalledTimes(1)
  } finally {
    act(() => { render(null, { container }) })
    resetAuthStateForTests()
    vi.unstubAllGlobals()
  }
})

it('mounts chat link previews inside .masc-link-preview-slot so chat and document CSS selectors stay disjoint', async () => {
  const container = document.createElement('div')
  document.body.append(container)
  const source = 'https://example.org/chat-card'
  vi.stubGlobal('fetch', vi.fn(async () =>
    Response.json({
      previews: {
        [source]: {
          url: source,
          title: 'Chat Preview Title',
          description: 'Chat summary',
          site_name: 'example.org',
          image_url: null,
        },
      },
      errors: {},
    }),
  ))
  try {
    act(() => { render(html`<${MarkdownContent} text=${source} linkPreviews />`, { container }) })
    await vi.waitFor(() => expect(container.querySelector('.masc-link-preview-slot a.masc-link-preview')).not.toBeNull())
    const chatCard = container.querySelector('.masc-link-preview-slot a.masc-link-preview')
    expect(chatCard?.getAttribute('href')).toBe(source)
    expect(container.querySelector('.masc-link-preview-slot > a.masc-link-preview')).toBeNull()
    expect(container.querySelector('.masc-link-preview-slot .masc-link-preview-text > .masc-link-preview-title')?.textContent)
      .toBe('Chat Preview Title')
    expect(container.querySelector('.markdown-content > p > a.masc-link-preview')).toBeNull()
  } finally {
    act(() => { render(null, { container }) })
    container.remove()
    clearLinkPreviewCache()
    vi.unstubAllGlobals()
  }
})
