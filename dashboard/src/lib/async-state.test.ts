import { describe, it, expect } from 'vitest'
import { createManagedAsyncResource, isAbortError } from './async-state'

describe('isAbortError', () => {
  it('detects AbortError', () => { expect(isAbortError(new DOMException('Aborted', 'AbortError'))).toBe(true) })
  it('returns false for regular Error', () => { expect(isAbortError(new Error('x'))).toBe(false) })
  it('returns false for non-Error', () => { expect(isAbortError('str')).toBe(false) })
  it('returns false for null', () => { expect(isAbortError(null)).toBe(false) })
  it('detects AbortError on non-Error throwables (browser DOMException shape)', () => {
    // fetch/AbortController aborts arrive as non-Error throwables on some
    // runtimes, whose only reliable marker is the name.
    const browserAbort = Object.create(null) as { name: string }
    browserAbort.name = 'AbortError'
    expect(isAbortError(browserAbort)).toBe(true)
    const plain = { name: 'other', message: 'nope' }
    expect(isAbortError(plain)).toBe(false)
  })
})

describe('managed read failure', () => {
  it('keeps the original typed failure separately from its display message', async () => {
    const resource = createManagedAsyncResource<string>()
    const failure = Object.assign(new Error('denied'), { status: 403 })
    await resource.load(async () => { throw failure })
    expect(resource.state.peek().error).toBe('denied')
    expect(resource.readError()).toBe(failure)
    resource.reset()
    expect(resource.readError()).toBeNull()
    await resource.load(async () => 'new owner')
    expect(resource.readError()).toBeNull()
  })

  it('does not publish a late non-AbortError from a retired read', async () => {
    const resource = createManagedAsyncResource<string>()
    let reject!: (error: Error) => void
    const pending = resource.load(() => new Promise<string>((_resolve, fail) => { reject = fail }))
    resource.reset()
    await resource.load(async () => 'current')
    reject(new Error('late refusal'))
    await pending
    expect(resource.state.peek()).toEqual({ data: 'current', loading: false, error: null })
    expect(resource.readError()).toBeNull()
  })

  it('settles loading=false when fn rejects with an external AbortError', async () => {
    const resource = createManagedAsyncResource<string>('cached')
    await resource.load(async () => {
      throw new DOMException('Upstream aborted', 'AbortError')
    })
    expect(resource.state.peek()).toEqual({ data: 'cached', loading: false, error: null })
    expect(resource.readError()).toBeNull()
  })
})
