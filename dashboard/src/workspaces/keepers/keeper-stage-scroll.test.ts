// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { act, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { RoutedScreen, openKeeperSettings } from '../../test-support/routed-screen'
import { navigate } from '../../routes/router'
import { keeperPath } from '../../routes/paths'
import { KeepersWorkspace } from './index'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('Keeper detail .kp-stage scroll reset', () => {
  setUpKeeperScreens()

  it('resets .kp-stage.scrollTop to 0 on sub-tab, config section, and Keeper switches while preserving scroll on same-tab updates', async () => {
    const dawn = makeRosterKeeper({ name: 'dawn' })
    const noah = makeRosterKeeper({ name: 'noah' })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) {
        return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [dawn, noah] }))
      }
      if (isKeepersTurnsGqlUrl(url)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [], entries: [] })
    }))

    act(() => { navigate(keeperPath('dawn', 'files')) })
    const onNavigate = vi.fn()
    const view = render(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="dawn"
        entityTab="files"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )

    await waitFor(() => expect(view.getByRole('heading', { name: 'dawn' })).toBeTruthy())
    const stage = view.container.querySelector<HTMLElement>('.kp-stage')
    expect(stage).not.toBeNull()

    // 1. Scroll deep on Files, then switch to Wardrobe (portrait-candle): scrollTop resets to 0.
    stage!.scrollTop = 320
    expect(stage!.scrollTop).toBe(320)

    act(() => { navigate(keeperPath('dawn', 'portrait-candle')) })
    view.rerender(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="dawn"
        entityTab="portrait-candle"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )
    expect(view.container.querySelector('.kp-stage')).toBe(stage)
    expect(stage!.scrollTop).toBe(0)

    // 2. Switch to Chat, scroll, then trigger a same-tab re-render: scrollTop is preserved.
    act(() => { navigate(keeperPath('dawn', 'chat')) })
    view.rerender(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="dawn"
        entityTab="chat"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )
    stage!.scrollTop = 240

    view.rerender(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="dawn"
        entityTab="chat"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )
    expect(stage!.scrollTop).toBe(240)

    // 3. Switch to another Keeper on the same tab: scrollTop resets to 0.
    act(() => { navigate(keeperPath('noah', 'chat')) })
    view.rerender(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="noah"
        entityTab="chat"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )
    await waitFor(() => expect(view.getByRole('heading', { name: 'noah' })).toBeTruthy())
    expect(view.container.querySelector('.kp-stage')).toBe(stage)
    expect(stage!.scrollTop).toBe(0)

    // 4. Switch Config L2 section (config -> services): scrollTop resets to 0.
    openKeeperSettings('noah')
    view.rerender(
      html`<${RoutedScreen}
        screen=${KeepersWorkspace}
        subroute=""
        entityId="noah"
        entityTab="config"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`,
    )
    stage!.scrollTop = 180
    openKeeperSettings('noah', 'services')
    expect(stage!.scrollTop).toBe(0)
  })
})
