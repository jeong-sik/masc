import { afterEach, describe, expect, it } from 'vitest'
import { resolveCopy, setUiLang } from '../lib/copy'
import { connectorTimelinePath, keeperPath, ROUTE } from './paths'
import { SETTINGS_PAGES } from '../workspaces/settings/settings-catalog'
import { ACCOUNT_SUBROUTES, OBSERVABILITY_SUBROUTES, resolveRoute, WORKSPACE_NAV } from './router'
import { menuPath, openScreenLabel, screenName } from './screen-name'

const nameAt = (path: string) => screenName(resolveRoute(path))

afterEach(() => setUiLang(null))

describe('screenName', () => {
  it.each(['ko', 'en'] as const)('is the name on the menu entry that opens the screen (%s)', (lang) => {
    setUiLang(lang)
    const grouped = new Set(['observability', 'account'])
    const entries = [
      ...OBSERVABILITY_SUBROUTES,
      ...ACCOUNT_SUBROUTES,
      ...WORKSPACE_NAV.filter((nav) => !grouped.has(nav.id)).flatMap((nav) => nav.subtabs),
    ]
    for (const entry of entries) {
      expect([entry.path, nameAt(entry.path)]).toEqual([entry.path, resolveCopy(entry.labelCopy, lang)])
    }
    for (const page of SETTINGS_PAGES) {
      expect([`/settings/${page.id}`, `/settings?section=${page.id}`].map(nameAt)).toEqual([resolveCopy(page.title, lang), resolveCopy(page.title, lang)])
    }
  })

  it.each(['ko', 'en'] as const)('is the Keeper for a Keeper, and the trunk where the menu goes no deeper (%s)', (lang) => {
    setUiLang(lang)
    expect(nameAt(ROUTE.keepers)).toBe(resolveCopy(WORKSPACE_NAV.find((n) => n.id === 'keepers')!.labelCopy, lang))
    expect(nameAt(keeperPath('luna', 'chat'))).toBe('luna')
    expect(nameAt(connectorTimelinePath()).length).toBeGreaterThan(0)
    expect(nameAt(ROUTE.settings)).toBe(resolveCopy(WORKSPACE_NAV.find((n) => n.id === 'settings')!.labelCopy, lang))
    expect(nameAt(ROUTE.models)).toBe(resolveCopy(WORKSPACE_NAV.find((n) => n.id === 'models')!.labelCopy, lang))
  })

  it('builds trunk → screen paths for nested routes and trunk-only for top-level routes', () => {
    const prov = menuPath(ROUTE.accountProviders)
    expect(prov.ko).toContain(' → ')
    expect(prov.en).toContain(' → ')
    expect(menuPath(ROUTE.workInbox).ko).toContain(' → ')
    expect(menuPath(ROUTE.settingsConnectors).ko).toContain(' → ')
    expect(menuPath(ROUTE.models).ko).not.toContain(' → ')
    expect(openScreenLabel(ROUTE.accountProviders)).toContain(screenName(resolveRoute(ROUTE.accountProviders)))
  })
})
