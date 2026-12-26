import { afterEach, expect, it } from 'vitest'
import { bumpSessionEpoch } from '../core/auth'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch } from './patchbay-drafts'
import { createEmptyPatch } from './patchbay-model'

const canLeave = () => window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

afterEach(forgetUnsavedPatch)

it('protects only the current unsaved patch and releases it on discard or a session switch', () => {
  expect(unsavedPatch()).toBeUndefined()
  expect(canLeave()).toBe(true)
  const initial = createEmptyPatch('daily', '일보')
  keepUnsavedPatch(initial, true)
  expect(canLeave()).toBe(false)
  const changed = { ...initial, enabled: true }
  keepUnsavedPatch(changed, true)
  expect(unsavedPatch()?.patch).toBe(changed)
  forgetUnsavedPatch()
  expect(canLeave()).toBe(true)
  keepUnsavedPatch(changed, false)
  expect(canLeave()).toBe(false)
  bumpSessionEpoch()
  expect(unsavedPatch()).toBeUndefined()
  expect(canLeave()).toBe(true)
})
