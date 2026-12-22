// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest'
import type { AuthSession } from '../core/auth'
import { buildPaletteCommands } from '../shell/command-palette'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import {
  FOOTER_NAV,
  KEEPER_NAV_GROUPS,
  ROUTE_MANIFEST,
  TRUNK_NAV,
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  evaluateRouteAccess,
  initAPlusRouter,
  isRouteLockedForSession,
  isSubtabActive,
  navigate,
  resetRouterForTests,
  resolveRoute,
  resolveSubtabTargetPath,
} from './router'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

describe('Proposal A+ declarative router & RBAC manifest', () => {
  beforeEach(() => {
    window.location.hash = ''
    resetRouterForTests('/lanes')
  })

  it('locks exactly 6 L0 trunks and 2 rail footer anchors', () => {
    expect(TRUNK_NAV.map((t) => t.id)).toEqual([
      'lanes',
      'work',
      'keepers',
      'knowledge',
      'observability',
      'models',
    ])
    expect(FOOTER_NAV.map((f) => f.id)).toEqual(['settings', 'account'])
    expect(ROUTE_MANIFEST.length).toBeGreaterThanOrEqual(22)
  })

  it('resolves canonical routes, Keeper entity tabs, and legacy aliases cleanly', () => {
    expect(resolveRoute('/')).toMatchObject({
      path: '/lanes',
      workspace: 'lanes',
      subroute: 'workflows',
      defaultProvenance: 'LIVE SSE',
    })
    expect(resolveRoute('/pulse')).toMatchObject({
      path: '/observability/pulse',
      workspace: 'observability',
      subroute: 'pulse',
      supportsTimeWindow: true,
      defaultProvenance: 'LIVE SSE',
    })
    expect(resolveRoute('#/work/candle')).toMatchObject({
      workspace: 'work',
      subroute: 'candle',
      supportsTimeWindow: true,
    })
    expect(resolveRoute('/knowledge/memory')).toMatchObject({
      workspace: 'knowledge',
      subroute: 'memory',
      supportsTimeWindow: true,
    })
    expect(resolveRoute('/keepers/code-reviewer-sister/portrait-candle')).toMatchObject({
      workspace: 'keepers',
      subroute: 'detail',
      entityId: 'code-reviewer-sister',
      entityTab: 'portrait-candle',
    })
    expect(resolveRoute('/keepers/grimja')).toMatchObject({
      workspace: 'keepers',
      entityId: 'grimja',
      entityTab: 'chat',
      defaultProvenance: 'LIVE SSE',
    })
    for (const path of ['/runtime/lanes?mode=fusion', '#/observability/model-lanes?mode=Fusion']) {
      expect(resolveRoute(path)).toMatchObject({
        workspace: 'lanes',
        subroute: 'workflows',
        query: { view: 'patchbay' },
      })
    }
    expect(resolveRoute('/runtime/lanes?mode=exact')).toMatchObject({
      path: '/observability/model-lanes',
      workspace: 'observability',
      subroute: 'model-lanes',
      query: { mode: 'exact' },
      supportsTimeWindow: true,
    })
    expect(resolveRoute('/runtime/prompts')).toMatchObject({
      path: '/observability/prompts',
      workspace: 'observability',
      subroute: 'prompts',
      access: 'member',
    })
    // An attached Lane Add-on has its own address under Lanes -> Add-ons (#56660).
    expect(resolveRoute('/lanes/addons/music-studio')).toMatchObject({
      path: '/lanes/addons/music-studio',
      workspace: 'lanes',
      subroute: 'addons',
      entityId: 'music-studio',
      access: 'member',
    })
    expect(resolveRoute('/runtime/addons/music-studio')).toMatchObject({
      path: '/lanes/addons/music-studio',
      workspace: 'lanes',
      subroute: 'addons',
      entityId: 'music-studio',
      access: 'member',
    })
    expect(resolveRoute('/runtime/addons/music%20studio/')).toMatchObject({
      path: '/lanes/addons/music%20studio',
      entityId: 'music studio',
    })
    expect(resolveRoute('/runtime/addons/music-studio').entityTab).toBeUndefined()
    // The Music Studio opens under its installation and asks for the admin role.
    expect(resolveRoute('/runtime/addons/music%20studio/studio?project=p1')).toMatchObject({
      path: '/lanes/addons/music%20studio/studio',
      workspace: 'lanes',
      subroute: 'addons',
      entityId: 'music studio',
      entityTab: 'studio',
      query: { project: 'p1' },
      access: 'admin',
      supportsTimeWindow: false,
    })
    // Another segment after the installation keeps the installation's own view.
    expect(resolveRoute('/lanes/addons/music-studio/rows')).toMatchObject({
      path: '/lanes/addons/music-studio',
      entityId: 'music-studio',
      access: 'member',
    })
    // Only the Add-ons tab owns an entity segment.
    expect(resolveRoute('/observability/quotas/music-studio')).toMatchObject({
      path: '/observability/quotas',
      subroute: 'quotas',
      entityId: undefined,
    })
    // Quotas has three tabs. The bare path opens now; the time window belongs to usage alone.
    expect(resolveRoute('/observability/quotas')).toMatchObject({
      path: '/observability/quotas',
      entityTab: 'now',
      supportsTimeWindow: false,
    })
    expect(resolveRoute('/observability/quotas/limits')).toMatchObject({
      path: '/observability/quotas/limits',
      subroute: 'quotas',
      entityTab: 'limits',
      supportsTimeWindow: false,
    })
    expect(resolveRoute('/observability/quotas/usage')).toMatchObject({
      path: '/observability/quotas/usage',
      entityTab: 'usage',
      supportsTimeWindow: true,
    })
    expect(resolveRoute('/observability/quotas/now')).toMatchObject({ path: '/observability/quotas/now', entityTab: 'now' })
    // A tab name is read in any case; an unknown one opens now on the bare path.
    expect(resolveRoute('/observability/quotas/LIMITS')).toMatchObject({ path: '/observability/quotas/limits', entityTab: 'limits' })
    expect(resolveRoute('/observability/quotas/xyz')).toMatchObject({
      path: '/observability/quotas',
      entityTab: 'now',
      supportsTimeWindow: false,
    })
    expect(resolveRoute('/observability/unknown/music-studio')).toMatchObject({
      path: '/observability/pulse',
      subroute: 'pulse',
      entityId: undefined,
    })
    expect(resolveRoute('/infra/repos')).toMatchObject({
      path: '/observability/repos',
      workspace: 'observability',
      subroute: 'repos',
      access: 'member',
      defaultProvenance: 'SNAPSHOT',
    })
    expect(resolveRoute('/infra/logs')).toMatchObject({
      path: '/observability/logs',
      workspace: 'observability',
      subroute: 'logs',
      access: 'admin',
      defaultProvenance: 'LIVE SSE',
    })
    expect(resolveRoute('/infra/sandboxes').access).toBe('admin')
    expect(resolveRoute('#overview').path).toBe('/observability/pulse')
    expect(resolveRoute('#/pulse/overview').path).toBe('/observability/pulse')
    expect(resolveRoute('#account').workspace).toBe('account')
    expect(resolveRoute('#logs').path).toBe('/observability/logs')
    expect(resolveRoute('#board').path).toBe('/knowledge/board')
    expect(resolveRoute('#board?post=post%2F42&comment=reply')).toMatchObject({
      path: '/knowledge/board/post%2F42',
      entityId: 'post/42',
      query: { post: 'post/42', comment: 'reply' },
    })
    expect(resolveRoute('/knowledge/board/explicit?post=legacy').entityId).toBe('explicit')
    expect(resolveRoute('/monitoring?section=board').path).toBe('/knowledge/board')
  })

  it('opens the artifact detail from the links the server returns for a published artifact', () => {
    const id = `artifact-${'a'.repeat(32)}`
    // The strings lib/published_artifact.ml `url` returns; test/test_published_artifact.ml spells them too.
    const links = [`/dashboard/#/knowledge/artifacts/${id}`, `/dashboard/#/knowledge/artifacts/${id}?revision=3`]
    const [open, fixed] = links.map((link) => resolveRoute(link.slice(link.indexOf('#'))))
    expect(open).toMatchObject({ workspace: 'knowledge', subroute: 'artifacts', entityId: id, access: 'member', query: {} })
    expect(fixed).toMatchObject({ workspace: 'knowledge', subroute: 'artifacts', entityId: id, access: 'member', query: { revision: '3' } })
  })

  it('evaluates RBAC fail-closed across all 5 AuthSession states and Admin/Worker/Player roles', () => {
    const adminSession = makeSignedInSession({ accountId: 'u-admin', role: 'admin' })
    const workerSession = makeSignedInSession({ accountId: 'u-worker', role: 'worker' })
    const playerSession = makePlayerSession()
    const signedOut = makeSignedOutSession(AUTH_METHODS)
    const probing: AuthSession = { kind: 'probing' }
    const unavailable: AuthSession = { kind: 'unavailable', reason: 'offline' }
    const accountChanged: AuthSession = {
      kind: 'account_changed',
      previousAccountId: 'u-1',
      nextAccountId: 'u-2',
      authMethods: AUTH_METHODS,
    }

    expect(evaluateRouteAccess('public', signedOut)).toEqual({ allowed: true })
    expect(evaluateRouteAccess('public', playerSession)).toEqual({ allowed: true })
    expect(evaluateRouteAccess('member', signedOut)).toEqual({ allowed: false, reason: 'auth_required' })
    expect(evaluateRouteAccess('member', probing)).toEqual({ allowed: false, reason: 'probing' })
    expect(evaluateRouteAccess('member', unavailable)).toEqual({ allowed: false, reason: 'unavailable' })
    expect(evaluateRouteAccess('member', accountChanged)).toEqual({ allowed: false, reason: 'account_changed' })

    expect(evaluateRouteAccess('member', adminSession)).toEqual({ allowed: true })
    expect(evaluateRouteAccess('member', workerSession)).toEqual({ allowed: true })
    expect(evaluateRouteAccess('member', playerSession)).toEqual({ allowed: false, reason: 'role_restricted' })

    expect(evaluateRouteAccess('admin', adminSession)).toEqual({ allowed: true })
    expect(evaluateRouteAccess('admin', workerSession)).toEqual({ allowed: false, reason: 'admin_only' })
    expect(evaluateRouteAccess('admin', playerSession)).toEqual({ allowed: false, reason: 'admin_only' })

    expect(isRouteLockedForSession('admin', adminSession)).toBe(false)
    expect(isRouteLockedForSession('admin', workerSession)).toBe(true)
    expect(isRouteLockedForSession('admin', playerSession)).toBe(true)
    expect(isRouteLockedForSession('admin', probing)).toBe(true)
    expect(isRouteLockedForSession('admin', unavailable)).toBe(true)
    expect(isRouteLockedForSession('admin', signedOut)).toBe(true)
    expect(isRouteLockedForSession('admin', accountChanged)).toBe(true)

    expect(isRouteLockedForSession('member', adminSession)).toBe(false)
    expect(isRouteLockedForSession('member', workerSession)).toBe(false)
    expect(isRouteLockedForSession('member', playerSession)).toBe(true)
    expect(isRouteLockedForSession('member', probing)).toBe(false)

    // Unified D1 purge: Knowledge Memory and Runtime Prompts are always offered in command palette
    const offered = buildPaletteCommands(adminSession).map((c) => c.id)
    expect(offered).toContain('route:knowledge-memory')
    expect(offered).toContain('route:obs-prompts')
  })

  it.each([
    '/#fusion?run_id=run-1',
    '/#/Fusion?run_id=run-2&patch=old&view=other',
    '/#/lanes?view=patchbay',
  ])('opens the Patchbay for a Keeper Fusion link without selecting a run as a patch (%s)', (link) => {
    const expected = resolveRoute('/lanes?view=patchbay')
    expect(resolveRoute(new URL(link, window.location.href).hash)).toEqual(expected)
    expect(resolveRoute(link)).toEqual(expected)
  })

  it.each([
    ['/runtime/lanes', '/lanes', { view: 'patchbay' }],
    ['/runtime/lanes?mode=exact', '/observability/model-lanes', { mode: 'exact' }],
    ['/observability/model-lanes?mode=fusion', '/lanes', { view: 'patchbay' }],
    ['/lanes', '/lanes', {}],
  ] as const)('consumes the pre-hash Fusion option once when opening %s', (hash, path, query) => {
    const original = window.location.href
    window.history.replaceState(null, '', `?win=7d&mode=fusion#${hash}`)
    const stop = initAPlusRouter()
    try {
      expect(currentRoute.peek().path).toBe(path)
      expect(currentRoute.peek().query).toEqual(query)
      expect(new URLSearchParams(window.location.search).get('win')).toBe('7d')
      navigate('/runtime/lanes')
      window.dispatchEvent(new Event('hashchange'))
      expect(currentRoute.peek().path).toBe('/observability/model-lanes')
      expect(new URLSearchParams(window.location.search).has('mode')).toBe(false)
    } finally {
      stop()
      window.history.replaceState(null, '', original)
    }
  })

  it('syncs navigate() into currentRoute and window.location.hash', () => {
    navigate('/observability/quotas')
    expect(currentRoute.value.path).toBe('/observability/quotas')
    expect(window.location.hash).toBe('#/observability/quotas')
  })

  it('chunks Observability (4), Account (2), and Keeper Detail (5) L1 groups while preserving per-subroute RBAC', () => {
    const obsTabs = WORKSPACE_NAV_BY_ID.observability.subtabs
    expect(obsTabs.map((t) => t.id)).toEqual(['pulse', 'quotas', 'model-lanes', 'sandboxes'])
    expect(isSubtabActive(obsTabs[1]!, 'efficiency')).toBe(true)
    expect(isSubtabActive(obsTabs[2]!, 'tools')).toBe(true)
    expect(isSubtabActive(obsTabs[2]!, 'prompts')).toBe(true)
    expect(isSubtabActive(obsTabs[2]!, 'config')).toBe(true)
    expect(isSubtabActive(obsTabs[3]!, 'repos')).toBe(true)
    expect(isSubtabActive(obsTabs[3]!, 'logs')).toBe(true)

    const admin = makeSignedInSession({ accountId: 'u-admin', role: 'admin' })
    const worker = makeSignedInSession({ accountId: 'u-worker', role: 'worker' })
    expect(resolveSubtabTargetPath('observability', obsTabs[3]!, admin)).toBe('/observability/sandboxes')
    expect(resolveSubtabTargetPath('observability', obsTabs[3]!, worker)).toBe('/observability/repos')

    // Direct URL RBAC stays strict even though the Infra & Runtime L1 groups are member-accessible.
    expect(resolveRoute('/observability/config').access).toBe('admin')
    expect(resolveRoute('/observability/sandboxes').access).toBe('admin')
    expect(resolveRoute('/observability/logs').access).toBe('admin')
    expect(resolveRoute('/observability/repos').access).toBe('member')

    const accountTabs = WORKSPACE_NAV_BY_ID.account.subtabs
    expect(accountTabs.map((t) => t.id)).toEqual(['profile', 'members'])
    expect(isSubtabActive(accountTabs[0]!, 'pats')).toBe(true)
    expect(isSubtabActive(accountTabs[0]!, 'providers')).toBe(true)
    expect(isSubtabActive(accountTabs[0]!, 'slack')).toBe(true)
    expect(isSubtabActive(accountTabs[1]!, 'permission-sets')).toBe(true)
    expect(isSubtabActive(accountTabs[1]!, 'changes')).toBe(true)

    // Per-subroute Account RBAC remains intact.
    expect(resolveRoute('/account/profile').access).toBe('public')
    expect(resolveRoute('/account/slack').access).toBe('public')
    expect(resolveRoute('/account/pats').access).toBe('member')
    expect(resolveRoute('/account/providers').access).toBe('member')
    expect(resolveRoute('/account/members').access).toBe('admin')
    expect(resolveRoute('/account/changes').access).toBe('admin')

    // Keeper Detail groups 7 entity tabs into 5 L1 groups.
    expect(KEEPER_NAV_GROUPS.map((g) => g.id)).toEqual([
      'chat',
      'memory',
      'workspace',
      'portrait-candle',
      'settings',
    ])
    expect(KEEPER_NAV_GROUPS.flatMap((g) => g.tabs)).toHaveLength(7)
  })

  it('keeps /observability/config and maps /runtime/config to the admin Observability config subroute', () => {
    expect(resolveRoute('/observability/config')).toMatchObject({
      path: '/observability/config',
      workspace: 'observability',
      subroute: 'config',
      query: {},
      access: 'admin',
    })
    expect(resolveRoute('/runtime/config?section=params')).toMatchObject({
      path: '/observability/config',
      workspace: 'observability',
      subroute: 'config',
      query: { section: 'params' },
      access: 'admin',
    })

    const configEntry = ROUTE_MANIFEST.find((e) => e.id === 'obs-config')!
    expect(configEntry).toMatchObject({
      workspace: 'observability',
      subroute: 'config',
      path: '/observability/config',
      access: 'admin',
    })
    expect(configEntry.keywords).toContain('runtime.toml')
    expect(configEntry.keywords).toContain('실시간 파라미터')

    // initAPlusRouter() keeps #/observability/config without redirecting to #/settings.
    const original = window.location.href
    window.history.replaceState(null, '', '#/observability/config?section=params')
    const stop = initAPlusRouter()
    try {
      expect(window.location.hash).toBe('#/observability/config?section=params')
      expect(currentRoute.peek()).toMatchObject({
        workspace: 'observability',
        subroute: 'config',
        path: '/observability/config',
        query: { section: 'params' },
      })
    } finally {
      stop()
      window.history.replaceState(null, '', original)
    }
  })
})
