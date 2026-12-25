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

  it.each([
    ['ko', '커넥터 타임라인', '설정', '모델'],
    ['en', 'Connector Timeline', 'Settings', 'Models'],
  ] as const)('is the Keeper for a Keeper, and the trunk where the menu goes no deeper (%s)', (lang, timeline, settings, models) => {
    setUiLang(lang)
    expect(nameAt(ROUTE.keepers)).toBe('Keepers')
    expect(nameAt(keeperPath('luna', 'chat'))).toBe('luna')
    expect(nameAt(connectorTimelinePath())).toBe(timeline)
    expect(nameAt(ROUTE.settings)).toBe(settings)
    expect(nameAt(ROUTE.models)).toBe(models)
  })

  it('says where the menu keeps a screen', () => {
    expect(menuPath(ROUTE.accountProviders)).toEqual({ ko: '계정 → 내 모델 계정', en: 'Account → My Model Accounts' })
    expect(menuPath(ROUTE.workInbox).ko).toBe('Work → 승인 · 질문')
    expect(menuPath(ROUTE.settingsConnectors).ko).toBe(`설정 → ${SETTINGS_PAGES.find(({ id }) => id === 'connectors')!.title.ko}`)
    expect(menuPath(ROUTE.models).ko).toBe('모델')
    expect(openScreenLabel(ROUTE.accountProviders)).toBe('내 모델 계정 열기')
  })
})
