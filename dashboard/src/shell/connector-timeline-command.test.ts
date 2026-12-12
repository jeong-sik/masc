import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { createCommandSearcher } from '../components/primitives/command-search'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { currentRoute, evaluateRouteAccess, resetRouterForTests, resolveRoute, routeAddress } from '../routes/router'
import { makeSignedInSession } from '../test-support/auth-session'
import { buildPaletteCommands } from './command-palette'

const address = '/keepers?view=connectors'

describe('Connector timeline destination', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRouterForTests('/lanes')
  })
  afterEach(() => {
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('opens the same admin view from the URL and Korean or English command search', () => {
    const admin = makeSignedInSession({ role: 'admin' })
    authSession.value = admin
    const search = createCommandSearcher(buildPaletteCommands(admin))
    for (const term of ['커넥터 타임라인', '타임 라인', 'connector timeline']) {
      const matches = search.search(term).filter(match => match.item.destination === address)
      expect(matches).toHaveLength(1)
      expect(matches[0]!.item.locked).toBe(false)
      matches[0]!.item.run()
      expect(routeAddress(currentRoute.peek())).toBe(address)
      expect(currentRoute.peek()).toMatchObject({ workspace: 'keepers', subroute: 'connectors', access: 'admin' })
    }
    expect(resolveRoute('#' + address)).toEqual(currentRoute.peek())
  })

  it('guards direct loads without taking over a Keeper named connectors or a personal scope', () => {
    const worker = makeSignedInSession({ role: 'worker' })
    expect(evaluateRouteAccess(resolveRoute(address).access, worker)).toEqual({ allowed: false, reason: 'admin_only' })
    expect(buildPaletteCommands(worker).some(c => c.destination === address && !c.locked)).toBe(false)
    expect(resolveRoute('/keepers/connectors/chat')).toMatchObject({ subroute: 'detail', entityId: 'connectors' })
    expect(resolveRoute('/keepers?scope=personal&view=connectors')).toMatchObject({ subroute: 'fleet', access: 'member' })
  })
})
