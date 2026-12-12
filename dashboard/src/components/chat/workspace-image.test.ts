// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { currentSessionEpoch } from '../../core/auth'
import { clearWorkspaceMediaCache, getWorkspaceMediaCacheStats } from '../../lib/workspace-media-cache'
import { WorkspaceChatImage } from './workspace-image'

afterEach(() => {
  cleanup()
  clearWorkspaceMediaCache()
  vi.unstubAllGlobals()
})

it('retries a retained image in the same workspace after an HTTP 503', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/media/' + 'a'.repeat(64)
  const png = Uint8Array.from(atob(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
  ), byte => byte.charCodeAt(0))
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
  const image = () => new Response(new Uint8Array([137, 80, 78, 71]), { headers: { 'Content-Type': 'image/png' } })
  let first!: (response: Response) => void
  let retry!: (response: Response) => void
  const fetch = vi.fn<typeof globalThis.fetch>()
    .mockResolvedValueOnce(image())
    .mockImplementationOnce(() => new Promise(resolve => { first = resolve }))
    .mockImplementationOnce(() => new Promise(resolve => { retry = resolve }))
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
  await act(async () => { retry(image()) })
  await waitFor(() => expect(displayed()).not.toBe(thumb))
  expect(preview.getByTestId('lightbox-zoom-level').textContent?.trim()).toBe('150%')
  expect(fetch.mock.calls.map(([url]) => String(url))).toEqual([
    window.location.origin + path + '?max_px=640',
    window.location.origin + path,
    window.location.origin + path,
  ])
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(2)
  fireEvent.click(preview.getByRole('button', { name: '닫기' }))
  await waitFor(() => expect(document.activeElement).toBe(opener))
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(1)
  view.unmount()
  expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
})

it('reuses the shared LRU cache across remounts and releases leases on unmount', async () => {
  vi.stubGlobal('IntersectionObserver', undefined)
  const path = '/api/v1/media/' + 'b'.repeat(64)
  const png = Uint8Array.from(atob(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
  ), byte => byte.charCodeAt(0))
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
