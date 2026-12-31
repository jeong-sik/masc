// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { currentSessionEpoch } from '../../core/auth'
import { clearWorkspaceMediaCache, getWorkspaceMediaCacheStats } from '../../lib/workspace-media-cache'
import { WorkspaceChatImage } from './workspace-image'

const png = Uint8Array.from(atob(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
), byte => byte.charCodeAt(0))

afterEach(() => {
  cleanup()
  clearWorkspaceMediaCache()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('retries a retained image in the same workspace after an HTTP 503', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/media/' + 'a'.repeat(64)
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(new Response(null, { status: 503 }))
    .mockResolvedValueOnce(new Response(png, { headers: { 'Content-Type': 'image/png' } }))
  vi.stubGlobal('fetch', fetch)

  const view = render(html`<${WorkspaceChatImage}
    path=${path} caption="도구 출력" workspaceEpoch=${currentSessionEpoch()} />`)
  const retry = await view.findByRole('button', { name: '이미지 다시 시도' })
  expect(view.getByRole('status').textContent).toBe('이미지를 불러올 수 없습니다')
  expect(fetch).toHaveBeenCalledTimes(1)

  fireEvent.click(retry)

  const image = await view.findByRole('img', { name: '도구 출력' })
  expect(image.getAttribute('src')).toMatch(/^(blob:|data:image\/png;base64,)/)
  expect(fetch).toHaveBeenCalledTimes(2)
  expect(fetch.mock.calls.map(([url]) => String(url))).toEqual([
    window.location.origin + path,
    window.location.origin + path,
  ])

  // Clicking the loaded image opens the unified lightbox preview modal and Escape closes it.
  const trigger = view.getByRole('button', { name: '도구 출력 크게 보기' })
  fireEvent.click(trigger)
  // The lightbox is a tree of its own, drawn in the microtask after the click that opens it.
  await waitFor(() => expect(document.querySelector('[role="dialog"][aria-modal="true"]')).not.toBeNull())
  fireEvent.keyDown(document, { key: 'Escape' })
  expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeNull()
  await waitFor(() => expect(document.activeElement).toBe(trigger))
  expect(fireEvent.keyDown(trigger, { key: 'Enter', repeat: true })).toBe(false)
})

it('keeps the thumbnail after the original fails and retries only the original inside the viewer', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/attachments/att_' + 'c'.repeat(64)
  let sequence = 0
  vi.stubGlobal('URL', class extends URL {
    static override createObjectURL() { return `blob:preview-${++sequence}` }
    static override revokeObjectURL = vi.fn()
  })
  const image = () => new Response(png, { headers: { 'Content-Type': 'image/png' } })
  let first!: (response: Response) => void
  let retry!: (response: Response) => void
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(image())
    .mockImplementationOnce(() => new Promise(resolve => { first = resolve }))
    .mockImplementationOnce(() => new Promise(resolve => { retry = resolve }))
    .mockResolvedValueOnce(image())
  vi.stubGlobal('fetch', fetch)
  const view = render(html`<${WorkspaceChatImage}
    path=${path} caption="문서" workspaceEpoch=${currentSessionEpoch()} />`)
  const opener = await view.findByRole('button', { name: '문서 크게 보기' })
  fireEvent.click(opener)
  const dialog = await view.findByRole('dialog')
  const preview = within(dialog)
  const displayed = () => preview.getByRole('img').getAttribute('src')
  const thumb = displayed()
  expect(thumb).toBe(opener.querySelector('img')!.getAttribute('src'))
  expect(preview.getByRole('button', { name: /축소판.*1:1/ })).toBeTruthy()
  fireEvent.click(preview.getByRole('button', { name: '확대' }))
  await act(async () => { first(new Response(null, { status: 503 })) })
  expect(displayed()).toBe(thumb)
  const button = await preview.findByRole('button', { name: '원본 다시 불러오기' })
  button.focus()
  fireEvent.click(button)
  await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3))
  expect(dialog.contains(document.activeElement)).toBe(true)
  expect(preview.queryByRole('button', { name: '원본 다시 불러오기' })).toBeNull()
  // The next HTTP response succeeds, but the browser rejects its image data.
  await act(async () => { retry(new Response(png.slice(0, 4), { headers: { 'Content-Type': 'image/png' } })) })
  await waitFor(() => expect(displayed()).not.toBe(thumb))
  const corrupt = displayed()
  fireEvent.error(preview.getByRole('img'))
  const again = await preview.findByRole('button', { name: '원본 다시 불러오기' })
  expect(displayed()).toBe(thumb)
  expect(URL.revokeObjectURL).toHaveBeenCalledWith(corrupt)
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(1)
  fireEvent.click(again)
  await waitFor(() => expect(displayed()).not.toBe(thumb))
  expect(displayed()).not.toBe(corrupt)
  expect(preview.getByTestId('lightbox-zoom-level').textContent?.trim()).toBe('150%')
  expect(fetch.mock.calls.map(([url]) => String(url))).toEqual([
    window.location.origin + path + '?max_px=640',
    window.location.origin + path,
    window.location.origin + path,
    window.location.origin + path,
  ])
  expect(fetch.mock.calls.map(([, init]) => init?.cache)).toEqual([
    'default', 'default', 'default', 'reload',
  ])
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(2)
  fireEvent.click(preview.getByRole('button', { name: '닫기' }))
  await waitFor(() => expect(document.activeElement).toBe(opener))
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(1)
  view.unmount()
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
})

it('respects an explicit rendition URL and never replaces its size with the default', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/attachments/att_' + 'd'.repeat(64) + '?format=png&max_px=320#page'
  const fetch = vi.fn<typeof globalThis.fetch>(async () =>
    new Response(png, { headers: { 'Content-Type': 'image/png' } }))
  vi.stubGlobal('fetch', fetch)
  const view = render(html`<${WorkspaceChatImage}
    path=${path} caption="표지" workspaceEpoch=${currentSessionEpoch()} />`)
  fireEvent.click(await view.findByRole('button', { name: '표지 크게 보기' }))
  const dialog = within(await view.findByRole('dialog'))
  expect(dialog.getByRole('img').getAttribute('src')).toBe(view.container.querySelector('img')!.getAttribute('src'))
  expect(fetch.mock.calls.map(([url]) => String(url))).toEqual([window.location.origin + path])
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(1)
})

it('reuses the shared LRU cache across remounts and releases leases on unmount', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/media/' + 'b'.repeat(64)
  const fetch = vi.fn<typeof globalThis.fetch>(async () =>
    new Response(png, { headers: { 'Content-Type': 'image/png' } }),
  )
  vi.stubGlobal('fetch', fetch)

  const epoch = currentSessionEpoch()
  const first = render(html`<${WorkspaceChatImage} path=${path} caption="첫 렌더" workspaceEpoch=${epoch} />`)
  await first.findByRole('img', { name: '첫 렌더' })
  expect(fetch).toHaveBeenCalledTimes(1)
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(1)

  first.unmount()
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)

  // Remounting serves synchronously from the hot LRU cache with zero extra fetches.
  const second = render(html`<${WorkspaceChatImage} path=${path} caption="재마운트" workspaceEpoch=${epoch} />`)
  const img = second.getByRole('img', { name: '재마운트' })
  expect(img.getAttribute('src')).toMatch(/^(blob:|data:image\/png;base64,)/)
  expect(fetch).toHaveBeenCalledTimes(1)

  second.unmount()
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
})

it('finishes a lightbox download after unmount or path switch, and guards same-tick double-click', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const pathA = '/api/v1/attachments/att_' + '1'.repeat(64)
  const pathB = '/api/v1/attachments/att_' + '2'.repeat(64)
  const downloadCalls: Array<{ readonly signal: AbortSignal | null | undefined; readonly resolve: (res: Response) => void }> = []
  const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
    const url = String(input)
    if (url.includes('download=1')) {
      return new Promise<Response>((resolve) => {
        downloadCalls.push({ signal: init?.signal, resolve })
      })
    }
    return Promise.resolve(new Response(png, { headers: { 'Content-Type': 'image/png' } }))
  })
  vi.stubGlobal('fetch', fetchMock)

  const anchorClick = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
  const createObjectURL = vi.fn(() => 'blob:img-url')
  // Assigned, not subclassed: a finished download revokes its URL a second later,
  // after this test has put the global back, and jsdom's URL has no revokeObjectURL.
  vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL: vi.fn() }))

  const epoch = currentSessionEpoch()
  const view = render(html`<${WorkspaceChatImage} path=${pathA} caption="이미지 A" workspaceEpoch=${epoch} />`)
  fireEvent.click(await view.findByRole('button', { name: '이미지 A 크게 보기' }))
  const dialog = within(await view.findByRole('dialog'))
  fireEvent.click(dialog.getByRole('button', { name: '파일 정보와 작업' }))
  const downloadBtn = dialog.getByRole('button', { name: '다운로드' }) as HTMLButtonElement

  // Same-tick double-click must only issue one download request.
  act(() => {
    downloadBtn.click()
    downloadBtn.click()
  })
  await waitFor(() => expect(downloadCalls).toHaveLength(1))

  // Switching image path leaves Image A's download running; its failure must not show on Image B.
  view.rerender(html`<${WorkspaceChatImage} path=${pathB} caption="이미지 B" workspaceEpoch=${epoch} />`)
  expect(downloadCalls[0]!.signal?.aborted).toBe(false)

  await act(async () => {
    downloadCalls[0]!.resolve(new Response('download failed', { status: 500 }))
    await Promise.resolve()
  })
  expect(dialog.queryByRole('alert')).toBeNull()

  // Start Image B download, then unmount before settlement.
  fireEvent.click(dialog.getByRole('button', { name: '다운로드' }))
  await waitFor(() => expect(downloadCalls).toHaveLength(2))
  const objectUrlCountBeforeUnmount = createObjectURL.mock.calls.length

  view.unmount()
  expect(downloadCalls[1]!.signal?.aborted).toBe(false)
  expect(anchorClick).not.toHaveBeenCalled()

  downloadCalls[1]!.resolve(new Response(png, { status: 200, headers: { 'Content-Type': 'image/png' } }))
  await waitFor(() => expect(anchorClick).toHaveBeenCalledTimes(1))
  expect(createObjectURL.mock.calls.length).toBe(objectUrlCountBeforeUnmount + 1)
})
