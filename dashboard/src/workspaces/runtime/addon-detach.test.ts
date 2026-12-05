import { describe, expect, it } from 'vitest'
import {
  DECLARATION_DELETED_NOTICE,
  attachedInstanceId,
  detachConfirmText,
  detachDeletesDeclaration,
  detachDeclarationOutcome,
} from './addon-detach'

const declared = { instanceId: 'inst-1', name: 'browser-ego', sourcePath: '/decl/browser-ego.toml', ownedByDeclaration: true }
const manual = { instanceId: 'inst-2', name: 'quiz', sourcePath: null, ownedByDeclaration: false }
// Before the first configuration pulse the declaration list is empty, but the
// instance row already names its owner, and the server deletes that file.
const ownedBeforeListLoads = { instanceId: 'inst-3', name: 'browser-ego', sourcePath: null, ownedByDeclaration: true }

describe('addon detach guard', () => {
  it('asks only for a declared install', () => {
    expect(detachDeletesDeclaration(declared)).toBe(true)
    expect(detachDeletesDeclaration(manual)).toBe(false)
  })

  it('asks when the instance row names an owner the declaration list has not loaded', () => {
    expect(detachDeletesDeclaration(ownedBeforeListLoads)).toBe(true)
  })

  it('names the target and the declaration deletion', () => {
    const text = detachConfirmText(declared)
    expect(text).toContain('browser-ego')
    expect(text).toContain(DECLARATION_DELETED_NOTICE)
  })

  it('reads the new instance out of an attach response', () => {
    expect(attachedInstanceId({ instance_id: 'new-1' })).toBe('new-1')
    expect(attachedInstanceId({ instance: { instance_id: 'new-2' } })).toBe('new-2')
    expect(attachedInstanceId({})).toBeNull()
    expect(attachedInstanceId(null)).toBeNull()
  })

  it('reads declaration.outcome from a detach response', () => {
    expect(detachDeclarationOutcome({ declaration: { outcome: 'not_declared' } })).toBe('not_declared')
    expect(detachDeclarationOutcome({})).toBeNull()
  })
})
