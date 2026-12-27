import { signal } from '@preact/signals-react'
import { currentSessionEpoch } from '../../core/auth'
import type { ArtifactShareState } from './types'

// Navigating to Wiki unmounts the whole Artifacts tab. Only the unanswered
// requests survive navigation. The document stays with its current reader.
const pending = signal<ReadonlySet<string>>(new Set())
const key = (id: string) => `${currentSessionEpoch()}:${id}`

export function sharePending(id: string): boolean {
  return pending.value.has(key(id))
}

export function beginShareRequest(id: string): (() => void) | null {
  const request = key(id)
  if (pending.peek().has(request)) return null
  pending.value = new Set(pending.peek()).add(request)
  return () => {
    const next = new Set(pending.peek())
    next.delete(request)
    pending.value = next
  }
}

interface Reader {
  readonly epoch: number
  readonly receive: (id: string, answer: ArtifactShareState) => void
  readonly reread: (id: string) => void
}

const readers = new Set<Reader>()

export function followShareRequests(reader: Reader): () => void {
  readers.add(reader)
  return () => { readers.delete(reader) }
}

export function reportShare(id: string, answer: ArtifactShareState): void {
  for (const reader of readers) {
    if (reader.epoch === currentSessionEpoch()) reader.receive(id, answer)
  }
}

export function rereadShare(id: string): void {
  for (const reader of readers) {
    if (reader.epoch === currentSessionEpoch()) reader.reread(id)
  }
}
