import { afterEach, describe, expect, it } from 'vitest'
import { act, render } from '@testing-library/react'
import { h } from '../lib/html'
import { navigate, resetRouterForTests } from '../routes/router'
import {
  keeperBarSlot,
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
    resetShellStateForTests()
    resetRouterForTests()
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
