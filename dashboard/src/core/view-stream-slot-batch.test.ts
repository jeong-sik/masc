import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { effect, signal } from '@preact/signals-react'
import { resetAuthStateForTests } from './auth'
import {
  acquireViewStream,
  activeViewStreamKey,
  releaseAllViewStreams,
  viewStreamPaused,
} from './view-stream-slot'

function setDocumentHidden(hidden: boolean): void {
  Object.defineProperty(document, 'hidden', { configurable: true, value: hidden })
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    value: hidden ? 'hidden' : 'visible',
  })
  document.dispatchEvent(new Event('visibilitychange'))
}

describe('core/view-stream-slot signal batching', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    releaseAllViewStreams()
    setDocumentHidden(false)
  })

  afterEach(() => {
    releaseAllViewStreams()
    setDocumentHidden(false)
    resetAuthStateForTests()
  })

  it('batches visibility pause/resume and slot switch/release with connector signals into a single flush', () => {
    const streamStatus = signal<'idle' | 'connecting' | 'paused' | 'stopped'>('idle')
    const snapshots: string[] = []
    const dispose = effect(() => {
      snapshots.push(
        `${activeViewStreamKey.value ?? 'none'}:${viewStreamPaused.value ? 'paused' : 'live'}:${streamStatus.value}`,
      )
    })
    expect(snapshots).toEqual(['none:live:idle'])

    const h1 = acquireViewStream('logs:a', () => {
      streamStatus.value = 'connecting'
      return () => {
        streamStatus.value = 'paused'
      }
    })
    // Key + connect() flush together in 1 frame
    expect(snapshots).toEqual(['none:live:idle', 'logs:a:live:connecting'])

    // Visibility hide batches cleanup() + viewStreamPaused=true in 1 frame
    setDocumentHidden(true)
    expect(snapshots).toEqual([
      'none:live:idle',
      'logs:a:live:connecting',
      'logs:a:paused:paused',
    ])

    // Visibility resume batches viewStreamPaused=false + connect() in 1 frame
    setDocumentHidden(false)
    expect(snapshots).toEqual([
      'none:live:idle',
      'logs:a:live:connecting',
      'logs:a:paused:paused',
      'logs:a:live:connecting',
    ])

    // Preempting slot batches prior cleanup + new key + new connect in 1 frame
    const h2 = acquireViewStream('logs:b', () => {
      streamStatus.value = 'connecting'
      return () => {
        streamStatus.value = 'stopped'
      }
    })
    expect(snapshots).toEqual([
      'none:live:idle',
      'logs:a:live:connecting',
      'logs:a:paused:paused',
      'logs:a:live:connecting',
      'logs:b:live:connecting',
    ])

    // Release batches cleanup + key=null in 1 frame
    h2.release()
    expect(snapshots).toEqual([
      'none:live:idle',
      'logs:a:live:connecting',
      'logs:a:paused:paused',
      'logs:a:live:connecting',
      'logs:b:live:connecting',
      'none:live:stopped',
    ])

    h1.release()
    dispose()
  })
})
