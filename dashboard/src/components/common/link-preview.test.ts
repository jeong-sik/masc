// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { clearLinkPreviewCache, loadLinkPreview, type LinkPreview } from '../../api/link-previews'
import { bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { hydrateLinkPreviewSlots } from './link-preview-runtime'
import {
  MarkdownContent,
  isStandaloneLinkUrl,
  renderMarkdown,
  renderMarkdownWithLinkPreviews,
} from './markdown-renderer'

/** The body the server answers a preview request with. */
const post = vi.fn<() => Promise<unknown>>()

const URL = 'https://example.com/a-post'

function preview(overrides: Partial<LinkPreview> = {}): LinkPreview {
  return {
    url: URL,
    title: '제목',
    description: '설명',
    site_name: 'example.com',
    image_url: 'https://example.com/og.png',
    ...overrides,
  }
}

function slotHtml(url: string): string {
  return `<div class="masc-link-preview-slot" data-masc-link-preview-url="${url}"><a href="${url}">${url}</a></div>`
}

beforeEach(() => {
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async () => Response.json(await post())))
})

afterEach(() => {
  clearLinkPreviewCache()
  post.mockReset()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
  document.body.replaceChildren()
})

describe('link preview renderer', () => {
  it('is off unless the caller asks for it', () => {
    expect(renderMarkdown(URL)).not.toContain('masc-link-preview-slot')
    expect(renderMarkdown(URL)).toContain(`href="${URL}"`)
  })

  it('turns a line that is one bare URL into a slot holding the plain link', () => {
    const out = renderMarkdownWithLinkPreviews(URL)
    expect(out).toContain('class="masc-link-preview-slot"')
    expect(out).toContain(`data-masc-link-preview-url="${URL}"`)
    expect(out).toContain(`<a href="${URL}" target="_blank" rel="noopener noreferrer">${URL}</a>`)
  })

  it('leaves a URL inside a sentence, a markdown link and a longer line alone', () => {
    expect(renderMarkdownWithLinkPreviews(`보세요 ${URL} 여기`)).not.toContain('masc-link-preview-slot')
    expect(renderMarkdownWithLinkPreviews(`[${URL}](${URL})`)).not.toContain('masc-link-preview-slot')
    expect(renderMarkdownWithLinkPreviews(`${URL}\n다음 줄`)).not.toContain('masc-link-preview-slot')
  })

  it('keeps the YouTube card for a YouTube URL', () => {
    const out = renderMarkdownWithLinkPreviews('https://www.youtube.com/watch?v=aqz-KE-bpKQ')
    expect(out).toContain('masc-youtube-slot')
    expect(out).not.toContain('masc-link-preview-slot')
  })

  it('strips a forged slot whose URL is not an http(s) URL', () => {
    const forged = '<div class="masc-link-preview-slot" data-masc-link-preview-url="javascript:alert(1)">x</div>'
    const out = renderMarkdownWithLinkPreviews(forged)
    expect(out).not.toContain('data-masc-link-preview-url')
    expect(out).not.toContain('masc-link-preview-slot')
  })

  it('isStandaloneLinkUrl accepts only one http(s) URL', () => {
    expect(isStandaloneLinkUrl(URL)).toBe(true)
    expect(isStandaloneLinkUrl('http://example.com')).toBe(true)
    expect(isStandaloneLinkUrl(`${URL} more`)).toBe(false)
    expect(isStandaloneLinkUrl('ftp://example.com/a')).toBe(false)
    expect(isStandaloneLinkUrl(`${URL}?a=1&b=2#x`)).toBe(true)
    expect(isStandaloneLinkUrl(`https://example.com/${'a'.repeat(2100)}`)).toBe(false)
  })
})

describe('link preview cache', () => {
  it('reads a preview from the server response and caches it per URL', async () => {
    post.mockResolvedValue({ previews: { [URL]: preview() }, errors: {} })
    const first = await loadLinkPreview(URL)
    expect(first?.title).toBe('제목')
    const second = await loadLinkPreview(URL)
    expect(second?.title).toBe('제목')
    expect(post).toHaveBeenCalledTimes(1)
  })

  it('shares one request between callers asking at once', async () => {
    post.mockResolvedValue({ previews: { [URL]: preview() }, errors: {} })
    const [a, b] = await Promise.all([loadLinkPreview(URL), loadLinkPreview(URL)])
    expect(a?.url).toBe(URL)
    expect(b?.url).toBe(URL)
    expect(post).toHaveBeenCalledTimes(1)
  })

  it('answers null, and caches the null, when the server reports an error', async () => {
    post.mockResolvedValue({ previews: {}, errors: { [URL]: { cache_state: 'miss' } } })
    expect(await loadLinkPreview(URL)).toBeNull()
    expect(await loadLinkPreview(URL)).toBeNull()
    expect(post).toHaveBeenCalledTimes(1)
  })

  it('asks again when a session change ended the request', async () => {
    post.mockReturnValueOnce(new Promise(() => {}))
      .mockResolvedValue({ previews: { [URL]: preview() }, errors: {} })
    const ended = loadLinkPreview(URL)
    bumpSessionEpoch()
    expect(await loadLinkPreview(URL)).toMatchObject({ url: URL })
    expect(await ended).toBeNull()
    expect(await loadLinkPreview(URL)).toMatchObject({ url: URL })
    expect(post).toHaveBeenCalledTimes(2)
  })

  it('answers null when the request fails', async () => {
    post.mockRejectedValue(new Error('network'))
    expect(await loadLinkPreview(URL)).toBeNull()
  })

  it('clears cached previews and cached null failures when the session epoch advances', async () => {
    post
      .mockResolvedValueOnce({ previews: { [URL]: preview({ title: '첫 세션' }) }, errors: {} })
      .mockResolvedValueOnce({ previews: { [URL]: preview({ title: '둘째 세션' }) }, errors: {} })

    expect((await loadLinkPreview(URL))?.title).toBe('첫 세션')
    expect((await loadLinkPreview(URL))?.title).toBe('첫 세션')
    expect(post).toHaveBeenCalledTimes(1)

    bumpSessionEpoch()
    expect((await loadLinkPreview(URL))?.title).toBe('둘째 세션')
    expect(post).toHaveBeenCalledTimes(2)

    const missingUrl = 'https://example.com/previously-failed'
    post
      .mockResolvedValueOnce({ previews: {}, errors: { [missingUrl]: { cache_state: 'miss' } } })
      .mockResolvedValueOnce({ previews: { [missingUrl]: preview({ url: missingUrl, title: '복구됨' }) }, errors: {} })

    expect(await loadLinkPreview(missingUrl)).toBeNull()
    expect(await loadLinkPreview(missingUrl)).toBeNull()
    expect(post).toHaveBeenCalledTimes(3)

    bumpSessionEpoch()
    expect((await loadLinkPreview(missingUrl))?.title).toBe('복구됨')
    expect(post).toHaveBeenCalledTimes(4)
  })
})

describe('hydrateLinkPreviewSlots', () => {
  it('mounts a card with the site, title, description and image', async () => {
    post.mockResolvedValue({ previews: { [URL]: preview() }, errors: {} })
    const container = document.createElement('div')
    container.innerHTML = slotHtml(URL)
    document.body.append(container)
    const cleanup = hydrateLinkPreviewSlots(container)
    const slot = container.querySelector<HTMLElement>('.masc-link-preview-slot')!
    await waitFor(() => expect(slot.getAttribute('data-masc-link-preview-state')).toBe('ready'))
    const card = container.querySelector<HTMLAnchorElement>('.masc-link-preview')!
    expect(card.getAttribute('href')).toBe(URL)
    expect(card.getAttribute('target')).toBe('_blank')
    expect(card.getAttribute('rel')).toBe('noopener noreferrer')
    expect(card.querySelector('.masc-link-preview-site')?.textContent).toBe('example.com')
    expect(card.querySelector('.masc-link-preview-title')?.textContent).toBe('제목')
    expect(card.querySelector('.masc-link-preview-desc')?.textContent).toBe('설명')
    const image = card.querySelector<HTMLImageElement>('img')!
    expect(image.getAttribute('src')).toBe('https://example.com/og.png')
    expect(image.getAttribute('loading')).toBe('lazy')
    expect(image.getAttribute('referrerpolicy')).toBe('no-referrer')
    cleanup()
    expect(container.querySelector('.masc-link-preview')).toBeNull()
    expect(container.querySelector(`a[href="${URL}"]`)).not.toBeNull()
  })

  it('leaves the plain link when the preview fails', async () => {
    post.mockResolvedValue({ previews: {}, errors: {} })
    const container = document.createElement('div')
    container.innerHTML = slotHtml(URL)
    document.body.append(container)
    hydrateLinkPreviewSlots(container)
    const slot = container.querySelector<HTMLElement>('.masc-link-preview-slot')!
    await waitFor(() => expect(slot.getAttribute('data-masc-link-preview-state')).toBe('failed'))
    expect(container.querySelector('.masc-link-preview')).toBeNull()
    expect(container.querySelector(`a[href="${URL}"]`)).not.toBeNull()
  })

  it('does not render an image whose URL is not http(s)', async () => {
    post.mockResolvedValue({ previews: { [URL]: preview({ image_url: 'data:image/png;base64,AAAA' }) }, errors: {} })
    const container = document.createElement('div')
    container.innerHTML = slotHtml(URL)
    document.body.append(container)
    hydrateLinkPreviewSlots(container)
    await waitFor(() => expect(container.querySelector('.masc-link-preview')).not.toBeNull())
    expect(container.querySelector('img')).toBeNull()
  })

  it('ignores a slot whose URL is not http(s)', () => {
    const container = document.createElement('div')
    container.innerHTML = slotHtml('javascript:alert(1)')
    hydrateLinkPreviewSlots(container)
    expect(post).not.toHaveBeenCalled()
  })
})

describe('MarkdownContent with link previews', () => {
  it('shows the plain link while streaming and the card once the message is complete', async () => {
    post.mockResolvedValue({ previews: { [URL]: preview() }, errors: {} })
    const container = document.createElement('div')
    document.body.append(container)
    await act(async () => {
      render(h(MarkdownContent, { text: URL, linkPreviews: true, streaming: true }), { container })
    })
    expect(container.querySelector('.masc-link-preview-slot')).not.toBeNull()
    expect(container.querySelector('.masc-link-preview')).toBeNull()
    expect(post).not.toHaveBeenCalled()

    await act(async () => {
      render(h(MarkdownContent, { text: URL, linkPreviews: true, streaming: false }), { container })
    })
    await waitFor(() => expect(container.querySelector('.masc-link-preview-title')?.textContent).toBe('제목'))
    expect(post).toHaveBeenCalledTimes(1)
  })

  it('does not ask for a preview when linkPreviews is off', async () => {
    const container = document.createElement('div')
    document.body.append(container)
    await act(async () => {
      render(h(MarkdownContent, { text: URL }), { container })
    })
    expect(container.querySelector('.masc-link-preview-slot')).toBeNull()
    expect(post).not.toHaveBeenCalled()
  })
})
