import { afterEach, describe, expect, it } from 'vitest'
import { isMobileViewport, resetShellStateForTests, screenShortSide, viewportWidth } from './shell-state'

describe('phone layout', () => {
  afterEach(() => {
    resetShellStateForTests()
  })

  it('takes a phone held on its side as a phone', () => {
    screenShortSide.value = 428
    viewportWidth.value = 926
    expect(isMobileViewport.value).toBe(true)
  })

  it('keeps a large screen and a tablet on the desktop layout', () => {
    screenShortSide.value = 1080
    viewportWidth.value = 1440
    expect(isMobileViewport.value).toBe(false)

    screenShortSide.value = 744
    viewportWidth.value = 1133
    expect(isMobileViewport.value).toBe(false)
  })
})
