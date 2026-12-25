import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createFaces } from './faces'

const reads = new Map<string, (src: string | null) => void>()
let reconnected: () => void = () => {}
vi.mock('../../../lib/portrait-cache', () => ({
  loadAuthenticatedPortrait: (url: string) => new Promise<string | null>((resolve) => { reads.set(url, resolve) }),
  useAuthenticatedPortrait: () => null,
}))
vi.mock('../../../core/observer', () => ({
  subscribeObserverReconnect: (listener: () => void) => { reconnected = listener; return () => {} },
}))

class LoadedImage {
  onload: (() => void) | null = null
  onerror: (() => void) | null = null
  set src(_: string) { queueMicrotask(() => this.onload?.()) }
}

const readOf = (keeper: string) => [...reads.keys()].filter((url) => url.includes(`/${keeper}/`))
const settle = () => new Promise((resolve) => { setTimeout(resolve, 0) })
const answer = async (keeper: string, src: string | null) => {
  const [url] = readOf(keeper)
  if (url === undefined) throw new Error(`${keeper} was not read`)
  const done = reads.get(url)
  reads.delete(url)
  done?.(src)
  await settle()
}

describe('createFaces', () => {
  const ends = new AbortController()
  beforeEach(() => { reads.clear(); vi.stubGlobal('Image', LoadedImage) })
  afterEach(() => { vi.unstubAllGlobals() })

  it('reads a face once however often it is asked for, and the next one when a read ends', async () => {
    const faces = createFaces(ends.signal)
    const names = Array.from({ length: 9 }, (_, i) => `keeper-${i}`)
    for (let drawing = 0; drawing < 3; drawing += 1) names.forEach(faces.want)
    const running = reads.size
    expect(running).toBeLessThan(names.length)
    await answer('keeper-0', 'blob:0')
    expect(faces.loaded.value.has('keeper-0')).toBe(true)
    expect(reads.size).toBe(running)
    faces.want('keeper-0')
    expect(readOf('keeper-0')).toEqual([])
  })

  it('asks again for a face that could not be read only after the server is back', async () => {
    const faces = createFaces(ends.signal)
    faces.want('lost')
    await answer('lost', null)
    faces.want('lost')
    expect(readOf('lost')).toEqual([])
    reconnected()
    faces.want('lost')
    expect(readOf('lost')).not.toEqual([])
  })
})
