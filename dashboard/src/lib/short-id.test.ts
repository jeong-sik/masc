import { describe, expect, it } from 'vitest'
import { shortIdentifier } from './short-id'

describe('shortIdentifier', () => {
  it('shortens an opaque identifier to its first eight characters', () => {
    expect(shortIdentifier('8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9')).toBe('8bde6559…')
    expect(shortIdentifier('e800c7177c88f00d2a8cf1b7e63e6d53')).toBe('e800c717…')
    expect(shortIdentifier('3f2b9d5e-61a4-4c3b-8f7e-2a1d9c0b7e44')).toBe('3f2b9d5e…')
  })

  it('leaves a name, a slug and a short id as they are', () => {
    expect(shortIdentifier('local_operator')).toBe('local_operator')
    expect(shortIdentifier('u-admin-2')).toBe('u-admin-2')
    expect(shortIdentifier('abcdef12')).toBe('abcdef12')
    expect(shortIdentifier('')).toBe('')
  })

  it('does not shorten hex that is too long to be an identifier of this kind', () => {
    expect(shortIdentifier('a'.repeat(65))).toBe('a'.repeat(65))
  })
})
