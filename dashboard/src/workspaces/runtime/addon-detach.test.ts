import { describe, expect, it } from 'vitest'
import { attachedInstanceId } from './addon-detach'

describe('attachedInstanceId', () => {
  it('reads the new instance out of an attach response', () => {
    expect(attachedInstanceId({ instance_id: 'new-1' })).toBe('new-1')
    expect(attachedInstanceId({ instance: { instance_id: 'new-2' } })).toBe('new-2')
    expect(attachedInstanceId({})).toBeNull()
    expect(attachedInstanceId(null)).toBeNull()
  })
})
