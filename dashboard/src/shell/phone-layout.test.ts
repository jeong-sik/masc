import { afterEach, describe, expect, it } from 'vitest'
import { isMobileViewport, resetShellStateForTests, screenShortSide, viewportWidth } from './shell-state'

describe('phone layout', () => {
  afterEach(() => {
    resetShellStateForTests()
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
})
