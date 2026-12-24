import { render } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { musicStudioPath, ROUTE } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { entryPreloader } from '../registry'
import { RuntimeWorkspace } from '../runtime'
import { LanesWorkspace } from './index'

const views = vi.hoisted(() => ({
  studio: vi.fn((_props: { installationId: string }) => null),
  rack: vi.fn(() => null),
  modules: new Set<string>(),
}))

vi.mock('../runtime/addons-tab', () => {
  views.modules.add('rack')
  return { AddonsTab: views.rack }
})
vi.mock('../runtime/music-studio', () => {
  views.modules.add('studio')
  return { MusicStudio: views.studio }
})

function propsFor(path: string) {
  const route = resolveRoute(path)
  return {
    route, subroute: route.subroute, entityId: route.entityId, entityTab: route.entityTab,
    onNavigate: vi.fn(), onInspect: vi.fn(),
  }
}

it('opens Studio alone, then uses the same prepared rack in both workspace hosts', async () => {
  const score = propsFor(musicStudioPath('my score'))
  await entryPreloader(score.route)?.(score.subroute, 'navigation')
  expect(views.modules).toEqual(new Set(['studio']))
  const editor = render(h(LanesWorkspace, score))
  expect(views.studio.mock.calls[0]?.[0]).toMatchObject({ installationId: 'my score' })
  editor.unmount()

  const rack = propsFor(ROUTE.lanesAddons)
  await entryPreloader(rack.route)?.(rack.subroute, 'link_reached')
  for (const screen of [LanesWorkspace, RuntimeWorkspace]) {
    views.rack.mockClear()
    const view = render(h(screen, rack))
    expect(views.rack).toHaveBeenCalled()
    view.unmount()
  }
})
