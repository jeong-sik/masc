// @vitest-environment jsdom
// jsdom: DOMPurify fails its smoke test under happy-dom and the renderer then
// escapes the whole body, so no link would reach the DOM.

import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'

// Counts fence enhancement without loading a diagram renderer.
const enhanceRichCode = vi.hoisted(() => vi.fn(() => () => {}))
vi.mock('./rich-code-preview', () => ({ enhanceRichCode }))

import { MarkdownContent, type LinkRewrite } from './markdown-renderer'

describe('MarkdownContent linkRewrites', () => {
  const text = 'See [B](page-b.md).\n\n```mermaid\ngraph TD; A-->B\n```'
  const rewrites = (): ReadonlyMap<string, LinkRewrite> =>
    new Map([['page-b.md', { href: '#/knowledge/wiki/page-b', title: 'The second page' }]])

  it('rewrites before paint, leaves the fences alone when only the map changes, and restores the link', () => {
    const container = document.createElement('div')
    const link = () => container.querySelector('a')

    // Inside act, layout effects run with render and after-paint effects
    // wait for the scope to end, so the href read there is the painted one.
    let paintedHref: string | null | undefined
    act(() => {
      render(html`<${MarkdownContent} text=${text} document linkRewrites=${rewrites()} />`, { container })
      paintedHref = link()?.getAttribute('href')
      expect(enhanceRichCode).not.toHaveBeenCalled()
    })
    expect(paintedHref).toBe('#/knowledge/wiki/page-b')
    expect(link()?.hasAttribute('target')).toBe(false)
    expect(link()?.getAttribute('title')).toBe('The second page')
    expect(enhanceRichCode).toHaveBeenCalledTimes(1)

    act(() => {
      render(html`<${MarkdownContent} text=${text} document linkRewrites=${rewrites()} />`, { container })
    })
    expect(enhanceRichCode).toHaveBeenCalledTimes(1)
    expect(link()?.getAttribute('href')).toBe('#/knowledge/wiki/page-b')

    act(() => {
      render(html`<${MarkdownContent} text=${text} document />`, { container })
    })
    expect(link()?.getAttribute('href')).toBe('page-b.md')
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
