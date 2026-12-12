// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { viewportWidth } from '../../shell/shell-state'
import { MediaLightbox, stepLightboxZoom } from './media-lightbox'

afterEach(() => {
  cleanup()
  viewportWidth.value = 1280
})

/** The lightbox is a tree of its own, drawn in the microtask after the render that asked for it. */
const lightboxDrawn = (): Promise<void> => act(async () => {})

describe('MediaLightbox', () => {
  it('steps zoom deterministically across bounds', () => {
    expect(stepLightboxZoom({ kind: 'fit' }, 'in')).toEqual({ kind: 'percent', value: 150 })
    expect(stepLightboxZoom({ kind: 'fit' }, 'out')).toEqual({ kind: 'percent', value: 75 })
    expect(stepLightboxZoom({ kind: 'percent', value: 400 }, 'in')).toEqual({ kind: 'percent', value: 400 })
    expect(stepLightboxZoom({ kind: 'percent', value: 50 }, 'out')).toEqual({ kind: 'percent', value: 50 })
  })

  it('keeps file actions reachable and closes details before the viewer', async () => {
    const onClose = vi.fn()
    const copy = vi.fn()
    const view = render(html`
      <${MediaLightbox} title="room.png" onClose=${onClose}
        content=${{ kind: 'image', src: 'blob:room', alt: 'Room' }}
        footer=${html`<span>image/png</span>`}
        actions=${html`<button type="button" onClick=${copy}>Copy</button>`} />
    `)
    await lightboxDrawn()
    const close = view.getByRole('button', { name: '닫기' })
    const toggle = view.getByRole('button', { name: '파일 정보와 작업' })
    expect(document.activeElement).toBe(close)
    expect(fireEvent.keyDown(close, { key: 'Enter', repeat: true })).toBe(false)
    expect(view.queryByRole('button', { name: 'Copy' })).toBeNull()
    fireEvent.click(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    const action = view.getByRole('button', { name: 'Copy' })
    expect(document.getElementById(toggle.getAttribute('aria-controls')!)?.contains(action)).toBe(true)
    action.focus()
    fireEvent.click(action)
    expect(copy).toHaveBeenCalledTimes(1)
    fireEvent.keyDown(action, { key: 'Escape', isComposing: true })
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    fireEvent.keyDown(action, { key: 'Escape' })
    expect(document.activeElement).toBe(toggle)
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('button', { name: 'Copy' })).toBeNull()
    fireEvent.keyDown(toggle, { key: 'Escape', repeat: true })
    expect(onClose).not.toHaveBeenCalled()
    fireEvent.keyDown(toggle, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('retains keyboard access when a failed image removes the zoom controls', async () => {
    const view = render(html`
      <${MediaLightbox} title="Map" onClose=${vi.fn()}
        content=${{ kind: 'image', src: 'blob:map', alt: 'Map' }} />
    `)
    await lightboxDrawn()
    view.getByRole('button', { name: '확대' }).focus()
    fireEvent.error(view.getByRole('img'))
    expect(view.queryByRole('button', { name: '확대' })).toBeNull()
    expect(document.activeElement).toBe(view.getByRole('button', { name: '닫기' }))
    expect(view.getByRole('alert')).toBeTruthy()
  })

  it('supports zoom controls, keyboard +/-/0 shortcuts, and interactive image hotspots', async () => {
    const onClose = vi.fn()
    viewportWidth.value = 390
    render(html`
      <${MediaLightbox}
        title="architecture.png"
        subtitle="image/png · 1920×1080"
        content=${{
          kind: 'image',
          src: 'data:image/png;base64,iVBORw0KGgo=',
          alt: 'Architecture diagram',
          hotspots: [
            { id: 'hp-1', xPercent: 25, yPercent: 40, label: 'Gateway', detail: 'Handles auth and SSE fanout' },
            { id: 'hp-2', xPercent: 75, yPercent: 60, label: 'Worker' },
          ],
        }}
        onClose=${onClose}
      />
    `)
    await lightboxDrawn()

    const dialog = document.querySelector('[role="dialog"][aria-modal="true"]') as HTMLElement
    expect(dialog).not.toBeNull()
    expect(dialog.querySelector('[data-testid="lightbox-zoom-level"]')?.textContent?.trim()).toBe('맞춤')

    // Mobile viewport flag propagates onto document.body portal host
    const portal = document.querySelector('.masc-media-lightbox-portal') as HTMLElement
    expect(portal).not.toBeNull()
    expect(portal.getAttribute('data-mobile')).toBe('true')

    // Stage scales layout dimensions instead of CSS transform so hotspots stay aligned
    const img = dialog.querySelector('img') as HTMLImageElement
    Object.defineProperty(img, 'naturalWidth', { value: 400, configurable: true })
    Object.defineProperty(img, 'naturalHeight', { value: 200, configurable: true })
    fireEvent.load(img)

    fireEvent.click(dialog.querySelector('[data-testid="lightbox-zoom-in"]')!)
    expect(dialog.querySelector('[data-testid="lightbox-zoom-level"]')?.textContent?.trim()).toBe('150%')
    await waitFor(() => {
      const stage = dialog.querySelector('[data-testid="lightbox-stage"]') as HTMLElement
      expect(stage.getAttribute('style')).toContain('width: 600px')
    })
    expect(img.getAttribute('style')).toBeNull()

    fireEvent.keyDown(window, { key: '+' })
    expect(dialog.querySelector('[data-testid="lightbox-zoom-level"]')?.textContent?.trim()).toBe('200%')

    fireEvent.keyDown(window, { key: '-' })
    expect(dialog.querySelector('[data-testid="lightbox-zoom-level"]')?.textContent?.trim()).toBe('150%')

    fireEvent.keyDown(window, { key: '0' })
    expect(dialog.querySelector('[data-testid="lightbox-zoom-level"]')?.textContent?.trim()).toBe('맞춤')

    // Toggle hotspot pin to reveal its detail card
    const pin = dialog.querySelector('[data-testid="lightbox-hotspot-hp-1"]') as HTMLButtonElement
    expect(pin).not.toBeNull()
    expect(dialog.querySelector('[data-testid="lightbox-hotspot-detail"]')).toBeNull()
    fireEvent.click(pin)
    const detail = dialog.querySelector('[data-testid="lightbox-hotspot-detail"]')
    expect(detail?.textContent).toContain('Gateway')
    expect(detail?.textContent).toContain('Handles auth and SSE fanout')

    fireEvent.keyDown(document, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('turns the stage and pin together, paginates by keyboard, and resets without changing the image', async () => {
    const select = vi.fn()
    const view = render(html`
      <${MediaLightbox} title="Diagram" onClose=${vi.fn()} gallery=${{ index: 0, count: 2, select }}
        content=${{ kind: 'image', src: 'blob:diagram', alt: 'First', hotspots: [
          { id: 'one', xPercent: 10, yPercent: 25, label: 'Room' },
        ] }} />
    `)
    await lightboxDrawn()
    const image = view.getByRole('img', { name: 'First' })
    Object.defineProperty(image, 'naturalWidth', { value: 400 })
    Object.defineProperty(image, 'naturalHeight', { value: 200 })
    fireEvent.load(image)
    fireEvent.click(view.getByRole('button', { name: '확대' }))
    fireEvent.click(view.getByRole('button', { name: '오른쪽으로 90도 회전' }))
    const viewport = view.getByRole('region', { name: '확대 이미지' })
    Object.defineProperty(viewport, 'scrollWidth', { value: 300 })
    Object.defineProperty(viewport, 'clientWidth', { value: 200 })
    viewport.focus()
    expect(document.activeElement).toBe(viewport)
    fireEvent.keyDown(viewport, { key: 'ArrowRight', isComposing: true })
    expect(viewport.scrollLeft).toBe(0)
    expect(fireEvent.keyDown(viewport, { key: 'ArrowRight' })).toBe(false)
    expect(viewport.scrollLeft).toBeGreaterThan(0)
    expect(select).not.toHaveBeenCalled()
    expect(view.getByTestId('lightbox-stage').style.width).toBe('300px')
    expect(view.getByRole('button', { name: 'Room' }).style.left).toBe('75%')
    expect(view.getByRole('button', { name: 'Room' }).style.top).toBe('10%')
    fireEvent.keyDown(window, { key: 'R', shiftKey: true })
    expect(view.getByTestId('lightbox-stage').style.width).toBe('600px')
    fireEvent.keyDown(window, { key: 'r' })
    fireEvent.keyDown(window, { key: '0' })
    expect(view.getByRole('button', { name: 'Room' }).style.left).toBe('10%')
    expect(image.getAttribute('src')).toBe('blob:diagram')
    const previous = view.getByRole('button', { name: '이전 이미지' })
    previous.focus()
    fireEvent.click(previous)
    expect(previous).toBe(document.activeElement)
    fireEvent.keyDown(previous, { key: 'ArrowLeft' })
    expect(select).not.toHaveBeenCalled()
    fireEvent.keyDown(window, { key: 'ArrowRight' })
    expect(select).toHaveBeenCalledWith(1)
  })

  it('preserves interaction through a full-size upgrade and leaves shortcuts to other dialogs and IME', async () => {
    const select = vi.fn()
    const show = (src: string, imageKey: string) => html`
      <input aria-label="검색" />
      <${MediaLightbox} title="Map" onClose=${vi.fn()} gallery=${{ index: 0, count: 2, select }}
        content=${{ kind: 'image', src, alt: 'Map', imageKey }} />
    `
    const view = render(show('blob:thumb', 'file'))
    await lightboxDrawn()
    const input = view.getByRole('textbox')
    expect(fireEvent.keyDown(input, { key: 'r' })).toBe(true)
    fireEvent.keyDown(input, { key: 'ArrowRight' })
    fireEvent.keyDown(window, { key: 'ArrowRight', isComposing: true })
    expect(select).not.toHaveBeenCalled()
    const button = view.getByRole('button', { name: '확대' })
    fireEvent.keyDown(button, { key: 'r' })
    fireEvent.click(button)
    view.rerender(show('blob:full', 'file'))
    await lightboxDrawn()
    expect(view.getByText('90°')).toBeTruthy()
    expect(view.getByText('150%')).toBeTruthy()
    view.rerender(show('blob:other', 'file2'))
    await lightboxDrawn()
    expect(view.getByText('0°')).toBeTruthy()
    expect(view.getByText('맞춤')).toBeTruthy()
  })

  it('renders loading, error, and video content modes cleanly', async () => {
    const onClose = vi.fn()
    const loadingView = render(html`
      <${MediaLightbox}
        title="clip.mp4"
        content=${{ kind: 'loading' }}
        onClose=${onClose}
      />
    `)
    await lightboxDrawn()
    expect(document.querySelector('[data-testid="lightbox-loading"]')).not.toBeNull()
    expect(document.querySelector('[data-testid="lightbox-zoom-in"]')).toBeNull()
    loadingView.unmount()

    const errorView = render(html`
      <${MediaLightbox}
        title="clip.mp4"
        content=${{ kind: 'error', message: 'HTTP 404' }}
        onClose=${onClose}
      />
    `)
    await lightboxDrawn()
    expect(document.querySelector('[data-testid="lightbox-error"]')?.textContent).toBe('HTTP 404')
    errorView.unmount()

    render(html`
      <${MediaLightbox}
        title="clip.mp4"
        content=${{ kind: 'video', src: 'blob:demo-video', poster: 'blob:demo-poster' }}
        actions=${html`<button type="button">Download</button>`}
        onClose=${onClose}
      />
    `)
    await lightboxDrawn()
    const video = document.querySelector('[data-testid="lightbox-video"]') as HTMLVideoElement
    expect(video).not.toBeNull()
    expect(video.getAttribute('src')).toBe('blob:demo-video')
    expect(video.getAttribute('poster')).toBe('blob:demo-poster')
    const close = document.querySelector<HTMLButtonElement>('.media-lightbox-close')!
    // Native video controls must be reachable from both sides of the Tab loop.
    expect(fireEvent.keyDown(close, { key: 'Tab' })).toBe(true)
    video.focus()
    expect(document.activeElement).toBe(video)
    expect(fireEvent.keyDown(video, { key: 'Tab' })).toBe(true)
    expect(fireEvent.keyDown(video, { key: 'Tab', shiftKey: true })).toBe(true)
  })
})
