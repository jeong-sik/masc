import { describe, expect, it } from 'vitest'
import { entityPath, KEEPER_ENTITY_TABS, keeperPath, patchbayPath, patchbayTriggersOf, patchbayTriggersPath, ROUTE, settingsSectionPath } from './paths'
import { resolveRoute, ROUTE_MANIFEST, WORKSPACE_NAV } from './router'

describe('routes/paths', () => {
  it('retains the selected setup choice and intended recipient on separate axes', () => {
    const query = (path: string) => Object.fromEntries(new URL(path, 'https://local.test').searchParams)
    const selected = { tab: 'wizard' as const, choiceId: 'github', installationId: 'acme', keeper: 'bob' }
    expect(patchbayTriggersOf(query(patchbayPath(undefined, selected)))).toEqual(selected)
    expect(patchbayTriggersOf(query(patchbayTriggersPath('wizard', ' ops ', ' kim ')))).toEqual({
      tab: 'wizard', installationId: 'ops', keeper: 'kim',
    })
    expect(patchbayTriggersOf(query(patchbayPath(undefined, { ...selected, tab: 'logs' })))).toEqual({
      tab: 'logs', installationId: 'acme', keeper: 'bob',
    })
  })

  it('spells each static path once: no two names share a path', () => {
    const paths = Object.values(ROUTE)
    expect(new Set(paths).size).toBe(paths.length)
  })

  it('is where the navigation tables take their paths from', () => {
    const known = new Set<string>(Object.values(ROUTE))
    for (const workspace of WORKSPACE_NAV) {
      expect(known.has(workspace.defaultPath)).toBe(true)
      for (const tab of workspace.subtabs) expect(known.has(tab.path)).toBe(true)
    }
    for (const entry of ROUTE_MANIFEST) expect(known.has(entry.path)).toBe(true)
  })

  it('resolves every static path to itself', () => {
    for (const path of Object.values(ROUTE)) {
      // `/account` is the profile tab's own address.
      expect(resolveRoute(path).path).toBe(path)
    }
  })

  it('builds an entity path the resolver reads back, with the id encoded', () => {
    const path = entityPath(ROUTE.workTasks, 'task 1/2')
    expect(path).toBe('/work/tasks/task%201%2F2')
    const resolved = resolveRoute(path)
    expect(resolved.path).toBe(path)
    expect(resolved.entityId).toBe('task 1/2')
    expect(resolveRoute(entityPath(ROUTE.knowledgeWiki, 'home')).entityId).toBe('home')
    expect(resolveRoute(entityPath(ROUTE.lanesAddons, 'install-1')).entityId).toBe('install-1')
  })

  it('opens the Patchbay with or without a selected patch', () => {
    expect(resolveRoute(patchbayPath('daily-review')).query).toEqual({ view: 'patchbay', patch: 'daily-review' })
    expect(resolveRoute(patchbayPath()).query).toEqual({ view: 'patchbay' })
    expect(resolveRoute(patchbayPath('')).query).toEqual({ view: 'patchbay' })
  })

  it('builds a Keeper tab path the resolver reads back, for every tab', () => {
    for (const tab of KEEPER_ENTITY_TABS) {
      const path = keeperPath('keeper one', tab)
      expect(path).toBe(`/keepers/keeper%20one/${tab}`)
      const resolved = resolveRoute(path)
      expect(resolved.path).toBe(path)
      expect(resolved.entityId).toBe('keeper one')
      expect(resolved.entityTab).toBe(tab)
    }
  })

  it('builds a Settings section path the resolver reads back', () => {
    const path = settingsSectionPath('sandbox')
    expect(path).toBe('/settings/sandbox')
    expect(resolveRoute(path).path).toBe(path)
  })
})
