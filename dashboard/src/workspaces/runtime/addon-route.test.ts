import { render } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { designBoardPath, musicStudioPath, ROUTE } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { workspaceEntry } from '../registry'
import { RuntimeWorkspace } from './index'

const views = vi.hoisted(() => ({
  studio: vi.fn((_props: { installationId: string }) => null),
  board: vi.fn((_props: { installationId: string }) => null),
  rack: vi.fn(() => null),
  modules: new Set<string>(),
}))

vi.mock('./addons-tab', () => {
  views.modules.add('rack')
  return { AddonsTab: views.rack }
})
vi.mock('../design-board/design-board', () => {
  views.modules.add('board')
  return { DesignBoard: views.board }
})
vi.mock('./music-studio', () => {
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

it('loads only the requested editor and reuses the rack in both workspace hosts', async () => {
  const score = propsFor(musicStudioPath('my score'))
  const studioEntry = workspaceEntry(score.route)
  await studioEntry.preloadSubroute?.(score.subroute, 'navigation')
  expect(views.modules).toEqual(new Set(['studio']))
  const editor = render(h(studioEntry.Component, score))
  expect(views.studio.mock.calls[0]?.[0]).toMatchObject({ installationId: 'my score' })
  editor.unmount()

  const board = propsFor(designBoardPath('my board'))
  const boardEntry = workspaceEntry(board.route)
  await boardEntry.preloadSubroute?.(board.subroute, 'navigation')
  expect(views.modules).toEqual(new Set(['studio', 'board']))
  const drawing = render(h(boardEntry.Component, board))
  expect(views.board.mock.calls[0]?.[0]).toMatchObject({ installationId: 'my board' })
  expect(views.rack).not.toHaveBeenCalled()
  drawing.unmount()

  const rack = propsFor(ROUTE.lanesAddons)
  const rackEntry = workspaceEntry(rack.route)
  await rackEntry.preloadSubroute?.(rack.subroute, 'link_reached')
  for (const screen of [rackEntry.Component, RuntimeWorkspace]) {
    views.rack.mockClear()
    const view = render(h(screen, rack))
    expect(views.rack).toHaveBeenCalled()
    view.unmount()
  }
})
