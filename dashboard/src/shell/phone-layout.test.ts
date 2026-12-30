import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, render } from '@testing-library/react'
import { h } from '../lib/html'
import { navigate, resetRouterForTests } from '../routes/router'
import {
  keeperBarSlot,
  installViewportListener,
  isMobileViewport,
  isPhoneOnItsSide,
  railExpanded,
  railPreferredExpanded,
  resetShellStateForTests,
  screenShortSide,
  toggleRail,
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

  it('normalizes physical-pixel Android WebView screens in landscape without misclassifying HiDPI desktops or tablet split view', () => {
    const coarseMatchMedia = (query: string) => ({ matches: query === '(pointer: coarse)' })
    const fineMatchMedia = () => ({ matches: false })

    vi.stubGlobal('screen', { width: 1080, height: 2400 })
    vi.stubGlobal('devicePixelRatio', 3)
    vi.stubGlobal('innerWidth', 800)
    vi.stubGlobal('innerHeight', 360)
    vi.stubGlobal('matchMedia', coarseMatchMedia)

    const stopAndroid = installViewportListener()
    try {
      expect(screenShortSide.value).toBe(360)
      expect(isMobileViewport.value).toBe(true)
      expect(isPhoneOnItsSide.value).toBe(true)

      vi.stubGlobal('screen', { width: 1440, height: 3120 })
      vi.stubGlobal('devicePixelRatio', 3.5)
      vi.stubGlobal('innerWidth', 891)
      vi.stubGlobal('innerHeight', 411)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBeCloseTo(1440 / 3.5, 5)
      expect(isMobileViewport.value).toBe(true)
      expect(isPhoneOnItsSide.value).toBe(true)

      vi.stubGlobal('screen', { width: 720, height: 1600 })
      vi.stubGlobal('devicePixelRatio', 2)
      vi.stubGlobal('innerWidth', 800)
      vi.stubGlobal('innerHeight', 360)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBe(360)
      expect(isMobileViewport.value).toBe(true)
      expect(isPhoneOnItsSide.value).toBe(true)
    } finally { stopAndroid() }

    // MacBook Pro 14" at 125% browser zoom (dpr=2.5, fine pointer, 900x600 window).
    vi.stubGlobal('screen', { width: 1512, height: 982 })
    vi.stubGlobal('devicePixelRatio', 2.5)
    vi.stubGlobal('innerWidth', 900)
    vi.stubGlobal('innerHeight', 600)
    vi.stubGlobal('matchMedia', fineMatchMedia)

    const stopDesktop = installViewportListener()
    try {
      expect(screenShortSide.value).toBe(982)
      expect(isMobileViewport.value).toBe(false)
      expect(isPhoneOnItsSide.value).toBe(false)

      // Windows 4K laptop at 250% scaling (dpr=2.5, fine pointer, 900x550 window).
      vi.stubGlobal('screen', { width: 1536, height: 864 })
      vi.stubGlobal('devicePixelRatio', 2.5)
      vi.stubGlobal('innerWidth', 900)
      vi.stubGlobal('innerHeight', 550)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBe(864)
      expect(isMobileViewport.value).toBe(false)
      expect(isPhoneOnItsSide.value).toBe(false)

      // MacBook Pro 14" at 100% zoom with a narrow portrait window (550x590): stays upright mobile, never sideways.
      vi.stubGlobal('screen', { width: 1512, height: 982 })
      vi.stubGlobal('devicePixelRatio', 2)
      vi.stubGlobal('innerWidth', 550)
      vi.stubGlobal('innerHeight', 590)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBe(982)
      expect(isMobileViewport.value).toBe(true)
      expect(isPhoneOnItsSide.value).toBe(false)

      // Coarse-pointer iPad Split View (820x1180 @ 2x, 430x768) and Surface Pro (1440x960 @ 2x, 800x600).
      vi.stubGlobal('matchMedia', coarseMatchMedia)
      vi.stubGlobal('screen', { width: 820, height: 1180 })
      vi.stubGlobal('devicePixelRatio', 2)
      vi.stubGlobal('innerWidth', 430)
      vi.stubGlobal('innerHeight', 768)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBe(820)
      expect(isMobileViewport.value).toBe(true)
      expect(isPhoneOnItsSide.value).toBe(false)

      vi.stubGlobal('screen', { width: 1440, height: 960 })
      vi.stubGlobal('devicePixelRatio', 2)
      vi.stubGlobal('innerWidth', 800)
      vi.stubGlobal('innerHeight', 600)
      window.dispatchEvent(new Event('resize'))
      expect(screenShortSide.value).toBe(960)
      expect(isMobileViewport.value).toBe(false)
      expect(isPhoneOnItsSide.value).toBe(false)
    } finally { stopDesktop() }
  })

  it('ignores iOS WebKit pinch-zoom resizes while tracking real orientationchange/resize and releasing listeners on disposal', () => {
    const visualViewport = Object.assign(new EventTarget(), { scale: 1 })
    vi.stubGlobal('screen', { width: 820, height: 1180 })
    vi.stubGlobal('devicePixelRatio', 2)
    vi.stubGlobal('visualViewport', visualViewport)
    vi.stubGlobal('innerWidth', 820)
    vi.stubGlobal('innerHeight', 1180)

    // Pinch-zoom on iPad portrait (820px -> 410px at scale=2) must NOT flip to mobile shell.
    const stopTablet = installViewportListener()
    try {
      expect(isMobileViewport.value).toBe(false)
      visualViewport.scale = 2
      vi.stubGlobal('innerWidth', 410)
      vi.stubGlobal('innerHeight', 590)
      visualViewport.dispatchEvent(new Event('resize'))
      window.dispatchEvent(new Event('resize'))
      expect(viewportWidth.value).toBe(820)
      expect(isMobileViewport.value).toBe(false)
    } finally { stopTablet() }

    // Pinch-zoom on iPhone landscape (844px -> 384px at scale=2.2) must NOT flip isPhoneOnItsSide off.
    visualViewport.scale = 1
    vi.stubGlobal('screen', { width: 390, height: 844 })
    vi.stubGlobal('devicePixelRatio', 1)
    vi.stubGlobal('innerWidth', 390)
    vi.stubGlobal('innerHeight', 844)

    const stopPhone = installViewportListener()
    try {
      vi.stubGlobal('innerWidth', 844)
      vi.stubGlobal('innerHeight', 390)
      window.dispatchEvent(new Event('orientationchange'))
      expect(viewportWidth.value).toBe(844)
      expect(viewportHeight.value).toBe(390)
      expect(isPhoneOnItsSide.value).toBe(true)

      visualViewport.scale = 2.2
      vi.stubGlobal('innerWidth', 384)
      vi.stubGlobal('innerHeight', 177)
      visualViewport.dispatchEvent(new Event('resize'))
      window.dispatchEvent(new Event('resize'))
      expect(viewportWidth.value).toBe(844)
      expect(isPhoneOnItsSide.value).toBe(true)

      // Real rotation back to upright at scale=1 updates cleanly.
      visualViewport.scale = 1
      vi.stubGlobal('innerWidth', 390)
      vi.stubGlobal('innerHeight', 844)
      window.dispatchEvent(new Event('orientationchange'))
      expect(viewportWidth.value).toBe(390)
      expect(viewportHeight.value).toBe(844)
      expect(isPhoneOnItsSide.value).toBe(false)
    } finally { stopPhone() }

    vi.stubGlobal('innerWidth', 844)
    vi.stubGlobal('innerHeight', 390)
    window.dispatchEvent(new Event('orientationchange'))
    window.dispatchEvent(new Event('resize'))
    expect(viewportWidth.value).toBe(390)
    expect(viewportHeight.value).toBe(844)
  })

  it('auto-collapses the rail below 1024px on tablets until explicitly toggled, without overwriting desktop preference', () => {
    vi.stubGlobal('screen', { width: 768, height: 1024 })
    vi.stubGlobal('devicePixelRatio', 1)
    vi.stubGlobal('innerWidth', 768)
    vi.stubGlobal('innerHeight', 1024)
    railPreferredExpanded.value = true

    const stop = installViewportListener()
    try {
      expect(isMobileViewport.value).toBe(false)
      expect(railExpanded.value).toBe(false)

      // Explicit toggle in narrow tablet viewport expands rail without clearing desktop preference.
      toggleRail()
      expect(railExpanded.value).toBe(true)
      expect(railPreferredExpanded.value).toBe(true)

      // Widening back to desktop clears the temporary narrow override and respects desktop preference.
      vi.stubGlobal('innerWidth', 1280)
      vi.stubGlobal('innerHeight', 900)
      window.dispatchEvent(new Event('resize'))
      expect(railExpanded.value).toBe(true)

      // Shrinking back to tablet auto-collapses again.
      vi.stubGlobal('innerWidth', 768)
      vi.stubGlobal('innerHeight', 1024)
      window.dispatchEvent(new Event('resize'))
      expect(railExpanded.value).toBe(false)
    } finally { stop() }
  })

  it('scrolls the active sub-tab into view inside portrait .ap-mobile-subtabs', async () => {
    const container = document.createElement('div')
    document.body.appendChild(container)
    holdPhone(360, 780)
    navigate('/knowledge/board')

    const rectSpy = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.matches('[data-testid="mobile-subtabs"]')) {
        return { left: 0, right: 360, top: 50, bottom: 103, width: 360, height: 53, x: 0, y: 50, toJSON: () => ({}) } as DOMRect
      }
      if (this.matches('a[data-subtab="wiki"]')) {
        return { left: 320, right: 420, top: 54, bottom: 98, width: 100, height: 44, x: 320, y: 54, toJSON: () => ({}) } as DOMRect
      }
      if (this.matches('a[data-subtab="board"]')) {
        return { left: -40, right: 30, top: 54, bottom: 98, width: 70, height: 44, x: -40, y: 54, toJSON: () => ({}) } as DOMRect
      }
      return { left: 0, right: 0, top: 0, bottom: 0, width: 0, height: 0, x: 0, y: 0, toJSON: () => ({}) } as DOMRect
    })

    try {
      await act(async () => { render(h(TopBar, {}), { container }) })
      const nav = container.querySelector<HTMLElement>('[data-testid="mobile-subtabs"]')!
      expect(nav).not.toBeNull()
      expect(container.querySelector('.ap-topbar [data-testid="mobile-subtabs"]')).toBeNull()

      nav.scrollLeft = 0
      await act(async () => { navigate('/knowledge/wiki') })
      expect(nav.scrollLeft).toBe(60)

      await act(async () => { navigate('/knowledge/board') })
      expect(nav.scrollLeft).toBe(20)
    } finally {
      rectSpy.mockRestore()
      container.remove()
    }
  })
})
