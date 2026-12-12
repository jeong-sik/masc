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
        onClose=${onClose}
      />
    `)
    await lightboxDrawn()
    const video = document.querySelector('[data-testid="lightbox-video"]') as HTMLVideoElement
    expect(video).not.toBeNull()
    expect(video.getAttribute('src')).toBe('blob:demo-video')
    expect(video.getAttribute('poster')).toBe('blob:demo-poster')
  })
})
