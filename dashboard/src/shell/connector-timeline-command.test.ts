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
      expect(currentRoute.peek()).toMatchObject({ workspace: 'keepers', subroute: 'connectors', access: 'member' })
    }
    expect(resolveRoute('#' + address)).toEqual(currentRoute.peek())
  })

  it('opens Add connection from command search and retains an existing timeline target', () => {
    const admin = makeSignedInSession({ role: 'admin' })
    authSession.value = admin
    const setup = address + '&setup=add'
    const commands = buildPaletteCommands(admin)
    const search = createCommandSearcher(commands)
    for (const term of ['연결 추가', 'add connection']) {
      const match = search.search(term).find(match => match.item.destination === setup)
      expect(match?.item.locked).toBe(false)
      match!.item.run()
      expect(routeAddress(currentRoute.peek())).toBe(setup)
    }
    resetRouterForTests(address + '&service=slack&keeper=studio')
    commands.find(c => c.destination === setup)!.run()
    expect(routeAddress(currentRoute.peek())).toBe(address + '&service=slack&keeper=studio&setup=add')
    const personal = address + '&receipt=' + 'a'.repeat(64) + '&scope=personal'
    resetRouterForTests(personal)
    commands.find(c => c.destination === setup)!.run()
    expect(routeAddress(currentRoute.peek())).toBe(personal + '&setup=add')
    for (const session of [
      makeSignedInSession({ role: 'worker' }),
      makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' }),
    ]) {
      expect(buildPaletteCommands(session).some(c => c.destination === setup && !c.locked)).toBe(false)
    }
  })

  it('lets members open the personal timeline while keeping setup restricted', () => {
    const worker = makeSignedInSession({ role: 'worker' })
    expect(evaluateRouteAccess(resolveRoute(address).access, worker)).toEqual({ allowed: true })
    expect(evaluateRouteAccess(resolveRoute(address + '&setup=add').access, worker)).toEqual({ allowed: false, reason: 'admin_only' })
    expect(buildPaletteCommands(worker).some(c => c.destination === address && !c.locked)).toBe(true)
    expect(resolveRoute('/keepers/connectors/chat')).toMatchObject({ subroute: 'detail', entityId: 'connectors' })
    expect(resolveRoute('/keepers?scope=personal&view=connectors')).toMatchObject({ subroute: 'connectors', access: 'member' })
  })
})
