// @vitest-environment jsdom

import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeSettings, makeView } from '../../test-support/model-settings'
import { Foot } from './foot'
import { ModelsContext } from './models-view'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('states how much of the screen the foot takes, and measures nothing while the observer brings no height', () => {
  let bring = (_height: number) => {}
  vi.stubGlobal('ResizeObserver', class {
    constructor(callback: (entries: { contentRect: { height: number } }[]) => void) {
      bring = (height) => callback([{ contentRect: { height } }])
    }
    observe() {}
    disconnect() {}
  })
  // The foot ends at 800, 12 below its lines, which are 48 high.
  const rect = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    return this.className === 'mdl-foot' ? new DOMRect(0, 740, 560, 60) : new DOMRect(0, 740, 560, 48)
  })
  const height = vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(48)
  const { container } = render(html`<section className="mdl"><${ModelsContext.Provider} value=${makeView(makeSettings())}><${Foot} /><//></section>`)
  const taken = () => container.querySelector<HTMLElement>('.mdl')?.style.getPropertyValue('--mdl-foot')

  // What WebKit brings before a stylesheet has arrived. Either way of measuring would lay the screen out here.
  bring(0)
  expect(taken()).toBe('0px')
  expect(rect).not.toHaveBeenCalled()
  expect(height).not.toHaveBeenCalled()

  bring(48)
  expect(taken()).toBe('60px')

  bring(0)
  expect(taken()).toBe('0px')
})
