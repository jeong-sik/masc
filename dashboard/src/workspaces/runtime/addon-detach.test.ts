import { describe, expect, it } from 'vitest'
import {
  DECLARATION_DELETED_NOTICE,
  attachedInstanceId,
  detachConfirmText,
  detachDeletesDeclaration,
  detachDeclarationOutcome,
} from './addon-detach'

const declared = { instanceId: 'inst-1', name: 'browser-ego', sourcePath: '/decl/browser-ego.toml' }
const manual = { instanceId: 'inst-2', name: 'quiz', sourcePath: null }

describe('addon detach guard', () => {
  it('asks only for a declared install', () => {
    expect(detachDeletesDeclaration(declared)).toBe(true)
    expect(detachDeletesDeclaration(manual)).toBe(false)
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
