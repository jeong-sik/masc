import { expect, it, vi } from 'vitest'
import { preloadRegisteredSubroute, registerSubroutePreloader } from './subroute-preloaders'

it('dispatches only to the loaded workspace and only its current tab loader', () => {
  const keepers = vi.fn(), next = vi.fn(), knowledge = vi.fn()
  preloadRegisteredSubroute('keepers', 'prompt')
  registerSubroutePreloader('knowledge', knowledge)
  registerSubroutePreloader('keepers', keepers)
  preloadRegisteredSubroute('keepers', 'memory')
  registerSubroutePreloader('keepers', next)
  preloadRegisteredSubroute('keepers', 'files')
  expect(keepers).toHaveBeenCalledExactlyOnceWith('memory')
  expect(next).toHaveBeenCalledExactlyOnceWith('files')
  expect(knowledge).not.toHaveBeenCalled()
})
