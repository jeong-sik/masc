// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { clearWorkspaceMediaCache, getWorkspaceMediaCacheStats } from '../../lib/workspace-media-cache'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import { connectorResult } from './connector-results'
import type { KeeperToolCallEntry } from './types'

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
const block = { type: 'image', mimeType: 'image/png', data: png }
function attachment(char: string, filename: string) {
  const id = 'att_' + char.repeat(64)
  return { id, attachment_id: id, sha256: id.slice(4), url: '/api/v1/attachments/' + id, filename, mime_type: 'image/png', bytes: 68 }
}
const first = attachment('a', 'First.png')
const second = attachment('b', 'Second.png')

function inspect(tool: string, output: unknown) {
  const entry: KeeperToolCallEntry = {
    keeper: 'studio', ts: 1, record_kind: 'tool_call', tool, duration_ms: 20,
    wire_outcome: 'ok', disposition: 'completed', input: {}, output,
  }
  return render(html`<${KeeperToolCallInspector} keeperName="studio" ownership=${{ kind: 'operator' }} entry=${entry} />`)
}

describe('Keeper media results', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
    vi.stubGlobal('IntersectionObserver', undefined)
  })
  afterEach(() => {
    cleanup()
    clearWorkspaceMediaCache()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
  })

  it('opens the selected image and navigates, rotates and resets without fetching an external asset', async () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = inspect('playwright_browser_take_screenshot', {
      content: [{ ...block, name: 'Home' }, { ...block, name: 'Details', annotations: { audience: ['user'] } }],
    })
    const opener = view.getByRole('button', { name: 'Details 크게 보기' })
    fireEvent.click(opener)
    const dialog = within(await view.findByRole('dialog'))
    expect(dialog.getByRole('img', { name: 'Details' }).getAttribute('src')).toBe('data:image/png;base64,' + png)
    fireEvent.keyDown(window, { key: 'r' })
    fireEvent.keyDown(window, { key: '+' })
    expect(dialog.getByText('90°')).toBeTruthy()
    expect(dialog.getByText('150%')).toBeTruthy()
    fireEvent.click(dialog.getByRole('button', { name: '이전 이미지' }))
    expect(await dialog.findByRole('img', { name: 'Home' })).toBeTruthy()
    expect(dialog.getByText('0°')).toBeTruthy()
    expect(dialog.getByText('맞춤')).toBeTruthy()
    fireEvent.keyDown(document, { key: 'Escape' })
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    expect(document.activeElement).toBe(opener)
    expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
    expect(fetch).not.toHaveBeenCalled()
  })

  it('presents Drive downloads as raster bytes without treating the file id as a local handle', () => {
    const view = inspect('googledrive_download_file_content', { id: 'file', mimeType: 'image/png', title: 'Design', content: png })
    expect(view.getByRole('img', { name: 'Design' }).getAttribute('src')).toBe('data:image/png;base64,' + png)
  })

  it('deduplicates authenticated attachments, changes images and removes the lightbox on workspace rotation', async () => {
    const bytes = Uint8Array.from(atob(png), byte => byte.charCodeAt(0))
    const fetch = vi.fn<typeof globalThis.fetch>(async () => new Response(bytes, { headers: { 'Content-Type': 'image/png' } }))
    vi.stubGlobal('fetch', fetch)
    const view = inspect('keeper_generate_image', { ok: true, count: 3, attachments: [first, first, second] })
    const gallery = within(view.getByTestId('attachment-gallery'))
    fireEvent.click(await gallery.findByRole('button', { name: 'First.png 크게 보기' }))
    const dialog = await view.findByRole('dialog')
    expect(within(dialog).getByText('1 / 2')).toBeTruthy()
    fireEvent.keyDown(window, { key: 'ArrowRight' })
    await waitFor(() => expect(within(view.getByRole('dialog')).getByText('Second.png')).toBeTruthy())
    expect(fetch.mock.calls.every(([url]) => [first, second].some(att => String(url).startsWith(window.location.origin + att.url)))).toBe(true)
    sessionEpoch.value++
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    view.unmount()
    expect(getWorkspaceMediaCacheStats().activeLeases).toBe(0)
  })

  it('binds browser captures to attachment_url and keeps score, MIDI and audio outputs', () => {
    const result = (tool: string, output: unknown) => connectorResult(tool, JSON.stringify(output))
    const shot = { attachment_id: first.id, attachment_url: first.url, media_type: first.mime_type, artifact: first.sha256,
      url: 'https://page.example.org', title: 'Page', bytes: first.bytes }
    expect(result('BrowserRead', shot)).toMatchObject({ kind: 'attachments', attachments: [{ url: first.url }] })
    expect(result('keeper_image_read', first)).toMatchObject({ kind: 'attachments' })
    const files = [{ ...first, output: 'score' }, { ...second, output: 'midi', mime_type: 'audio/midi' },
      { ...attachment('c', 'clip.wav'), output: 'audio', mime_type: 'audio/wav' }]
    expect(result('keeper_music_render', { files })).toMatchObject({ attachments: [
      { filename: 'score.png' }, { filename: 'score.mid' }, { filename: 'score.wav' },
    ] })
  })

  it('refuses forged or mismatched attachment references, unsafe MIME, hidden blocks and partial projections', () => {
    for (const [tool, output] of [
      ['keeper_image_read', { ...first, url: second.url }],
      ['keeper_image_read', { ...first, sha256: second.sha256 }],
      ['keeper_generate_image', { partial: true, count: 1, attachments: [first] }],
      ['keeper_generate_image', { count: 1, attachments: [{ ...first, url: 'https://example.org/media' }] }],
      ['BrowserRead', { ...first, url: 'https://example.org' }],
      ['playwright_browser_take_screenshot', { attachments: [first] }],
      ['figma_get_screenshot', { content: [{ ...block, mimeType: 'image/svg+xml' }] }],
      ['figma_get_screenshot', { content: [{ ...block, mimeType: 'image/webp' }] }],
      ['adb_screencap', { content: [{ ...block, data: '//not-a-png' }] }],
      ['ego-lite_screenshot', { content: [{ ...block, annotations: { audience: ['assistant'] } }] }],
      ['ego-lite_screenshot', { content: [block, { ...block, annotations: { audience: 'user' } }] }],
      ['googledrive_download_file_content', { id: first.id, mimeType: first.mime_type, content: first.url }],
    ] as const) expect(connectorResult(tool, JSON.stringify(output))).toBeNull()
  })
})
