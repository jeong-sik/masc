import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { html } from '../lib/html'
import { currentRoute, resetRouterForTests, routeAddress } from '../routes/router'
import { makeSignedInSession } from '../test-support/auth-session'
import { connectorTimeline } from '../workspaces/keepers/connector-timeline-entry'
import { MobileNav } from './mobile-nav'
import { NavRail } from './nav-rail'
import { mobileMoreOpen, railPreferredExpanded, resetShellStateForTests, viewportWidth } from './shell-state'

const label = '커넥터 타임라인'
const address = '/keepers?view=connectors'

describe('Connector timeline links', () => {
  beforeEach(() => {
    resetShellStateForTests()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/work/tasks')
  })
  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    resetAuthStateForTests()
    resetShellStateForTests()
    resetRouterForTests()
  })

  it('preloads the view on intent and leaves a modified click to the browser', () => {
    const preload = vi.spyOn(connectorTimeline, 'preload').mockResolvedValue(undefined)
    const view = render(html`<${NavRail} />`)
    const link = view.getByRole('link', { name: label })
    expect(preload).not.toHaveBeenCalled()
    fireEvent.pointerEnter(link)
    expect(preload).toHaveBeenCalledTimes(1)
    let handled = false
    view.container.addEventListener('click', event => {
      handled = event.defaultPrevented
      event.preventDefault()
    }, { once: true })
    fireEvent.click(link, { metaKey: true })
    expect(handled).toBe(false)
    expect(routeAddress(currentRoute.peek())).toBe('/work/tasks')
  })

  it.each([true, false])('navigates from the rail and returns to Keepers (expanded %s)', expanded => {
    viewportWidth.value = 1360
    railPreferredExpanded.value = expanded
    const view = render(html`<${NavRail} />`)
    const link = view.getByRole('link', { name: label })
    const keepers = view.getByRole('link', { name: /Keepers/ })
    expect(link.getAttribute('href')).toBe('#' + address)
    keepers.focus()
    fireEvent.keyDown(keepers, { key: 'ArrowDown' })
    expect(document.activeElement).toBe(link)
    fireEvent.click(link)
    expect(routeAddress(currentRoute.peek())).toBe(address)
    expect(link.getAttribute('aria-current')).toBe('page')
    expect(keepers.hasAttribute('aria-current')).toBe(false)
    fireEvent.click(keepers)
    expect(routeAddress(currentRoute.peek())).toBe('/keepers')
    expect(keepers.getAttribute('aria-current')).toBe('page')
    expect(link.hasAttribute('aria-current')).toBe(false)
  })

  it('opens from a mobile detail, dismisses More and keeps the list reachable', () => {
    viewportWidth.value = 390
    resetRouterForTests('/keepers/studio/chat?scope=personal')
    const view = render(html`<${MobileNav} />`)
    const more = view.getByRole('button', { name: '더 보기' })
    fireEvent.click(more)
    const link = view.getByRole('link', { name: label })
    expect(link.getAttribute('href')).toBe('#' + address)
    fireEvent.click(link)
    expect(mobileMoreOpen.peek()).toBe(false)
    expect(routeAddress(currentRoute.peek())).toBe(address)
    fireEvent.click(more)
    expect(view.getByRole('link', { name: label }).getAttribute('aria-current')).toBe('page')
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    fireEvent.click(view.getByRole('link', { name: 'Keepers' }))
    expect(routeAddress(currentRoute.peek())).toBe('/keepers')
  })

  it('keeps both member links and withdraws both for guests', () => {
    const view = render(html`<${NavRail} /><${MobileNav} />`)
    fireEvent.click(view.getByRole('button', { name: '더 보기' }))
    expect(view.getAllByRole('link', { name: label })).toHaveLength(2)
    act(() => { authSession.value = makeSignedInSession({ role: 'worker' }) })
    expect(view.getAllByRole('link', { name: label })).toHaveLength(2)
    act(() => { authSession.value = makeSignedInSession({ role: 'player' }) })
    expect(view.queryByRole('link', { name: label })).toBeNull()
  })
})
