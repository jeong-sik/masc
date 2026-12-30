// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../../lib/html'
import type { LookId } from '../../../flow-views/catalogue'

const NAMES = ['one', 'two', 'three', 'four', 'five', 'six']
vi.mock('../../../lib/flow-view-ids', () => ({ FLOW_VIEW_IDS: NAMES }))
vi.mock('../../../lib/user-prefs', async (real) => ({
  ...await real<object>(), FIRST_LANES_PICTURE: 'four',
}))
vi.mock('../../../flow-views/catalogue', () => ({
  LOOKS: Object.fromEntries(NAMES.map((name) => [name, { name, order: { label: name }, ground: 'black', ink: 'white', accent: 'gold', load: vi.fn() }])),
}))
const { LookPicker } = await import('./look-picker')
const { viewportHeight, viewportWidth } = await import('../../../shell/shell-state')
const widthBefore = viewportWidth.peek()
const heightBefore = viewportHeight.peek()

const wore = vi.fn()
/** The Lanes screen, as far as the picker knows it. */
function Bar({ failed = false }: { readonly failed?: boolean }) {
  const [chosen, setChosen] = useState<LookId | null>(null)
  const onChoose = (id: LookId) => { wore(id); setChosen(id) }
  return h('div', null, h(LookPicker, { chosen, worn: chosen !== null && !failed, failed: chosen !== null && failed, onChoose }), h('button', { type: 'button', onClick: () => setChosen(null) }, '목록'))
}
/** The name and swatch come first. */
const bar = () => { const [first] = screen.getAllByRole('button'); if (first === undefined) throw new Error('no button'); return first }
const tile = (name: string) => screen.getByTestId(`lanes-look-${name}`)
const isOpen = () => screen.queryByRole('group') !== null
const key = (name: string) => fireEvent.keyDown(document.activeElement ?? document.body, { key: name })
const press = (on: Element) => { fireEvent.pointerDown(on); fireEvent.click(on) }

describe('LookPicker', () => {
  afterEach(() => { cleanup(); wore.mockClear(); viewportWidth.value = widthBefore; viewportHeight.value = heightBefore })

  it('wears each look that is pressed and stays open, until a press elsewhere', () => {
    render(h(Bar, {}))
    press(bar())
    expect(wore).toHaveBeenCalledWith('four')
    expect(isOpen()).toBe(false)
    press(bar())
    press(tile('three'))
    press(tile('five'))
    expect(wore.mock.calls.map(([id]) => id).slice(1)).toEqual(['three', 'five'])
    expect(isOpen()).toBe(true)
    press(document.body)
    expect(isOpen()).toBe(false)
  })

  it('puts the look that was worn last on again from the list', () => {
    render(h(Bar, {}))
    press(bar())
    press(bar())
    press(tile('two'))
    press(screen.getByRole('button', { name: '목록' }))
    wore.mockClear()
    press(bar())
    expect(wore).toHaveBeenLastCalledWith('two')
  })

  it('leads to the other looks when the chosen one could not be drawn', () => {
    render(h(Bar, { failed: true }))
    press(bar())
    press(bar())
    press(tile('four'))
    expect(wore).toHaveBeenLastCalledWith('four')
  })

  it('can dismiss the gallery from the list without choosing and return focus to its arrow', () => {
    render(h(Bar, {}))
    const arrow = screen.getByRole('button', { name: '그림 선택' })
    press(arrow)
    expect(isOpen()).toBe(true)
    key('End')
    expect(document.activeElement).toBe(tile('six'))
    key('Escape')
    expect(isOpen()).toBe(false)
    expect(document.activeElement).toBe(arrow)
    expect(wore).not.toHaveBeenCalled()
  })

  it('follows the rendered bar when it changes width without a window resize', () => {
    const observers = new Map<Element, () => void>()
    vi.stubGlobal('ResizeObserver', class {
      constructor(private read: () => void) {}
      observe(element: Element) { observers.set(element, this.read) }
      unobserve(element: Element) { observers.delete(element) }
      disconnect() { for (const [element, read] of observers) if (read === this.read) observers.delete(element) }
    })
    try {
      viewportWidth.value = 1050
      render(h(Bar, {}))
      const trigger = screen.getByRole('button', { name: '그림 선택' })
      press(trigger)
      key('End')
      const menu = screen.getByRole('group', { name: '모습' })
      const header = trigger.parentElement?.parentElement
      const resize = observers.get(menu)
      if (!header || !resize) throw new Error('the open grid must follow its rendered size')
      // happy-dom has no layout engine or offsetParent getter.
      let width = 800
      Object.defineProperty(menu, 'offsetParent', { configurable: true, value: header })
      Object.defineProperty(header, 'clientWidth', { configurable: true, get: () => width })
      act(resize)
      const resizeBar = observers.get(header)
      if (!resizeBar) throw new Error('the bar must be observed')
      for (const [room, above] of [[800, 'three'], [546, 'four'], [800, 'three']] as const) {
        width = room
        act(resizeBar)
        expect(document.activeElement).toBe(tile('six'))
        key('ArrowUp')
        expect(document.activeElement).toBe(tile(above))
        key('ArrowDown')
      }
      key('Escape')
      expect(observers.size).toBe(0)
      expect(document.activeElement).toBe(trigger)
      expect(wore).not.toHaveBeenCalled()
    } finally { vi.unstubAllGlobals() }
  })

  it('goes from picture to picture by key, wears one by Enter only, and gives the focus back on Escape', () => {
    // There is room for four of the six, so they stand three by three.
    viewportWidth.value = 800
    render(h(Bar, {}))
    press(bar())
    press(bar())
    press(tile('two'))
    press(bar())
    wore.mockClear()
    press(bar())
    expect(document.activeElement).toBe(tile('two'))
    key('ArrowDown')
    expect(document.activeElement).toBe(tile('five'))
    key('ArrowRight')
    key('ArrowRight')
    expect(document.activeElement).toBe(tile('six'))
    key('ArrowUp')
    expect(document.activeElement).toBe(tile('three'))
    key('Home')
    expect(document.activeElement).toBe(tile('one'))
    // With the panel open, reflow to two columns without resetting focus.
    key('ArrowRight')
    act(() => { viewportWidth.value = 546 })
    expect(document.activeElement).toBe(tile('two'))
    key('ArrowDown')
    expect(document.activeElement).toBe(tile('four'))
    act(() => { viewportWidth.value = 800 })
    key('ArrowUp')
    expect(document.activeElement).toBe(tile('one'))
    expect(wore).not.toHaveBeenCalled()
    key('Escape')
    expect(isOpen()).toBe(false)
    expect(document.activeElement).toBe(bar())
  })

  it('uses a two-up fluid grid at phone widths (<= 420px) and switches back above 420px', () => {
    viewportWidth.value = 360
    render(h(Bar, {}))
    press(screen.getByRole('button', { name: '그림 선택' }))
    const menu = screen.getByRole('group', { name: '모습' })
    expect(menu.dataset.compact).toBe('true')
    expect(menu.style.getPropertyValue('--lk-in-a-row')).toBe('2')
    key('Home')
    expect(document.activeElement).toBe(tile('one'))
    key('ArrowDown')
    expect(document.activeElement).toBe(tile('three'))

    act(() => { viewportWidth.value = 390 })
    expect(menu.dataset.compact).toBe('true')
    expect(menu.style.getPropertyValue('--lk-in-a-row')).toBe('2')

    act(() => { viewportWidth.value = 546 })
    expect(menu.dataset.compact).toBeUndefined()
    expect(menu.style.getPropertyValue('--lk-in-a-row')).toBe('2')
  })

  it('clamps dropdown maxHeight against .ap-main bottom and .ap-mobile-bar rather than raw viewportHeight', () => {
    viewportWidth.value = 390
    viewportHeight.value = 844
    const { container } = render(h('div', { className: 'ap-shell' },
      h('main', { className: 'ap-main', style: { paddingBottom: '20px' } }, h(Bar, {})),
      h('nav', { className: 'ap-mobile-bar' }),
    ))
    const main = container.querySelector('.ap-main')!
    const mobileBar = container.querySelector('.ap-mobile-bar')!
    vi.spyOn(main, 'getBoundingClientRect').mockReturnValue({
      top: 56, bottom: 760, left: 0, right: 390, width: 390, height: 704, x: 0, y: 56, toJSON: () => ({}),
    })
    vi.spyOn(mobileBar, 'getBoundingClientRect').mockReturnValue({
      top: 760, bottom: 844, left: 0, right: 390, width: 390, height: 84, x: 0, y: 760, toJSON: () => ({}),
    })
    press(screen.getByRole('button', { name: '그림 선택' }))
    const menu = screen.getByRole('group', { name: '모습' })
    // bottom = min(844, 760 - 20, 760) = 740; top = 0, offsetTop = 0, EDGE_PX = 12 => 728px
    expect(menu.style.maxHeight).toBe('728px')
  })
})
