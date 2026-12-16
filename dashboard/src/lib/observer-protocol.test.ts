import { describe, expect, it } from 'vitest'
import { readObserverCursor } from './observer-protocol'

describe('lib/observer-protocol readObserverCursor', () => {
  it('reads the header pair a stream request sends back, and nothing else', () => {
    const read = (pairs: [string, string][]) => readObserverCursor(new Headers(pairs))
    expect(read([['x-masc-sse-instance-id', 'run-1.7'], ['last-event-id', '41']]))
      .toEqual({ instance: 'run-1.7', id: '41' })
    expect(read([['x-masc-sse-instance-id', 'run-1.7']])).toBeNull()
    expect(read([['last-event-id', '41']])).toBeNull()
    expect(read([['x-masc-sse-instance-id', 'run-1.7'], ['last-event-id', '4a']])).toBeNull()
    expect(read([
      ['x-masc-sse-instance-id', 'run-1.7'],
      ['x-masc-sse-instance-id', 'run-1.8'],
      ['last-event-id', '41'],
    ])).toBeNull()
  })
})
