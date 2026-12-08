// @vitest-environment happy-dom
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ShortId } from './short-id'

const OPAQUE = '8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9'

describe('ShortId', () => {
  let container: HTMLDivElement
  const realClipboard = navigator.clipboard

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    Object.defineProperty(globalThis.navigator, 'clipboard', { configurable: true, value: realClipboard })
    vi.restoreAllMocks()
  })

  it('reads short, keeps the whole value on hover, and names the button with the whole value', async () => {
    await act(async () => { render(h(ShortId, { value: OPAQUE, what: '구성원 ID' }), { container }) })
    const code = container.querySelector('code')!
    expect(code.textContent).toBe('8bde6559…')
    expect(code.getAttribute('title')).toBe(OPAQUE)
    expect(container.querySelector('button')!.getAttribute('aria-label')).toBe(`구성원 ID 복사: ${OPAQUE}`)
  })

  it('copies the whole value, not the short form, and says it was copied', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(globalThis.navigator, 'clipboard', { configurable: true, value: { writeText } })
    await act(async () => { render(h(ShortId, { value: OPAQUE, what: '구성원 ID' }), { container }) })
    const button = container.querySelector('button')!
    expect(button.textContent?.trim()).toBe('복사')
    await act(async () => { fireEvent.click(button) })
    expect(writeText).toHaveBeenCalledWith(OPAQUE)
    await waitFor(() => expect(button.textContent?.trim()).toBe('복사됨'))
  })

  it('says so when the browser refuses the copy, since the short form is all that is on screen', async () => {
    const writeText = vi.fn().mockRejectedValue(new Error('denied'))
    Object.defineProperty(globalThis.navigator, 'clipboard', { configurable: true, value: { writeText } })
    const doc = document as unknown as { execCommand?: () => boolean }
    const realExec = doc.execCommand
    doc.execCommand = () => false
    try {
      await act(async () => { render(h(ShortId, { value: OPAQUE, what: '구성원 ID' }), { container }) })
      const button = container.querySelector('button')!
      await act(async () => { fireEvent.click(button) })
      await waitFor(() => expect(button.textContent?.trim()).toBe('복사 안 됨'))
    } finally {
      if (realExec === undefined) delete doc.execCommand
      else doc.execCommand = realExec
    }
  })

  it('shows a name that is not opaque as it is', async () => {
    await act(async () => { render(h(ShortId, { value: 'u-admin-2', what: '구성원 ID' }), { container }) })
    expect(container.querySelector('code')!.textContent).toBe('u-admin-2')
  })
})
