// @vitest-environment jsdom
import { storedUpload } from '../../test-support/attachment-upload'
import { graphqlOperation } from '../../test-support/graphql-request'
import { afterEach, beforeEach, describe, expect, it, vi, onTestFinished } from 'vitest'
import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { authSession, bumpSessionEpoch, wipeTransientSecrets } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactsListingGqlEnvelope,
} from '../../test-support/published-artifacts-graphql'
import { resourceCache } from '../../core/resource-cache'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { normalizeWikiGraphqlFixture } from '../../test-support/wiki-graphql'
import { shellToasts } from '../../shell/shell-state'
import { WikiTab } from './wiki-tab'

const VALID_SHA = 'e'.repeat(64)
const VALID_ATT_ID = `att_${VALID_SHA}`
const VALID_ATT_URL = `/api/v1/attachments/${VALID_ATT_ID}`
const ARTIFACT_ID = 'artifact-0123456789abcdef0123456789abcdef'
const PNG_BYTES = new Uint8Array([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
])
const SVG_BYTES = new TextEncoder().encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>')

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(normalizeWikiGraphqlFixture(body)), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeAttachmentResponse(init: RequestInit | undefined, sha: string, width = 320, height = 200): Response {
  return storedUpload(init, {
    attachment_id: `att_${sha}`, mime_type: 'image/png', kind: 'image', width, height,
  })
}

async function flushUi(ticks = 6): Promise<void> {
  for (let i = 0; i < ticks; i += 1) {
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
  }
}

function makeWikiMocks(uploadHandler?: (init?: RequestInit) => Promise<Response> | Response) {
  const allPages = [
    {
      slug: 'arch-notes',
      file: 'arch-notes.md',
      title: 'Architecture Notes',
      summary: 'Core notes',
      source: 'OBSERVATION',
      author: 'librarian',
      created: '2026-11-20T00:00:00Z',
      updated: '2026-11-26T00:00:00Z',
      revision: 1,
      tags: ['core'],
      backlinkCount: 0,
      outgoingLinkCount: 0,
      sourcesCount: 0,
      hearsayCount: 0,
      sha256: 'f'.repeat(64),
    },
    {
      slug: 'media-guide',
      file: 'media-guide.md',
      title: 'Media Guide',
      summary: 'How images work',
      source: 'RESEARCH',
      author: 'sangsu',
      created: '2026-11-21T00:00:00Z',
      updated: '2026-11-25T00:00:00Z',
      revision: 2,
      tags: ['media'],
      backlinkCount: 0,
      outgoingLinkCount: 0,
      sourcesCount: 0,
      hearsayCount: 0,
      sha256: 'b'.repeat(64),
    },
  ]
  return vi.fn<typeof fetch>(async (input, init) => {
    const url = String(input)
    if (url === '/api/v1/attachments' && init?.method === 'POST') {
      if (uploadHandler) return uploadHandler(init)
      return makeAttachmentResponse(init, VALID_SHA)
    }
    if (isPublishedArtifactsListGqlUrl(url)) {
      return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
        artifacts: [
          {
            id: ARTIFACT_ID,
            revision: 1,
            title: 'System Benchmark',
            summary: 'HTML report',
            format: 'html',
            author: 'sangsu',
            created_at: '2026-11-26T00:00:00Z',
            body: { _blob: { sha256: 'd'.repeat(64), bytes: 512 } },
          },
        ],
        diagnostics: [],
      }))
    }
    const operation = graphqlOperation(url, init)
    if (operation === 'WikiPageDetailQuery') {
      const parsed = new URL(url, 'http://localhost')
      const vars = parsed.searchParams.get('variables')
      const slug = vars ? (JSON.parse(vars) as { slug?: string }).slug : 'arch-notes'
      if (slug === 'media-guide') {
        return jsonResponse({
          data: {
            wikiPage: {
              slug: 'media-guide',
              file: 'media-guide.md',
              title: 'Media Guide',
              summary: 'How images work',
              source: 'RESEARCH',
              author: 'sangsu',
              created: '2026-11-21T00:00:00Z',
              updated: '2026-11-25T00:00:00Z',
              revision: 2,
              tags: ['media'],
              sha256: 'b'.repeat(64),
              bodyMarkdown: '# Media\n\nGuide body.',
              outgoingLinks: [],
              backlinks: [],
              lintFindings: [],
            },
          },
        })
      }
      return jsonResponse({
        data: {
          wikiPage: {
            slug: 'arch-notes',
            file: 'arch-notes.md',
            title: 'Architecture Notes',
            summary: 'Core notes',
            source: 'OBSERVATION',
            author: 'librarian',
            created: '2026-11-20T00:00:00Z',
            updated: '2026-11-26T00:00:00Z',
            revision: 1,
            tags: ['core'],
            sha256: 'f'.repeat(64),
            bodyMarkdown: '# Intro\n\nExisting paragraph.',
            outgoingLinks: [],
            backlinks: [],
            lintFindings: [],
          },
        },
      })
    }
    if (operation === 'WikiSearchQuery') {
      const parsed = new URL(url, 'http://localhost')
      const raw = parsed.searchParams.get('variables')
      const variables = raw ? JSON.parse(raw) as { query?: string } : {}
      const query = variables.query?.trim().toLowerCase() ?? ''
      const results = allPages
        .filter((page) => page.title.toLowerCase().includes(query)
          || page.slug.includes(query)
          || page.tags.some((tag) => tag.toLowerCase().includes(query)))
        .map((page) => ({ ...page, score: 1, matchTier: 'WHOLE_QUERY', snippets: [] }))
      return jsonResponse({ data: { wikiSearch: { query: variables.query ?? '', limit: 30, results } } })
    }
    if (operation === 'WikiTabIndexQuery') {
      const parsed = new URL(url, 'http://localhost')
      const raw = parsed.searchParams.get('variables')
      const variables = raw ? JSON.parse(raw) as { tag?: string | null } : {}
      const pages = variables.tag
        ? allPages.filter((page) => page.tags.includes(variables.tag!))
        : allPages
      return jsonResponse({
        data: {
          wikiIndex: {
            pagesTotal: pages.length,
            pagesReadable: pages.length,
            pagesUnreadable: 0,
            pages,
            lint: { totalFindings: 0, logHoleSuppressed: false, orphans: [], counts: [], duplicateTitleCandidates: [], findings: [] },
          },
        },
      })
    }
    if (operation === 'WikiTabLintQuery') {
      return jsonResponse({
        data: {
          wikiIndex: {
            pagesTotal: allPages.length,
            pagesReadable: allPages.length,
            pagesUnreadable: 0,
            pages: allPages,
            lint: { totalFindings: 0, logHoleSuppressed: false, orphans: [], counts: [], duplicateTitleCandidates: [], findings: [] },
          },
        },
      })
    }
    return jsonResponse({})
  })
}

describe('WikiTab authoring productivity UX', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    wipeTransientSecrets()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'wiki-upload-csrf' })
    bumpSessionEpoch()
  })

  afterEach(() => {
    render(null, { container })
    document.body.removeChild(container)
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    wipeTransientSecrets()
    vi.restoreAllMocks()
  })

  async function chooseTag(tag: string): Promise<void> {
    const select = await vi.waitFor(() => {
      const filters = container.querySelector<HTMLDetailsElement>('.kn-wiki-filters')!
      if (!filters.open) filters.querySelector('summary')!.click()
      const control = filters.querySelector<HTMLSelectElement>('[data-testid="wiki-tag-filter"]')!
      expect([...control.options].some(option => option.value === tag)).toBe(true)
      return control
    }, { timeout: 5000 })
    select.value = tag
    select.dispatchEvent(new Event('change', { bubbles: true }))
  }

  async function enterWikiEditor(): Promise<HTMLTextAreaElement> {
    render(
      html`<${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const editBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.trim() === '편집',
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    await act(async () => {
      editBtn.click()
    })
    return await vi.waitFor(() => {
      const ta = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Markdown 본문 편집기"]')
      expect(ta).not.toBeNull()
      return ta!
    }, { timeout: 5000 })
  }

  it('supports split, write-only, and live preview modes updating as the author types', async () => {
    globalThis.fetch = makeWikiMocks()
    const textarea = await enterWikiEditor()

    // Default split mode renders both textarea and live MarkdownContent document preview
    expect(container.querySelector('[data-testid="wiki-editor-workspace"]')?.getAttribute('data-view-mode')).toBe('split')
    const preview = container.querySelector('[data-testid="wiki-editor-live-preview"]')!
    expect(preview).not.toBeNull()
    expect(preview.querySelector('h1')?.textContent).toBe('Intro')

    // Live preview updates after split-mode debounce as text changes
    textarea.value = '## Updated Live Heading\n\n| A | B |\n| - | - |\n| 1 | 2 |'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => {
      expect(preview.querySelector('h2')?.textContent).toBe('Updated Live Heading')
      expect(preview.querySelector('table')).not.toBeNull()
    }, { timeout: 2000 })

    // Switch to write-only mode
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-editor-mode-write"]')!.click()
    await flushUi(2)
    expect(container.querySelector('[data-testid="wiki-editor-live-preview"]')).toBeNull()
    expect(container.querySelector('textarea[aria-label="Markdown 본문 편집기"]')).not.toBeNull()

    // Switch to preview-only mode
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-editor-mode-preview"]')!.click()
    await flushUi(2)
    expect(container.querySelector('textarea[aria-label="Markdown 본문 편집기"]')).toBeNull()
    expect(container.querySelector('[data-testid="wiki-editor-live-preview"] h2')?.textContent).toBe('Updated Live Heading')
  })

  it('uploads pasted PNG image via POST /api/v1/attachments and inserts canonical Markdown at cursor', async () => {
    const fetchMock = makeWikiMocks()
    globalThis.fetch = fetchMock
    const textarea = await enterWikiEditor()

    textarea.value = 'Before  After'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    textarea.focus()
    textarea.setSelectionRange(7, 7)
    textarea.dispatchEvent(new Event('select', { bubbles: true }))
    await flushUi(2)

    const pngFile = new File([PNG_BYTES], 'arch-diagram.png', { type: 'image/png' })
    const pasteEvent = new Event('paste', { bubbles: true, cancelable: true })
    Object.defineProperty(pasteEvent, 'clipboardData', {
      value: { files: [pngFile], items: [], types: ['Files'] },
    })
    textarea.dispatchEvent(pasteEvent)
    await flushUi(8)

    expect(pasteEvent.defaultPrevented).toBe(true)
    expect(textarea.value).toBe(`Before ![arch-diagram](${VALID_ATT_URL}) After`)
    const uploadCall = fetchMock.mock.calls.find(([url, init]) => String(url) === '/api/v1/attachments' && init?.method === 'POST')
    expect(uploadCall).toBeDefined()
    expect((uploadCall![1]?.headers as Record<string, string>)['Content-Type']).toBe('image/png')
    expect((uploadCall![1]?.headers as Record<string, string>)['x-masc-csrf-token']).toBe('wiki-upload-csrf')
    expect((uploadCall![1]?.headers as Record<string, string>).Authorization).toBeUndefined()
  })

  it('inserts a download link when a pasted PNG reuses an opaque document', async () => {
    const fetchMock = makeWikiMocks(init => storedUpload(init, {
      attachment_id: `att_${VALID_SHA}`, mime_type: 'application/octet-stream',
      origin: 'tool_capture', filename: 'earlier.bin', kind: 'document',
    }))
    globalThis.fetch = fetchMock
    const textarea = await enterWikiEditor()
    textarea.value = 'File '
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    textarea.focus()
    textarea.setSelectionRange(5, 5)
    textarea.dispatchEvent(new Event('select', { bubbles: true }))
    await flushUi(2)
    const png = new File([PNG_BYTES], 'original.png', { type: 'image/png' })
    const paste = new Event('paste', { bubbles: true, cancelable: true })
    Object.defineProperty(paste, 'clipboardData', { value: { files: [png], items: [], types: ['Files'] } })
    textarea.dispatchEvent(paste)
    await vi.waitFor(() => expect(textarea.value).toBe(`File [original.png](${VALID_ATT_URL})`))
    expect(fetchMock.mock.calls.filter(([url, init]) => String(url) === '/api/v1/attachments' && init?.method === 'POST')).toHaveLength(1)
  })

  it('shows drag-and-drop overlay, uploads dropped image, and rejects SVG with an explicit error', async () => {
    const fetchMock = makeWikiMocks()
    globalThis.fetch = fetchMock
    const textarea = await enterWikiEditor()
    const dropzone = container.querySelector<HTMLElement>('[data-testid="wiki-editor-dropzone"]')!

    const dragEnter = new Event('dragenter', { bubbles: true, cancelable: true })
    Object.defineProperty(dragEnter, 'dataTransfer', { value: { types: ['Files'], files: [] } })
    dropzone.dispatchEvent(dragEnter)
    await flushUi(2)
    expect(container.querySelector('[data-testid="wiki-editor-drop-overlay"]')).not.toBeNull()

    // Drop an SVG -> blocked client-side before network, shows alert + error toast
    const svgFile = new File([SVG_BYTES], 'vector.svg', { type: 'image/svg+xml' })
    const badDrop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(badDrop, 'dataTransfer', { value: { types: ['Files'], files: [svgFile], items: [] } })
    dropzone.dispatchEvent(badDrop)
    await flushUi(6)

    expect(container.querySelector('[data-testid="wiki-editor-drop-overlay"]')).toBeNull()
    expect(container.querySelector('[data-testid="wiki-editor-upload-error"]')?.textContent).toContain('SVG')
    expect(shellToasts.value.some((t) => t.tone === 'error' && t.message.includes('SVG'))).toBe(true)
    expect(fetchMock.mock.calls.some(([url]) => String(url) === '/api/v1/attachments')).toBe(false)

    // Drop a valid PNG -> uploads and inserts
    const pngFile = new File([PNG_BYTES], 'chart.png', { type: 'image/png' })
    const goodDrop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(goodDrop, 'dataTransfer', { value: { types: ['Files'], files: [pngFile], items: [] } })
    dropzone.dispatchEvent(goodDrop)
    await flushUi(8)

    expect(container.querySelector('[data-testid="wiki-editor-upload-error"]')).toBeNull()
    expect(textarea.value).toContain(`![chart](${VALID_ATT_URL})`)
  })

  it('inserts ![[wiki:<slug>]] and ![[artifact:<id>]] via Quick Embed Picker at cursor', async () => {
    globalThis.fetch = makeWikiMocks()
    const textarea = await enterWikiEditor()
    textarea.value = 'See: '
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    textarea.focus()
    textarea.setSelectionRange(5, 5)
    textarea.dispatchEvent(new Event('select', { bubbles: true }))
    await flushUi(2)

    // Insert Wiki embed
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    await flushUi(2)
    const wikiOption = await vi.waitFor(() => {
      const option = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-option-wiki-media-guide"]')
      expect(option).not.toBeNull()
      return option!
    })
    wikiOption.click()
    await flushUi(2)
    expect(textarea.value).toBe('See: ![[wiki:media-guide]]')

    // Insert Artifact embed
    container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click()
    const artifactTab = await vi.waitFor(() => {
      const tab = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-tab-artifact"]')
      expect(tab).not.toBeNull()
      return tab!
    }, { timeout: 5000 })
    artifactTab.click()
    const artifactOption = await vi.waitFor(() => {
      const opt = container.querySelector<HTMLButtonElement>(`[data-testid="wiki-embed-option-artifact-${ARTIFACT_ID}"]`)
      expect(opt).not.toBeNull()
      return opt!
    }, { timeout: 5000 })
    artifactOption.click()
    await vi.waitFor(() => {
      expect(textarea.value).toBe(`See: ![[wiki:media-guide]]![[artifact:${ARTIFACT_ID}]]`)
    }, { timeout: 5000 })
  })

  it('uploads multiple images sequentially in order and supports canceling an in-flight upload', async () => {
    const sha1 = '1'.repeat(64)
    const sha2 = '2'.repeat(64)
    let uploadCallCount = 0
    const fetchMock = makeWikiMocks(init => {
      uploadCallCount += 1
      const sha = uploadCallCount === 1 ? sha1 : sha2
      return makeAttachmentResponse(init, sha, 100, 100)
    })
    globalThis.fetch = fetchMock
    const textarea = await enterWikiEditor()
    textarea.value = 'Gallery:\n'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    textarea.focus()
    textarea.setSelectionRange(9, 9)
    textarea.dispatchEvent(new Event('select', { bubbles: true }))
    await flushUi(2)

    const dropzone = container.querySelector<HTMLElement>('[data-testid="wiki-editor-dropzone"]')!
    const file1 = new File([PNG_BYTES], 'first.png', { type: 'image/png' })
    const file2 = new File([PNG_BYTES], 'second.png', { type: 'image/png' })
    const dropEvt = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(dropEvt, 'dataTransfer', { value: { types: ['Files'], files: [file1, file2], items: [] } })
    dropzone.dispatchEvent(dropEvt)
    await vi.waitFor(() => {
      expect(textarea.value).toBe(`Gallery:\n![first](/api/v1/attachments/att_${sha1})\n![second](/api/v1/attachments/att_${sha2})`)
    }, { timeout: 5000 })

    // Now test in-flight upload cancellation
    let aborted = false
    globalThis.fetch = makeWikiMocks((init) => new Promise<Response>((_resolve, reject) => {
      init?.signal?.addEventListener('abort', () => {
        aborted = true
        reject(new DOMException('Aborted', 'AbortError'))
      })
    }))

    const pendingFile = new File([PNG_BYTES], 'slow.png', { type: 'image/png' })
    const pendingDrop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(pendingDrop, 'dataTransfer', { value: { types: ['Files'], files: [pendingFile], items: [] } })
    dropzone.dispatchEvent(pendingDrop)

    const statusBar = await vi.waitFor(() => {
      const bar = container.querySelector('[data-testid="wiki-editor-upload-status"]')
      expect(bar).not.toBeNull()
      return bar!
    }, { timeout: 5000 })
    expect(statusBar.textContent).toContain('이미지 업로드 중… (1/1)')
    statusBar.querySelector<HTMLButtonElement>('button')!.click()
    await vi.waitFor(() => {
      expect(aborted).toBe(true)
      expect(container.querySelector('[data-testid="wiki-editor-upload-status"]')).toBeNull()
    }, { timeout: 5000 })
    expect(container.querySelector('[data-testid="wiki-editor-upload-error"]')).toBeNull()
  })

  it('blocks CAS save button and Cmd+S while an image upload is in flight', async () => {
    const fetchMock = makeWikiMocks((init) => new Promise<Response>((_resolve, reject) => {
      init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')))
    }))
    globalThis.fetch = fetchMock
    await enterWikiEditor()

    const dropzone = container.querySelector<HTMLElement>('[data-testid="wiki-editor-dropzone"]')!
    const slowFile = new File([PNG_BYTES], 'pending.png', { type: 'image/png' })
    const dropEvt = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(dropEvt, 'dataTransfer', { value: { types: ['Files'], files: [slowFile], items: [] } })
    dropzone.dispatchEvent(dropEvt)

    const saveBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.includes('업로드 완료 대기'),
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    expect(saveBtn.disabled).toBe(true)

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true, bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.textContent).toContain('이미지 업로드가 끝난 뒤 저장할 수 있습니다.')
    }, { timeout: 2000 })
    expect(fetchMock.mock.calls.some(([, init]) => init?.method === 'PUT')).toBe(false)
  })

  it('uses the filtered Connection first and finds other pages through picker search', async () => {
    globalThis.fetch = makeWikiMocks()
    render(
      html`<${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    // Filter sidebar to #core only (which hides media-guide from displayedPages)
    await chooseTag('core')

    const editBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.trim() === '편집',
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    await act(async () => {
      editBtn.click()
    })

    await act(async () => {
      editBtn.click()
    })
    const pickerTrigger = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
      expect(btn).not.toBeNull()
      return btn!
    }, { timeout: 5000 })
    await act(async () => pickerTrigger.click())
    await flushUi()

    expect(container.querySelector('[data-testid="wiki-embed-option-wiki-media-guide"]')).toBeNull()
    const search = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    await act(async () => {
      search.value = 'media-guide'
      search.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => {
      search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="wiki-embed-option-wiki-media-guide"]')).not.toBeNull()
    }, { timeout: 5000 })
  })
  it('shows a picker search failure and retries it without another index read', async () => {
    const base = makeWikiMocks()
    let indexReads = 0
    let failSearch = true
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      if (url.startsWith('/graphql') && /Wiki(?:TabIndex|TabLint|PageListPagination)Query/.test(url)) indexReads += 1
      if (failSearch && graphqlOperation(url, init) === 'WikiSearchQuery') {
        failSearch = false
        return jsonResponse({ error: 'internal', message: 'wiki search unavailable' }, 500)
      }
      return base(input, init)
    })
    globalThis.fetch = fetchMock
    render(
      html`<${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    await chooseTag('core')
    const editBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.trim() === '편집',
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    await act(async () => editBtn.click())
    await act(async () => container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')!.click())
    await flushUi()
    const search = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    await act(async () => {
      search.value = 'media-guide'
      search.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => {
      search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })

    const retry = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-wiki-error-retry"]')
      expect(btn).not.toBeNull()
      return btn!
    }, { timeout: 5000 })
    expect(indexReads).toBe(2)
    retry.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="wiki-embed-option-wiki-media-guide"]')).not.toBeNull()
    }, { timeout: 5000 })
    expect(indexReads).toBe(2)
    expect(container.querySelector('[data-testid="wiki-embed-picker-wiki-error"]')).toBeNull()
  })

  it('keeps picker search usable when a later index refresh fails', async () => {
    const base = makeWikiMocks()
    let failAllPages = false
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      if (failAllPages && String(input).startsWith('/graphql') && /Wiki(?:TabIndex|TabLint|PageListPagination)Query/.test(String(input))) {
        return jsonResponse({ error: 'internal', message: 'wiki index unavailable' }, 500)
      }
      return base(input, init)
    })
    globalThis.fetch = fetchMock
    render(
      html`<${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    await chooseTag('core')
    const editBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.trim() === '편집',
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    await act(async () => editBtn.click())
    await flushUi()

    failAllPages = true
    resourceCache.invalidateTopic('wiki')
    await chooseTag('')
    await flushUi()
    let pickerTrigger = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
    if (!pickerTrigger) {
      const reopen = [...container.querySelectorAll<HTMLButtonElement>('button')]
        .find((button) => button.textContent?.trim() === '편집' || button.textContent?.includes('새 페이지'))!
      await act(async () => reopen.click())
      pickerTrigger = await vi.waitFor(() => {
        const trigger = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
        expect(trigger).not.toBeNull()
        return trigger!
      }, { timeout: 5000 })
    }
    await act(async () => pickerTrigger!.click())
    await flushUi()

    const search = container.querySelector<HTMLInputElement>('[data-testid="wiki-embed-picker-search"]')!
    await act(async () => {
      search.value = 'media-guide'
      search.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await act(async () => {
      search.form!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="wiki-embed-option-wiki-media-guide"]')).not.toBeNull()
    }, { timeout: 5000 })
  })

  it('shows an initial index failure in WikiEmbedPicker and recovers through the shared retry', async () => {
    const base = makeWikiMocks()
    let allPagesReads = 0
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      if (String(input).startsWith('/graphql') && /Wiki(?:TabIndex|TabLint)Query/.test(String(input))) {
        allPagesReads += 1
        if (allPagesReads === 1) return jsonResponse({ error: 'not_found', message: 'no wiki index' }, 404)
      }
      return base(input, init)
    })
    globalThis.fetch = fetchMock
    render(
      html`<${WikiTab} subroute="wiki" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )

    const newBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.includes('새 페이지'),
      )
      expect(btn).toBeDefined()
      return btn!
    }, { timeout: 5000 })
    await vi.waitFor(() => expect(allPagesReads).toBe(1), { timeout: 5000 })
    await act(async () => newBtn.click())
    const pickerTrigger = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
      expect(btn).not.toBeNull()
      return btn!
    }, { timeout: 5000 })
    await act(async () => pickerTrigger.click())
    await flushUi()

    const retry = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-wiki-error-retry"]')
      expect(btn).not.toBeNull()
      return btn!
    }, { timeout: 5000 })
    await act(async () => retry.click())
    await flushUi()
    await vi.waitFor(() => expect(allPagesReads).toBe(2), { timeout: 5000 })
    if (!container.querySelector('[data-testid="wiki-embed-picker-popover"]')) {
      let recoveredTrigger = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
      if (!recoveredTrigger) {
        const createButton = [...container.querySelectorAll<HTMLButtonElement>('button')]
          .find((button) => button.textContent?.includes('새 페이지'))!
        await act(async () => createButton.click())
        recoveredTrigger = await vi.waitFor(() => {
          const trigger = container.querySelector<HTMLButtonElement>('[data-testid="wiki-embed-picker-trigger"]')
          expect(trigger).not.toBeNull()
          return trigger!
        }, { timeout: 5000 })
      }
      await act(async () => recoveredTrigger!.click())
      await flushUi()
    }
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="wiki-embed-option-wiki-media-guide"]')).not.toBeNull()
    }, { timeout: 5000 })
  })

  it('prevents browser navigation on file dragover/drop when upload dropzone is unavailable (preview mode), preserving unsaved edits with a polite notice', async () => {
    const fetchMock = makeWikiMocks()
    globalThis.fetch = fetchMock
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })

    const textarea = await enterWikiEditor()
    textarea.value = 'Unsaved edits must stay intact.'
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)

    container.querySelector<HTMLButtonElement>('[data-testid="wiki-editor-mode-preview"]')!.click()
    await flushUi(2)
    expect(container.querySelector('[data-testid="wiki-editor-dropzone"]')).toBeNull()
    const preview = container.querySelector<HTMLElement>('[data-testid="wiki-editor-live-preview"]')!
    expect(preview.textContent).toContain('Unsaved edits must stay intact.')

    const dragOverTransfer = { types: ['Files'], files: [], dropEffect: 'copy' }
    const dragOver = new Event('dragover', { bubbles: true, cancelable: true })
    Object.defineProperty(dragOver, 'dataTransfer', { value: dragOverTransfer })
    preview.dispatchEvent(dragOver)
    expect(dragOver.defaultPrevented).toBe(true)
    expect(dragOverTransfer.dropEffect).toBe('none')

    // Listens above the tree's root. React hears every event at the root itself,
    // so a listener on the root is not above the handler that stops the drop.
    const parentDropSpy = vi.fn()
    document.body.addEventListener('drop', parentDropSpy)
    onTestFinished(() => document.body.removeEventListener('drop', parentDropSpy))
    const textOver = new Event('dragover', { bubbles: true, cancelable: true })
    Object.defineProperty(textOver, 'dataTransfer', { value: { types: ['text/plain'] } })
    preview.dispatchEvent(textOver)
    expect(textOver.defaultPrevented).toBe(false)
    const textDrop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(textDrop, 'dataTransfer', { value: { types: ['text/plain'] } })
    preview.dispatchEvent(textDrop)
    expect(textDrop.defaultPrevented).toBe(false)
    expect(parentDropSpy).toHaveBeenCalledOnce()
    expect(container.querySelector('[data-testid="wiki-editor-upload-blocked-notice"]')).toBeNull()
    parentDropSpy.mockClear()

    const pngFile = new File([PNG_BYTES], 'dropped.png', { type: 'image/png' })
    const previewDrop = new Event('drop', { bubbles: true, cancelable: true })
    Object.defineProperty(previewDrop, 'dataTransfer', { value: { types: ['Files'], files: [pngFile], items: [] } })
    preview.dispatchEvent(previewDrop)
    await flushUi(4)

    expect(previewDrop.defaultPrevented).toBe(true)
    expect(parentDropSpy).not.toHaveBeenCalled()
    expect(preview.textContent).toContain('Unsaved edits must stay intact.')
    expect(fetchMock.mock.calls.some(([url]) => String(url) === '/api/v1/attachments')).toBe(false)

    const notice = container.querySelector('[data-testid="wiki-editor-upload-blocked-notice"]')
    expect(notice).not.toBeNull()
    expect(notice?.getAttribute('role')).toBe('status')
    expect(notice?.textContent ?? '').toContain('첨부 업로드')
    expect(notice?.textContent ?? '').not.toMatch(/SINGLE-USER ONLY|싱글유저|단일 사용자|호스트 운영자/i)
    expect(shellToasts.value.some((t) => t.message.includes('첨부 업로드'))).toBe(true)
  })
})
