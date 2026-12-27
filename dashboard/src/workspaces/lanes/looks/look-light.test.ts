import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Thing } from '../../../flow-views/look'
import { createPointerLight } from './look-light'

const A: Thing = { kind: 'keeper', id: 'a' }
const B: Thing = { kind: 'flow', id: 'b' }

describe('the light of the pointer', () => {
  beforeEach(() => { vi.useFakeTimers() })
  afterEach(() => { vi.useRealTimers() })

  it('leaves the picture alone while the pointer passes over it, however long the way is', () => {
    const light = createPointerLight()
    light.move(0, 0)
    light.point(A)
    for (let x = 20; x <= 600; x += 20) { light.move(x, 0); vi.advanceTimersByTime(16) }
    light.point(B)
    for (let x = 620; x <= 900; x += 20) { light.move(x, 0); vi.advanceTimersByTime(16) }
    expect(light.on.value).toBeNull()
    light.point(null)
    vi.advanceTimersByTime(1000)
    expect(light.on.value).toBeNull()
  })

  it('lights what the pointer rests on, goes on to the next at once, and stays while the pointer crosses a gap', () => {
    const light = createPointerLight()
    light.point(A)
    vi.advanceTimersByTime(60)
    expect(light.on.value).toBeNull()
    light.move(6, 3)
    vi.advanceTimersByTime(40)
    expect(light.on.value).toEqual(A)
    light.point(B)
    expect(light.on.value).toEqual(B)
    light.point(null)
    vi.advanceTimersByTime(300)
    light.point(A)
    expect(light.on.value).toEqual(A)
    light.point(null)
    vi.advanceTimersByTime(410)
    expect(light.on.value).toBeNull()
  })

  it('waits for nothing while the button is down', () => {
    const light = createPointerLight()
    light.point(A)
    light.press()
    expect(light.on.value).toEqual(A)
    light.point(null)
    vi.advanceTimersByTime(410)
    light.point(B)
    expect(light.on.value).toEqual(B)
    light.release()
    light.point(null)
    vi.advanceTimersByTime(410)
    light.point(A)
    expect(light.on.value).toBeNull()
  })

  it('goes out over a pointer that was left lying, and comes back when it moves', () => {
    const light = createPointerLight()
    light.point(A)
    vi.advanceTimersByTime(100)
    expect(light.on.value).toEqual(A)
    vi.advanceTimersByTime(60_000)
    expect(light.on.value).toBeNull()
    light.move(1, 1)
    vi.advanceTimersByTime(100)
    expect(light.on.value).toEqual(A)
  })
})
