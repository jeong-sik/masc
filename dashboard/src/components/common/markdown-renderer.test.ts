// @vitest-environment jsdom

import { graphqlOperation } from '../../test-support/graphql-request'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import {
  authSession,
  bumpSessionEpoch,
} from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resourceCache } from '../../core/resource-cache'
import {
  clearWorkspaceMediaCache,
  getWorkspaceMediaCacheStats,
} from '../../lib/workspace-media-cache'
import { currentRoute, initAPlusRouter } from '../../routes/router'
import {
  MarkdownContent,
  clearEmbedMetadataCache,
  renderMarkdown,
} from './markdown-renderer'

const PNG_1X1 = Uint8Array.from(atob(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
), byte => byte.charCodeAt(0))

function wikiPageRow(overrides: Record<string, unknown>): Record<string, unknown> {
  return {
    id: btoa(`WikiPage:${String(overrides.slug ?? 'page')}`),
    slug: 'page',
    file: 'page.md',
    title: 'Page',
    summary: '',
    source: 'OBSERVATION',
    author: 'librarian',
    created: '2026-11-20T00:00:00Z',
    updated: '2026-11-24T05:00:00Z',
    revision: 1,
    tags: [],
    backlinkCount: 0,
    outgoingLinkCount: 0,
    sourcesCount: 0,
    hearsayCount: 0,
    sha256: 'sha-page',
    ...overrides,
  }
}

afterEach(() => {
  clearWorkspaceMediaCache()
  clearEmbedMetadataCache()
  authSession.value = { kind: 'probing' }
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('MarkdownContent', () => {
  it('keeps indented block syntax and inline references in the final paragraph', () => {
    const container = document.createElement('div')
    const text = '   <div>HTML block</div>\n\n   > Quote\n\nTitle\n=====\n\n[ref]: #part\n\n한글 **bold** [part][ref]'
    for (const documentMode of [false, true]) {
      render(h(MarkdownContent, { text, document: documentMode }), { container })
      expect(container.querySelector('.markdown-content > div')?.textContent).toBe('HTML block')
      expect(container.querySelector('blockquote p')?.textContent).toBe('Quote')
      expect(container.querySelector('h1')?.textContent).toBe('Title')
      expect(container.querySelector('p strong')?.textContent).toBe('bold')
      expect(container.querySelector('p a')?.getAttribute('href')).toBe('#part')
    }
  })

  it('renders link with target blank', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, { text: '[link](https://example.com)' }), { container })
    const a = container.querySelector('a') as HTMLAnchorElement
    expect(a).not.toBeNull()
    expect(a?.getAttribute('target')).toBe('_blank')
    expect(a?.getAttribute('rel')).toContain('noopener')
  })

  it('keeps nested emphasis and code in link labels', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, { text: '[**검토** `head`](https://example.test/review)' }), { container })
    expect(container.querySelector('a strong')?.textContent).toBe('검토')
    expect(container.querySelector('a code')?.textContent).toBe('head')
  })

  it('links a failed image to its source when URL.parse is unavailable', () => {
    const container = document.createElement('div')
    class BrowserUrl extends URL {}
    Object.defineProperty(BrowserUrl, 'parse', { value: undefined })
    vi.stubGlobal('URL', BrowserUrl)
    try {
      act(() => render(h(MarkdownContent, { text: '![diagram](https://example.test/diagram.png)' }), { container }))
      container.querySelector('img')?.dispatchEvent(new Event('error'))
      expect(container.querySelector('a')?.getAttribute('href')).toBe('https://example.test/diagram.png')
    } finally {
      render(null, { container })
      vi.unstubAllGlobals()
    }
  })

  it('puts each table in a box that scrolls sideways, in chat and in documents', () => {
    for (const document of [false, true]) {
      const container = window.document.createElement('div')
      render(h(MarkdownContent, { text: '| a | b |\n|---|---|\n| 1 | 2 |', document }), { container })
      const table = container.querySelector('table')
      expect(table?.parentElement?.classList.contains('markdown-table-scroll')).toBe(true)
    }
  })

  it('sanitizes script tags', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, { text: '<script>alert(1)</script>' }), { container })
    expect(container.querySelector('script')).toBeNull()
  })

  it('renders sanitized HTML blocks without unsafe attributes in both chat and document modes', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, {
      text: '<div class="idea-card" onclick="alert(1)"><span data-x="bad">HTML idea</span></div>',
    }), { container })

    const div = container.querySelector('.idea-card') as HTMLDivElement | null
    const span = container.querySelector('span') as HTMLSpanElement | null
    expect(div).not.toBeNull()
    expect(div?.textContent).toContain('HTML idea')
    expect(div?.getAttribute('onclick')).toBeNull()
    expect(span?.getAttribute('data-x')).toBeNull()

    // Document mode also enforces ALLOW_DATA_ATTR: false & FORBID_TAGS
    render(h(MarkdownContent, {
      document: true,
      text: '<div data-evil="1"><iframe src="https://evil.test"></iframe><form></form><span data-masc-media-src="https://evil.test/x.png" class="masc-media-slot">raw</span><a class="masc-embed-card" href="https://evil.test" data-masc-embed-kind="wiki" data-masc-embed-target="design-doc">spoof</a></div>',
    }), { container })
    expect(container.querySelector('iframe')).toBeNull()
    expect(container.querySelector('form')).toBeNull()
    expect(container.querySelector('[data-evil]')).toBeNull()
    // Forged non-workspace data-masc-media-src and mismatched-href embed cards are stripped fail-closed
    expect(container.querySelector('[data-masc-media-src]')).toBeNull()
    expect(container.querySelector('[data-masc-embed-kind]')).toBeNull()
    expect(container.querySelector('.masc-embed-card')).toBeNull()
  })

  it('renders think block as details', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, { text: '<think>hidden thought</think>' }), { container })
    expect(container.querySelector('details')).not.toBeNull()
    expect(container.querySelector('summary')).not.toBeNull()

    render(h(MarkdownContent, { text: '  <THINK>indented uppercase</THINK >' }), { container })
    expect(container.querySelector('details.think-block')).not.toBeNull()
    expect(container.querySelector('details.think-block')?.textContent).toContain('indented uppercase')
  })

  it('keeps #fragment links in-page without target="_blank" when document={false}', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, {
      text: '[Jump](#sec) · [External](https://example.test/doc)',
    }), { container })
    const links = Array.from(container.querySelectorAll('a'))
    expect(links).toHaveLength(2)
    expect(links[0]?.getAttribute('href')).toBe('#sec')
    expect(links[0]?.hasAttribute('target')).toBe(false)
    expect(links[1]?.getAttribute('href')).toBe('https://example.test/doc')
    expect(links[1]?.getAttribute('target')).toBe('_blank')
  })

  it('keeps inline think tags and document fragment navigation intact', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, { text: 'Use `<think>literal</think>`.' }), { container })
    expect(container.querySelector('code')?.textContent).toBe('<think>literal</think>')
    expect(container.querySelector('details')).toBeNull()

    render(h(MarkdownContent, {
      document: true,
      text: '[Appendix](#appendix) · [Spec](https://example.test/spec) · <a href="https://example.test/raw" target="_blank" rel="opener">RawExt</a> · <a href="#appendix" target="_blank">RawFrag</a>\n\n<h2 id="appendix">Appendix</h2>\n\n<details open><summary>Key</summary><kbd>Enter</kbd></details>',
    }), { container })
    const links = Array.from(container.querySelectorAll('a'))
    expect(links).toHaveLength(4)
    expect(links[0]?.getAttribute('href')).toBe('#appendix')
    expect(links[0]?.hasAttribute('target')).toBe(false)
    expect(links[1]?.getAttribute('href')).toBe('https://example.test/spec')
    expect(links[1]?.getAttribute('target')).toBe('_blank')
    expect(links[1]?.getAttribute('rel')).toBe('noopener noreferrer')
    expect(links[2]?.getAttribute('href')).toBe('https://example.test/raw')
    expect(links[2]?.getAttribute('target')).toBe('_blank')
    expect(links[2]?.getAttribute('rel')).toBe('noopener noreferrer')
    expect(links[3]?.getAttribute('href')).toBe('#appendix')
    expect(links[3]?.hasAttribute('target')).toBe(false)
    expect(container.querySelector('#appendix')?.textContent).toBe('Appendix')
    expect(container.querySelector('details[open] kbd')?.textContent).toBe('Enter')
  })

  it('strips target from document links whose href is stripped or empty/fragment after sanitization', () => {
    const container = document.createElement('div')
    render(h(MarkdownContent, {
      document: true,
      text: '[Bad](javascript:alert(1)) · <a href="   " target="_blank">Blank</a> · <a href=" #sec" target="_blank">Padded</a>',
    }), { container })
    const links = Array.from(container.querySelectorAll('a'))
    expect(links).toHaveLength(3)
    expect(links[0]?.hasAttribute('href')).toBe(false)
    expect(links[0]?.hasAttribute('target')).toBe(false)
    expect(links[1]?.hasAttribute('target')).toBe(false)
    expect(links[2]?.hasAttribute('target')).toBe(false)
  })

  it('scrolls to a document fragment without changing the Dashboard route', () => {
    const container = document.createElement('div')
    const previousUrl = window.location.href
    document.body.append(container)
    window.history.replaceState(null, '', '#/knowledge/board')
    const stopRouter = initAPlusRouter()
    try {
      render(h(MarkdownContent, {
        document: true,
        text: '[Appendix](#appendix)\n\n<h2 id="appendix">Appendix</h2>',
      }), { container })
      const scrollIntoView = vi.fn()
      container.querySelector('h2')!.scrollIntoView = scrollIntoView

      const click = new MouseEvent('click', { bubbles: true, cancelable: true })
      container.querySelector('a')!.dispatchEvent(click)

      expect(click.defaultPrevented).toBe(true)
      expect(scrollIntoView).toHaveBeenCalledWith({ block: 'start' })
      expect(window.location.hash).toBe('#/knowledge/board')
      expect(currentRoute.value.path).toBe('/knowledge/board')
    } finally {
      stopRouter()
      window.history.replaceState(null, '', previousUrl)
      initAPlusRouter()()
      render(null, { container })
      container.remove()
    }
  })
})

describe('MarkdownContent workspace media & rich embeds', () => {
  it('emits zero bare <img src="/api/v1/media/..."> for Markdown, Obsidian media, and raw HTML img', () => {
    const sha = 'a'.repeat(64)
    const path = `/api/v1/media/${sha}`

    const mdHtml = renderMarkdown(`![chart](${path})`)
    expect(mdHtml).not.toContain(`<img`)
    expect(mdHtml).toContain(`data-masc-media-src="${path}"`)

    const obsidianHtml = renderMarkdown(`![[media:${sha}|Caption]]`)
    expect(obsidianHtml).not.toContain(`<img`)
    expect(obsidianHtml).toContain(`data-masc-media-src="${path}"`)
    expect(obsidianHtml).toContain(`data-masc-media-alt="Caption"`)

    const rawImgHtml = renderMarkdown(`<img src="${path}" alt="Raw">`)
    expect(rawImgHtml).not.toContain(`<img`)
    expect(rawImgHtml).toContain(`data-masc-media-src="${path}"`)
    expect(rawImgHtml).toContain(`data-masc-media-alt="Raw"`)

    const malformed = renderMarkdown(`![bad](${path}extra#preview)`)
    expect(malformed).not.toContain('<img')
    expect(malformed).toContain('masc-embed-invalid')
  })

  it('hydrates workspace media lazily via IntersectionObserver, opens lightbox, retries on error, and revokes on epoch bump', async () => {
    const sha = 'c'.repeat(64)
    const path = `/api/v1/media/${sha}`
    let blobSeq = 0
    const revokeSpy = vi.fn<(url: string) => void>()
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => `blob:md-media-${++blobSeq}`),
      revokeObjectURL: revokeSpy,
    }))

    const observed: Array<{ target: Element; callback: IntersectionObserverCallback }> = []
    class FakeIntersectionObserver {
      callback: IntersectionObserverCallback
      constructor(callback: IntersectionObserverCallback) {
        this.callback = callback
      }
      observe(target: Element) {
        observed.push({ target, callback: this.callback })
      }
      unobserve() {}
      disconnect() {}
    }
    vi.stubGlobal('IntersectionObserver', FakeIntersectionObserver)

    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(new Response(null, { status: 503 }))
      .mockResolvedValueOnce(new Response(PNG_1X1, { status: 200, headers: { 'Content-Type': 'image/png' } }))
    vi.stubGlobal('fetch', fetchMock)

    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: `![[media:${sha}|Diagram caption]]`,
        }), { container })
      })

      // Before intersection: skeleton loading slot, ZERO network fetch yet!
      expect(fetchMock).toHaveBeenCalledTimes(0)
      expect(container.querySelector('.masc-media-slot')?.getAttribute('data-masc-media-state')).toBe('loading')

      // Trigger intersection -> first attempt 503 -> error + retry button
      const entry = observed[0]!
      entry.callback([{ isIntersecting: true, target: entry.target } as IntersectionObserverEntry], {} as IntersectionObserver)

      await waitFor(() => {
        expect(container.querySelector('.masc-media-retry')).not.toBeNull()
      })
      expect(fetchMock).toHaveBeenCalledTimes(1)
      expect(String(fetchMock.mock.calls[0]?.[0])).toBe(window.location.origin + path)
      expect(fetchMock.mock.calls[0]?.[1]?.credentials).toBe('same-origin')
      expect(new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('Authorization')).toBeNull()

      // Click retry -> 200 PNG -> hydrated blob URL + caption
      const retryBtn = container.querySelector<HTMLButtonElement>('.masc-media-retry')!
      retryBtn.click()

      await waitFor(() => {
        const img = container.querySelector<HTMLImageElement>('.masc-media-img')
        expect(img).not.toBeNull()
        expect(img?.getAttribute('src')).toBe('blob:md-media-1')
        expect(img?.getAttribute('decoding')).toBe('async')
      })
      expect(container.querySelector('.masc-media-caption')?.textContent).toBe('Diagram caption')

      // Click zoom trigger -> opens lightbox modal -> Escape closes it
      const trigger = container.querySelector<HTMLButtonElement>('.masc-media-trigger')!
      fireEvent.click(trigger)
      await waitFor(() => {
        expect(document.querySelector('[role="dialog"][aria-modal="true"]')).not.toBeNull()
      })
      fireEvent.keyDown(document, { key: 'Escape' })
      await waitFor(() => {
        expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeNull()
      })
      await waitFor(() => expect(document.activeElement).toBe(trigger))
      expect(fireEvent.keyDown(trigger, { key: 'Enter', repeat: true })).toBe(false)

      // Unmount releases slot lease; epoch bump revokes object URL
      act(() => render(null, { container }))
      expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
      bumpSessionEpoch()
      expect(revokeSpy).toHaveBeenCalledWith('blob:md-media-1')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('draws a 640px thumbnail for an attachment but opens the lightbox on the original image', async () => {
    const base = `/api/v1/attachments/att_${'d'.repeat(64)}`
    const path = `${base}?download=inline#preview`
    const thumbnail = `${base}?download=inline&max_px=640#preview`
    let blobSeq = 0
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => `blob:md-att-${++blobSeq}`),
      revokeObjectURL: vi.fn(),
    }))
    vi.stubGlobal('IntersectionObserver', undefined)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const originalAnswers = [503, 200]
    const fetchMock = vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      const status = url.includes('max_px=') ? 200 : originalAnswers.shift()!
      return status === 200
        ? new Response(PNG_1X1, { status, headers: { 'Content-Type': 'image/png' } })
        : new Response(null, { status })
    })
    vi.stubGlobal('fetch', fetchMock)
    const fetched = () => fetchMock.mock.calls.map(call => String(call[0]))
    const dialog = () => document.querySelector('[role="dialog"][aria-modal="true"]')

    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, { document: true, text: `![Screenshot](${path})` }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('.masc-media-img')?.getAttribute('src')).toBe('blob:md-att-1')
      })
      expect(fetched()).toEqual([`${window.location.origin}${thumbnail}`])

      // The first original fetch fails: the lightbox says so instead of showing the thumbnail.
      fireEvent.click(container.querySelector<HTMLButtonElement>('.masc-media-trigger')!)
      await waitFor(() => {
        expect(dialog()?.textContent).toContain('원본 이미지를 불러올 수 없습니다')
      })
      expect(dialog()?.querySelector('img')).toBeNull()
      fireEvent.keyDown(document, { key: 'Escape' })
      await waitFor(() => expect(dialog()).toBeNull())

      // Opening again fetches the original path, without the thumbnail query.
      fireEvent.click(container.querySelector<HTMLButtonElement>('.masc-media-trigger')!)
      await waitFor(() => {
        expect(dialog()?.querySelector('img')?.getAttribute('src')).toBe('blob:md-att-2')
      })
      expect(fetched()).toEqual([
        `${window.location.origin}${thumbnail}`,
        `${window.location.origin}${path}`,
        `${window.location.origin}${path}`,
      ])

      fireEvent.keyDown(document, { key: 'Escape' })
      await waitFor(() => expect(dialog()).toBeNull())
      act(() => render(null, { container }))
      expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it.each([
    ['?label=max_px=200#preview', '?label=max_px%3D200&max_px=640#preview'],
    ['?download=inline#max_px=200', '?download=inline&max_px=640#max_px=200'],
    ['?%6dax_px=200#preview', '?%6dax_px=200#preview'],
    ['?max_px=200#preview', '?max_px=200#preview'],
  ])('selects the thumbnail from query parameter names in %s', async (suffix, expectedSuffix) => {
    const base = `/api/v1/attachments/att_${'d'.repeat(64)}`
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:md-att'),
      revokeObjectURL: vi.fn(),
    }))
    vi.stubGlobal('IntersectionObserver', undefined)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = vi.fn<typeof globalThis.fetch>(async () =>
      new Response(PNG_1X1, { headers: { 'Content-Type': 'image/png' } }))
    vi.stubGlobal('fetch', fetchMock)

    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, { document: true, text: `![Screenshot](${base}${suffix})` }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('.masc-media-img')?.getAttribute('src')).toBe('blob:md-att')
      })
      expect(fetchMock.mock.calls.map(([input]) => String(input))).toEqual(
        [`${window.location.origin}${base}${expectedSuffix}`],
      )
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('renders typed wiki, bare wiki, artifact, invalid, and unsupported Obsidian embeds while ignoring code spans', () => {
    const artId = `artifact-${'f'.repeat(32)}`
    const onNavigate = vi.fn()
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          onNavigate,
          text: [
            '![[wiki:system-arch|Architecture]]',
            '![[release-notes]]',
            `![[artifact:${artId}|Bench Report]]`,
            '![[wiki:index]]',
            '![[ftp:secret]]',
            '`![[wiki:in-code]]`',
            '```\n![[wiki:in-fence]]\n```',
          ].join('\n\n'),
        }), { container })
      })

      const wikiCards = container.querySelectorAll<HTMLAnchorElement>('a.masc-embed-card--wiki')
      expect(wikiCards).toHaveLength(2)
      expect(wikiCards[0]?.getAttribute('href')).toBe('#/knowledge/wiki/system-arch')
      expect(wikiCards[0]?.textContent).toContain('Architecture')
      expect(wikiCards[1]?.getAttribute('href')).toBe('#/knowledge/wiki/release-notes')
      expect(wikiCards[1]?.textContent).toContain('release-notes')

      const artCard = container.querySelector<HTMLAnchorElement>('a.masc-embed-card--artifact')
      expect(artCard?.getAttribute('href')).toBe(`#/knowledge/artifacts/${artId}`)
      expect(artCard?.textContent).toContain('Bench Report')

      expect(container.querySelector('.masc-embed-invalid')?.textContent).toContain('wiki:index')
      expect(container.querySelector('.masc-embed-unsupported')?.textContent).toContain('ftp')

      // Code spans and fences stay literal text
      const codeTexts = Array.from(container.querySelectorAll('code')).map((c) => c.textContent)
      expect(codeTexts).toContain('![[wiki:in-code]]')
      expect(codeTexts.some((t) => t?.includes('![[wiki:in-fence]]'))).toBe(true)

      // Clicking embed card invokes onNavigate with canonical route path
      const click = new MouseEvent('click', { bubbles: true, cancelable: true })
      wikiCards[0]!.dispatchEvent(click)
      expect(click.defaultPrevented).toBe(true)
      expect(onNavigate).toHaveBeenCalledWith('/knowledge/wiki/system-arch')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('enriches multiple wiki & artifact embed cards with batched slug lookups and skips fetches when unauthenticated', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const artId = `artifact-${'d'.repeat(32)}`
    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const operation = graphqlOperation(input, init)
      if (operation === 'MarkdownEmbedRuntimeWikiPagesQuery') {
        return Promise.resolve(new Response(JSON.stringify({
          data: {
            wikiPages: [
              wikiPageRow({ slug: 'design-guide', title: 'Design Guide Title', summary: 'Core media contract', revision: 4 }),
              wikiPageRow({ slug: 'ops-runbook', title: 'Ops Runbook', summary: 'Deploy guide', revision: 2 }),
              null,
            ],
          },
        }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
      }
      if (operation === 'MarkdownEmbedRuntimeArtifactsQuery') {
        return Promise.resolve(new Response(JSON.stringify({
          data: {
            publishedArtifacts: {
              __typename: 'PublishedArtifactsListing',
              publishedArtifacts: [
                {
                  artifactId: artId,
                  latestRevision: {
                    title: 'Latency Benchmark',
                    summary: 'p99 under 12ms',
                    format: 'HTML',
                    revision: 3,
                  },
                },
              ],
            },
          },
        }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const container = document.createElement('div')
    document.body.append(container)
    try {
      // Unauthenticated (probing): ZERO network calls!
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: `![[ wiki : design-guide ]]\n\n![[wiki:ops-runbook]]\n\n![[wiki:ghost-page]]\n\n![[ artifact : ${artId} ]]`,
        }), { container })
      })
      expect(fetchMock).toHaveBeenCalledTimes(0)

      // Authenticated admin: enriches all 3 wiki cards via ONE GraphQL wikiPages fetch + 1 GraphQL publishedArtifacts fetch
      authSession.value = makeSignedInSession({ role: 'admin' })
      act(() => {
        bumpSessionEpoch()
      })

      await waitFor(() => {
        const wikiCards = container.querySelectorAll('a.masc-embed-card--wiki')
        expect(wikiCards).toHaveLength(3)
        expect(wikiCards[0]?.textContent).toContain('Design Guide Title')
        expect(wikiCards[0]?.textContent).toContain('Core media contract')
        expect(wikiCards[1]?.textContent).toContain('Ops Runbook')
        expect(wikiCards[2]?.textContent).toContain('문서 없음')
        const artCard = container.querySelector('a.masc-embed-card--artifact')
        expect(artCard?.textContent).toContain('Latency Benchmark')
        expect(artCard?.textContent).toContain('HTML · rev 3')
      })

      const wikiCalls = fetchMock.mock.calls.filter(([input, init]) => graphqlOperation(input, init) === 'MarkdownEmbedRuntimeWikiPagesQuery')
      const artCalls = fetchMock.mock.calls.filter(([input, init]) => graphqlOperation(input, init) === 'MarkdownEmbedRuntimeArtifactsQuery')
      expect(wikiCalls).toHaveLength(1)
      expect(artCalls).toHaveLength(1)
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('enriches an artifact embed card for a multi-account member', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const artId = `artifact-${'e'.repeat(32)}`
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input, init) => {
      const operation = graphqlOperation(input, init)
      if (operation === 'MarkdownEmbedRuntimeArtifactsQuery') {
        return Promise.resolve(new Response(JSON.stringify({
          data: {
            publishedArtifacts: {
              __typename: 'PublishedArtifactsListing',
              publishedArtifacts: [{ artifactId: artId, latestRevision: { title: 'Member Report', summary: '', format: 'MARKDOWN', revision: 1 } }],
            },
          },
        }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))
    authSession.value = makeSignedInSession({
      accountId: 'acc-1',
      email: 'member@example.com',
      displayName: 'Member',
      role: 'worker',
      csrfToken: 'csrf-tok-1',
    })

    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, { document: true, text: `![[artifact:${artId}]]` }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('a.masc-embed-card--artifact')?.textContent).toContain('Member Report')
      })
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('refreshes embed metadata after resourceCache topic invalidation and after TTL expiry', async () => {
    const artId = `artifact-${'f'.repeat(32)}`
    let includeNewItems = false
    let wikiRevision = 1
    let nowMs = 1_700_000_000_000
    vi.spyOn(Date, 'now').mockImplementation(() => nowMs)

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const operation = graphqlOperation(input, init)
      if (operation === 'MarkdownEmbedRuntimeWikiPagesQuery') {
        const pages = includeNewItems
          ? [wikiPageRow({ slug: 'brand-new-doc', title: 'Brand New Doc', summary: 'Freshly saved', revision: wikiRevision })]
          : [null]
        return Promise.resolve(new Response(JSON.stringify({
          data: { wikiPages: pages },
        }), { status: 200, headers: { 'Content-Type': 'application/json' } }))
      }
      if (operation === 'MarkdownEmbedRuntimeArtifactsQuery') {
        const artifacts = includeNewItems
          ? [{ artifactId: artId, latestRevision: { title: 'Fresh Artifact', summary: 'Just published', format: 'MARKDOWN', revision: 1 } }]
          : []
        return Promise.resolve(new Response(JSON.stringify({
          data: { publishedArtifacts: { __typename: 'PublishedArtifactsListing', publishedArtifacts: artifacts } },
        }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    authSession.value = makeSignedInSession({ role: 'admin' })
    act(() => {
      bumpSessionEpoch()
    })

    const container = document.createElement('div')
    document.body.append(container)
    try {
      // 1. Initial render: both missing -> shows "문서 없음" / "산출물 없음"
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: `![[wiki:brand-new-doc]]\n\n![[artifact:${artId}]]`,
        }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('a.masc-embed-card--wiki')?.textContent).toContain('문서 없음')
        expect(container.querySelector('a.masc-embed-card--artifact')?.textContent).toContain('산출물 없음')
      })

      // 2. Author saves new Wiki page (WikiTab calls resourceCache.invalidateTopic('wiki'))
      //    and publishes new Artifact -> topic invalidation immediately refreshes on next render
      includeNewItems = true
      resourceCache.invalidateTopic('wiki')
      resourceCache.invalidateTopic('published_artifacts')

      // Unmounted in a commit of its own: React merges two renders made in one act() into the last one.
      render(null, { container })
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: `![[wiki:brand-new-doc]]\n\n![[artifact:${artId}]]`,
        }), { container })
      })
      await waitFor(() => {
        const wikiCard = container.querySelector('a.masc-embed-card--wiki')
        expect(wikiCard?.textContent).toContain('Brand New Doc')
        expect(wikiCard?.textContent).toContain('rev 1')
        expect(wikiCard?.textContent).not.toContain('문서 없음')
        const artCard = container.querySelector('a.masc-embed-card--artifact')
        expect(artCard?.textContent).toContain('Fresh Artifact')
        expect(artCard?.textContent).not.toContain('산출물 없음')
      })

      // 3. A new Wiki hydration reads the latest revision without an index TTL.
      wikiRevision = 2
      nowMs += 16_000
      // Unmounted in a commit of its own: React merges two renders made in one act() into the last one.
      render(null, { container })
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: '![[wiki:brand-new-doc]]',
        }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('a.masc-embed-card--wiki')?.textContent).toContain('rev 2')
      })
    } finally {
      render(null, { container })
      container.remove()
    }
  })
})

describe('renderMarkdown cache', () => {
  it('reuses sanitized HTML for identical source across calls', () => {
    renderMarkdown.clear()
    expect(renderMarkdown.size).toBe(0)

    const html = renderMarkdown('hello **world**')
    expect(html).toContain('<strong>')
    expect(renderMarkdown.size).toBe(1)

    renderMarkdown('hello **world**')
    expect(renderMarkdown.size).toBe(1) // cache hit: no new entry

    renderMarkdown('a different paragraph')
    expect(renderMarkdown.size).toBe(2)
  })
})

describe('Markdown rich media extensions (callouts, math, YouTube, non-image embeds, syntax fences)', () => {
  it('renders GitHub alert callouts and strips forged callout kinds fail-closed', () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: [
            '> [!IMPORTANT]',
            '> Always use closed sum types.',
            '',
            '> [!CAUTION]',
            '> Never bypass auth.',
            '',
            '<blockquote class="masc-callout" data-masc-callout-kind="evil">forged</blockquote>',
          ].join('\n'),
        }), { container })
      })
      const imp = container.querySelector('blockquote.masc-callout--important')
      expect(imp?.getAttribute('data-masc-callout-kind')).toBe('important')
      expect(imp?.textContent).toContain('Important')
      expect(imp?.textContent).toContain('Always use closed sum types.')
      expect(container.querySelector('blockquote.masc-callout--caution')).not.toBeNull()
      expect(container.querySelector('[data-masc-callout-kind="evil"]')).toBeNull()
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('hydrates inline/display math to MathML, ignores currency, and falls back to code on invalid TeX', async () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: [
            'Price is $5 and $10 while $E = mc^2$ holds.',
            '',
            '$$\\frac{\\alpha}{2}$$',
            '',
            'Malformed: $\\badcmd{1}$',
          ].join('\n'),
        }), { container })
      })
      await waitFor(() => {
        expect(container.querySelectorAll('.masc-math-slot[data-masc-math-state="ready"] math').length).toBe(2)
        expect(container.querySelector('.masc-math-slot[data-masc-math-state="error"] code')?.textContent).toContain('\\badcmd{1}')
      })
      expect(container.textContent).toContain('$5 and $10')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('preserves unfenced shell env-var paths verbatim while keeping Korean postposition math and colon formulas', async () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: [
            '$FOO/$BAR',
            '',
            '경로는 $XDG_DATA_HOME/$KEEPER_NAME 입니다',
            '',
            '$XDG_CONFIG_HOME/$APP/config',
            '',
            '$PATH:$HOME',
            '',
            '변수 $a$는 상수이고 함수 $f: A \\to B$이다.',
          ].join('\n'),
        }), { container })
      })
      await waitFor(() => {
        expect(container.querySelectorAll('.masc-math-slot[data-masc-math-state="ready"] math').length).toBe(2)
      })
      // Unfenced env-var paths must remain literal text with zero math/code corruption
      expect(container.textContent).toContain('$FOO/$BAR')
      expect(container.textContent).toContain('경로는 $XDG_DATA_HOME/$KEEPER_NAME 입니다')
      expect(container.textContent).toContain('$XDG_CONFIG_HOME/$APP/config')
      expect(container.textContent).toContain('$PATH:$HOME')
      expect(container.querySelectorAll('code')).toHaveLength(0)
      // Korean postposition "$a$는" and colon formula "$f: A \to B$" both render MathML cleanly
      const maths = Array.from(container.querySelectorAll('.masc-math-slot[data-masc-math-state="ready"] math'))
      expect(maths[0]?.textContent).toBe('a')
      expect(container.textContent).toContain('는 상수이고')
      expect(maths[1]?.textContent).toContain('→')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('keeps fallback link visible inside standalone YouTube slot while streaming', () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          streaming: true,
          text: 'https://youtu.be/dQw4w9WgXcQ?t=30',
        }), { container })
      })
      const link = container.querySelector('.masc-youtube-slot a')
      expect(link?.getAttribute('href')).toBe('https://youtu.be/dQw4w9WgXcQ?t=30')
      expect(link?.textContent).toBe('https://youtu.be/dQw4w9WgXcQ?t=30')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('hydrates standalone YouTube URLs and ![[youtube:...]] to click-to-play cards while keeping invalid/inline links as anchors', async () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: [
            'https://youtu.be/dQw4w9WgXcQ?t=30',
            '',
            '![[youtube:dQw4w9WgXcQ|Demo Clip]]',
            '',
            'https://youtu.be/dQw4w9WgXcQ?t=notanumber',
            '',
            'See [inline video](https://youtu.be/dQw4w9WgXcQ) for context.',
          ].join('\n'),
        }), { container })
      })

      await waitFor(() => {
        expect(container.querySelectorAll('[data-testid="youtube-embed-card"]').length).toBe(2)
      })
      // Zero iframes before user clicks
      expect(container.querySelector('iframe')).toBeNull()
      // Invalid timestamp and inline link stay <a>
      const anchors = Array.from(container.querySelectorAll('a')).map((a) => a.getAttribute('href'))
      expect(anchors).toContain('https://youtu.be/dQw4w9WgXcQ?t=notanumber')
      expect(anchors).toContain('https://youtu.be/dQw4w9WgXcQ')
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('falls back to /meta and mounts AudioAttachmentCard when ?max_px=640 returns HTTP 422 on non-image Markdown embed', async () => {
    const sha = 'e'.repeat(64)
    const attId = `att_${sha}`
    const path = `/api/v1/attachments/${attId}`
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:md-audio-1'),
      revokeObjectURL: vi.fn(),
    }))
    const fetchMock = vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      if (url.includes('max_px=640')) {
        return new Response(JSON.stringify({ code: 'not_an_image' }), { status: 422 })
      }
      if (url.endsWith('/meta')) {
        return new Response(JSON.stringify({
          id: attId,
          attachment_id: attId,
          sha256: sha,
          url: path,
          kind: 'audio',
          mime_type: 'audio/wav',
          filename: 'synth.wav',
          bytes: 2048,
        }), { status: 200, headers: { 'Content-Type': 'application/json' } })
      }
      return new Response(new Uint8Array([0x52, 0x49, 0x46, 0x46]), {
        status: 200,
        headers: { 'Content-Type': 'audio/wav' },
      })
    })
    vi.stubGlobal('fetch', fetchMock)

    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, { document: true, text: `![Voice](${path})` }), { container })
      })
      await waitFor(() => {
        const audioCard = container.querySelector('[data-testid="attachment-audio-card"]')
        expect(audioCard).not.toBeNull()
        expect(audioCard?.querySelector('audio')?.getAttribute('src')).toBe('blob:md-audio-1')
      })
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('enhances fenced code blocks with language badge, syntax tokens, line numbers, wrap toggle, and copy', async () => {
    const container = document.createElement('div')
    document.body.append(container)
    try {
      act(() => {
        render(h(MarkdownContent, {
          document: true,
          text: '```ocaml\nlet answer = 42\n```',
        }), { container })
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="rich-code-block"] .tok-kw')?.textContent).toBe('let')
      })
      expect(container.querySelector('.rich-code-gutter')?.textContent).toBe('1')
      const wrapBtn = container.querySelector('[data-testid="rich-code-wrap-btn"]') as HTMLButtonElement
      fireEvent.click(wrapBtn)
      expect(container.querySelector('.rich-code-block.is-wrapped')).not.toBeNull()
    } finally {
      render(null, { container })
      container.remove()
    }
  })
})

describe('MarkdownContent collapsible long code blocks', () => {
  it('uses higher fold threshold in document mode, keeps chat at 12 lines, and renders bottom expand bar', async () => {
    const midLines = Array.from({ length: 34 }, (_, idx) => `const line_${idx + 1} = "extreme-payload-check-${idx + 1}";`).join('\n')
    const docLongLines = Array.from({ length: 56 }, (_, idx) => `Theorem t_${idx + 1} : True. Proof. exact I. Qed.`).join('\n')
    const shortLines = 'const shortVal = 42\nconsole.log(shortVal)'
    const chatMd = `\`\`\`ts\n${midLines}\n\`\`\`\n\n\`\`\`js\n${shortLines}\n\`\`\``
    const docMd = `\`\`\`ts\n${midLines}\n\`\`\`\n\n\`\`\`rocq\n${docLongLines}\n\`\`\``

    const container = document.createElement('div')
    document.body.append(container)
    try {
      // Chat mode folds > 12 lines / 1024 bytes and shows bottom expand bar
      await act(async () => {
        render(h(MarkdownContent, { document: false, text: chatMd }), { container })
      })

      const chatFolds = container.querySelectorAll<HTMLElement>('.rich-code-block[data-collapsed]')
      expect(chatFolds).toHaveLength(1)
      const chatFold = chatFolds[0]!
      expect(chatFold.getAttribute('data-collapsed')).toBe('true')
      expect(chatFold.dataset.lang).toBe('ts')
      const chatMeta = chatFold.querySelector('.rich-code-line-count')
      expect(chatMeta?.textContent).toContain('34줄')
      expect(chatMeta?.textContent).toMatch(/KB|B/)

      const toggleBtn = chatFold.querySelector<HTMLButtonElement>('[data-testid="md-code-toggle"]')!
      expect(toggleBtn.getAttribute('aria-expanded')).toBe('false')
      expect(toggleBtn.textContent).toBe('펼치기')
      const expandBar = chatFold.querySelector<HTMLButtonElement>('[data-testid="md-code-expand-bar"]')!
      expect(expandBar.textContent).toBe('전체 코드 펼치기 (34줄)')

      // Expand via bottom bar
      fireEvent.click(expandBar)
      expect(chatFold.getAttribute('data-collapsed')).toBe('false')
      expect(toggleBtn.getAttribute('aria-expanded')).toBe('true')
      expect(toggleBtn.textContent).toBe('접기')
      expect(chatFold.querySelector('[data-testid="md-code-expand-bar"]')).toBeNull()

      // Collapse again
      fireEvent.click(toggleBtn)
      expect(chatFold.getAttribute('data-collapsed')).toBe('true')
      expect(toggleBtn.getAttribute('aria-expanded')).toBe('false')
      expect(chatFold.querySelector('[data-testid="md-code-expand-bar"]')).not.toBeNull()

      // Short code block remains unwrapped
      const codeCards = container.querySelectorAll('.rich-code-block')
      expect(codeCards).toHaveLength(2)
      expect(codeCards[1]!.hasAttribute('data-collapsed')).toBe(false)

      // Document mode leaves 34-line block unfolded and folds 56-line Rocq block
      await act(async () => {
        render(h(MarkdownContent, { document: true, text: docMd }), { container })
      })
      const docFolds = container.querySelectorAll<HTMLElement>('.rich-code-block[data-collapsed]')
      expect(docFolds).toHaveLength(1)
      expect(docFolds[0]!.dataset.lang).toBe('rocq')
      expect(docFolds[0]!.querySelector('[data-testid="md-code-expand-bar"]')?.textContent).toBe('전체 코드 펼치기 (56줄)')
      expect(container.querySelectorAll('.rich-code-block')[0]!.hasAttribute('data-collapsed')).toBe(false)

      // Streaming mode leaves long code blocks unfolded until complete
      act(() => {
        render(h(MarkdownContent, { document: false, streaming: true, text: chatMd }), { container })
      })
      expect(container.querySelector('.rich-code-block[data-collapsed]')).toBeNull()
    } finally {
      render(null, { container })
      container.remove()
    }
  })

  it('marks markdown-table-scroll containers keyboard-accessible post-DOMPurify while keeping user tabindex/role stripped in chat mode', () => {
    for (const documentMode of [false, true]) {
      const container = window.document.createElement('div')
      try {
        render(h(MarkdownContent, {
          document: documentMode,
          text: [
            '| col1 | col2 |',
            '|------|------|',
            '| v1   | v2   |',
            '',
            '<div class="user-raw" tabindex="999" role="button">plain</div>',
            '<div class="markdown-table-scroll forged-scroll">not a table</div>',
          ].join('\n'),
        }), { container })

        const table = container.querySelector('table')
        const scrollBox = table?.parentElement
        expect(scrollBox?.classList.contains('markdown-table-scroll')).toBe(true)
        expect(scrollBox?.getAttribute('tabindex')).toBe('0')
        expect(scrollBox?.getAttribute('role')).toBe('region')
        expect(scrollBox?.getAttribute('aria-label')).toBe('표')

        // A div with the scroll class but no direct table child is not promoted to a keyboard region.
        const forged = container.querySelector('.forged-scroll')
        expect(forged).not.toBeNull()
        expect(forged?.getAttribute('tabindex')).toBeNull()
        expect(forged?.getAttribute('role')).toBeNull()
        expect(forged?.getAttribute('aria-label')).toBeNull()

        // Chat mode's explicit ALLOWED_ATTR continues stripping user-authored tabindex/role.
        if (!documentMode) {
          const userRaw = container.querySelector('.user-raw')
          expect(userRaw).not.toBeNull()
          expect(userRaw?.getAttribute('tabindex')).toBeNull()
          expect(userRaw?.getAttribute('role')).toBeNull()
        }
      } finally {
        render(null, { container })
      }
    }
  })

  it('wraps raw HTML tables in a keyboard-accessible markdown-table-scroll without double-wrapping nested tables', () => {
    for (const documentMode of [false, true]) {
      const container = window.document.createElement('div')
      try {
        render(h(MarkdownContent, {
          document: documentMode,
          text: '<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td><table><tbody><tr><td>nested</td></tr></tbody></table></td></tr></tbody></table>',
        }), { container })

        const scrollBoxes = container.querySelectorAll('div.markdown-table-scroll')
        expect(scrollBoxes).toHaveLength(1)
        const scrollBox = scrollBoxes[0]!
        expect(scrollBox.getAttribute('tabindex')).toBe('0')
        expect(scrollBox.getAttribute('role')).toBe('region')
        expect(scrollBox.getAttribute('aria-label')).toBe('표')
        expect(scrollBox.firstElementChild?.tagName).toBe('TABLE')
        const nestedTable = scrollBox.querySelector('td > table')
        expect(nestedTable).not.toBeNull()
        expect(nestedTable?.parentElement?.tagName).toBe('TD')
      } finally {
        render(null, { container })
      }
    }
  })
})

describe('MarkdownContent Korean / CJK range tilde, backtick, and emphasis handling', () => {
  it.each([false, true])('preserves Korean range tildes, tilde-adjacent codespans, and CJK-flanked emphasis (document=%s)', (documentMode) => {
    const container = window.document.createElement('div')
    try {
      const sample = [
        '2026-12-30T02:22Z~02:23Z / 11:22~11:23 KST (`02:22:52Z`~`02:23:09Z` 실측)',
        '',
        '10~20개, 30~40개 및 ~근사치~ 는 유지되고 ~~취소선~~과 ~~`old`~~을 지운다.',
        '',
        '**`askda8cb91da9e36883`**을 확인하고 **(테스트)**을 거쳐 **100%**를 달성했다.',
        '',
        '앞**`code`**뒤 · **`02:22:52Z`**~**`02:23:09Z`** · **외부 (**내부**) 끝** · **$a * b$**을',
        '',
        '**"내부"**을 · **\'내부\'**을 · **외부 "**내부**" 끝** · ~~외부 "~~내부~~" 끝~~',
        '',
        '***(테스트)***을 · 앞***`code`***뒤 · **외부 *`code`***을',
      ].join('\n')

      render(h(MarkdownContent, { document: documentMode, text: sample }), { container })

      const paragraphs = Array.from(container.querySelectorAll('p'))
      expect(paragraphs).toHaveLength(6)

      // 1. Single-tilde ranges do not trigger <del>, and tilde immediately before `` ` `` keeps both codespans.
      expect(paragraphs[0]!.querySelectorAll('del')).toHaveLength(0)
      expect(Array.from(paragraphs[0]!.querySelectorAll('code'), el => el.textContent)).toEqual([
        '02:22:52Z',
        '02:23:09Z',
      ])
      expect(paragraphs[0]!.textContent).toBe('2026-12-30T02:22Z~02:23Z / 11:22~11:23 KST (02:22:52Z~02:23:09Z 실측)')

      // 2. Double-tilde strikethrough still works including CJK right-flanking around inline code.
      expect(Array.from(paragraphs[1]!.querySelectorAll('del'), el => el.textContent)).toEqual(['취소선', 'old'])
      expect(paragraphs[1]!.querySelector('del > code')?.textContent).toBe('old')
      expect(paragraphs[1]!.textContent).toContain('10~20개, 30~40개 및 ~근사치~')

      // 3. Bold around inline code, parens, and punctuation attaches directly to Korean particles without raw **.
      expect(Array.from(paragraphs[2]!.querySelectorAll('strong'), el => el.textContent)).toEqual([
        'askda8cb91da9e36883',
        '(테스트)',
        '100%',
      ])
      expect(paragraphs[2]!.querySelector('strong > code')?.textContent).toBe('askda8cb91da9e36883')
      expect(paragraphs[2]!.textContent).not.toContain('**')

      // 4. Opening after CJK, tilde between bold codespans, nested bold, and inline math inside bold.
      expect(paragraphs[3]!.textContent).not.toContain('**')
      expect(Array.from(paragraphs[3]!.querySelectorAll('strong > code'), el => el.textContent)).toEqual([
        'code',
        '02:22:52Z',
        '02:23:09Z',
      ])
      expect(paragraphs[3]!.querySelector('strong > strong')?.textContent).toBe('내부')
      expect(paragraphs[3]!.querySelector('strong > .masc-math-slot')?.getAttribute('data-masc-math-tex'))
        .toBe(encodeURIComponent('a * b'))

      // 5. Quoted CJK emphasis and nested emphasis/strikethrough after space-preceded quotes.
      expect(paragraphs[4]!.textContent).not.toContain('**')
      expect(paragraphs[4]!.textContent).not.toContain('~~')
      expect(Array.from(paragraphs[4]!.querySelectorAll(':scope > strong'), el => el.textContent)).toEqual([
        '"내부"',
        "'내부'",
        '외부 "내부" 끝',
      ])
      expect(paragraphs[4]!.querySelector('strong > strong')?.textContent).toBe('내부')
      expect(paragraphs[4]!.querySelector(':scope > del')?.textContent).toBe('외부 "내부" 끝')
      expect(paragraphs[4]!.querySelector('del > del')?.textContent).toBe('내부')

      // 6. Bold-italic (`***`) and bold ending in italic codespan keep CJK flanking intact.
      expect(paragraphs[5]!.textContent).not.toContain('*')
      expect(Array.from(paragraphs[5]!.querySelectorAll('em > strong'), el => el.textContent)).toEqual([
        '(테스트)',
        'code',
      ])
      expect(paragraphs[5]!.querySelector('em > strong > code')?.textContent).toBe('code')
      expect(paragraphs[5]!.querySelector('strong > em > code')?.textContent).toBe('code')
    } finally {
      render(null, { container })
    }
  })

  it.each([false, true])('keeps underscores, ASCII intraword punct, single-* multiplication/footnotes, escapes, URLs, and code fences untouched (document=%s)', (documentMode) => {
    const container = window.document.createElement('div')
    try {
      const sample = [
        'foo_bar_baz 한글_변수_이름',
        '',
        'a**(b)**c',
        '',
        '단가*(수량+1)*환율',
        '',
        '3만원*(부가세 별도), 5만원*(할인가)',
        '',
        '*(부가세 별도)*참고',
        '',
        '\\*\\*`code`\\*\\*을',
        '',
        'https://example.com/a**b**c',
        '',
        '```md',
        '**`code`**을 10~20~30',
        '```',
      ].join('\n')

      render(h(MarkdownContent, { document: documentMode, text: sample }), { container })

      const paragraphs = Array.from(container.querySelectorAll('p'))
      expect(paragraphs).toHaveLength(7)
      expect(container.querySelectorAll('em, strong, del')).toHaveLength(0)
      expect(paragraphs[0]!.textContent).toBe('foo_bar_baz 한글_변수_이름')
      expect(paragraphs[1]!.textContent).toBe('a**(b)**c')
      expect(paragraphs[2]!.textContent).toBe('단가*(수량+1)*환율')
      expect(paragraphs[3]!.textContent).toBe('3만원*(부가세 별도), 5만원*(할인가)')
      expect(paragraphs[4]!.textContent).toBe('*(부가세 별도)*참고')
      expect(paragraphs[5]!.querySelector('code')?.textContent).toBe('code')
      expect(paragraphs[5]!.textContent).toBe('**code**을')
      expect(paragraphs[6]!.querySelector('a')?.getAttribute('href')).toBe('https://example.com/a**b**c')
      expect(container.querySelector('pre code')?.textContent).toContain('**`code`**을 10~20~30')
    } finally {
      render(null, { container })
    }
  })
})
