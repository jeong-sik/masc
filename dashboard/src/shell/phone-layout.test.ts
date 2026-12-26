import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, render } from '@testing-library/react'
import { h } from '../lib/html'
import { navigate, resetRouterForTests } from '../routes/router'
import {
  keeperBarSlot,
  installViewportListener,
  isMobileViewport,
  isPhoneOnItsSide,
  resetShellStateForTests,
  screenShortSide,
  viewportHeight,
  viewportWidth,
} from './shell-state'
import { TopBar } from './top-bar'

const holdPhone = (width: number, height: number) => {
  viewportWidth.value = width
  viewportHeight.value = height
  screenShortSide.value = Math.min(width, height)
}

describe('phone layout', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    resetShellStateForTests()
    resetRouterForTests()
  })

  it('reads the new screen after the resize frame and releases both listeners on disposal', () => {
    const screen = Object.assign(new EventTarget(), { width: 390, height: 844 })
    vi.stubGlobal('screen', screen)
    vi.stubGlobal('innerWidth', 1670)
    vi.stubGlobal('innerHeight', 950)
    const frames = new Map<number, FrameRequestCallback>()
    const renderFrame = () => {
      const current = [...frames.values()]
      frames.clear()
      current.forEach(callback => callback(0))
    }
    vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => {
      const id = frames.size + 1
      frames.set(id, callback)
      return id
    })
    vi.stubGlobal('cancelAnimationFrame', (id: number) => frames.delete(id))
    const stop = installViewportListener()
    try {
      window.dispatchEvent(new Event('resize'))
      renderFrame()
      expect(isMobileViewport.value).toBe(true)
      Object.assign(screen, { width: 1670, height: 950 })
      renderFrame()
      expect(isMobileViewport.value).toBe(false)
      Object.assign(screen, { width: 844, height: 390 })
      screen.dispatchEvent(new Event('change'))
      expect(isPhoneOnItsSide.value).toBe(true)
      window.dispatchEvent(new Event('resize'))
      renderFrame()
    } finally { stop() }
    Object.assign(screen, { width: 1670, height: 950 })
    screen.dispatchEvent(new Event('change'))
    window.dispatchEvent(new Event('resize'))
    renderFrame()
    expect(screenShortSide.value).toBe(390)
  })

  it('takes a phone held on its side as a phone, up to a 500px short side', () => {
    viewportWidth.value = 926
    screenShortSide.value = 428
    expect(isMobileViewport.value).toBe(true)
    screenShortSide.value = 500
    expect(isMobileViewport.value).toBe(true)
    screenShortSide.value = 501
    expect(isMobileViewport.value).toBe(false)
  })

  it('keeps a large screen and a tablet on the desktop layout unless the window is narrow', () => {
    screenShortSide.value = 1080
    viewportWidth.value = 1440
    expect(isMobileViewport.value).toBe(false)

    screenShortSide.value = 744
    viewportWidth.value = 1133
    expect(isMobileViewport.value).toBe(false)

    viewportWidth.value = 600
    expect(isMobileViewport.value).toBe(true)
  })

  it('lets the width decide when the browser reports no screen size', () => {
    screenShortSide.value = null
    viewportWidth.value = 1440
    expect(isMobileViewport.value).toBe(false)
    viewportWidth.value = 428
    expect(isMobileViewport.value).toBe(true)
  })

  it('knows a phone on its side from one held upright and from a short desktop window', () => {
    holdPhone(926, 428)
    expect(isPhoneOnItsSide.value).toBe(true)
    holdPhone(428, 926)
    expect(isPhoneOnItsSide.value).toBe(false)

    screenShortSide.value = 1080
    viewportWidth.value = 1440
    viewportHeight.value = 400
    expect(isPhoneOnItsSide.value).toBe(false)
  })

  it('keeps an upright phone upright when its keyboard shortens the window', () => {
    viewportWidth.value = 360
    viewportHeight.value = 340
    screenShortSide.value = 360
    expect(isPhoneOnItsSide.value).toBe(false)
  })

  it('reads the window when the browser reports no screen size', () => {
    screenShortSide.value = null
    viewportWidth.value = 400
    viewportHeight.value = 450
    expect(isPhoneOnItsSide.value).toBe(false)
    viewportWidth.value = 600
    viewportHeight.value = 400
    expect(isPhoneOnItsSide.value).toBe(true)
  })

  it('puts the sub-tabs in the top bar on its side, below it upright and inside one Keeper', async () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    holdPhone(926, 428)
    navigate('/work/tasks')
    await act(async () => { render(h(TopBar, {}), { container }) })
    const inBar = () => container.querySelector('.ap-topbar [data-testid="mobile-subtabs"]')
    const tabs = () => container.querySelector('[data-testid="mobile-subtabs"]')
    expect(inBar()).not.toBeNull()

    await act(async () => { holdPhone(428, 926) })
    expect(inBar()).toBeNull()
    expect(tabs()).not.toBeNull()

    await act(async () => {
      holdPhone(926, 428)
      navigate('/keepers/worker/chat')
    })
    expect(inBar()).toBeNull()
    expect(container.querySelector('[data-keeper-detail-nav]')).not.toBeNull()
    // One Keeper's bar holds a place after the name for its header, only on its side.
    const slot = container.querySelector('[data-keeper-detail-nav] > .ap-mobile-title + .ap-mobile-title-tail')
    expect(slot).not.toBeNull()
    expect(keeperBarSlot.value).toBe(slot)
    await act(async () => { holdPhone(428, 926) })
    expect(container.querySelector('.ap-mobile-title-tail')).toBeNull()
    expect(keeperBarSlot.value).toBeNull()
    container.remove()
  })
})
