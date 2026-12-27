import { useEffect, useMemo, useRef, useState } from 'react'
import type { LineDiffChunk } from './types'
import { computeMarkdownLineDiff } from './wiki-diff'
import type { WikiComparisonRequest } from './wiki-diff-worker'

interface Comparison {
  readonly request: WikiComparisonRequest
  readonly changes: readonly LineDiffChunk[]
}

export function useWikiComparison(server: string | undefined, draft: string) {
  const request = useMemo(() => server === undefined || server === draft ? null : { server, draft }, [server, draft])
  const [answer, setAnswer] = useState<Comparison | null>(null)
  const [local, setLocal] = useState(() => typeof Worker !== 'function')
  const submit = useRef<((input: WikiComparisonRequest | null) => void) | null>(null)

  useEffect(() => {
    if (local) return
    let worker: Worker
    try {
      worker = new Worker(new URL('./wiki-diff-worker.ts', import.meta.url), { type: 'module' })
    } catch {
      setLocal(true)
      return
    }
    // One pair is in the worker. Edits replace the waiting pair instead of
    // queuing a comparison for every keystroke.
    let running: WikiComparisonRequest | null = null
    let waiting: WikiComparisonRequest | null = null
    let frame: number | null = null
    const cancelDraw = () => {
      if (frame === null) return
      cancelAnimationFrame(frame)
      frame = null
    }
    let closed = false
    const close = () => {
      if (closed) return
      closed = true
      submit.current = null
      cancelDraw()
      worker.terminate()
    }
    const unavailable = () => {
      if (closed) return
      close()
      setLocal(true)
    }
    const compare = (input: WikiComparisonRequest | null) => {
      cancelDraw()
      if (running) {
        waiting = input
      } else if (input) {
        running = input
        try {
          worker.postMessage(input)
        } catch {
          unavailable()
        }
      }
    }
    worker.onerror = event => {
      event.preventDefault()
      unavailable()
    }
    worker.onmessageerror = unavailable
    worker.onmessage = ({ data }: MessageEvent<readonly LineDiffChunk[]>) => {
      if (closed || !running) return
      const completed = running
      running = null
      if (waiting) {
        const next = waiting
        waiting = null
        compare(next)
      } else {
        // Only draw if this pair is still current at the next paint.
        frame = requestAnimationFrame(() => {
          frame = null
          setAnswer({ request: completed, changes: data })
        })
      }
    }
    submit.current = compare
    return close
  }, [local])

  useEffect(() => { submit.current?.(request) }, [request])

  // A late reply can arrive between a render and its effect. Only the
  // comparison for this pair can be shown or used to retry the write.
  const changes = useMemo(() => {
    if (!request) return []
    if (local) return computeMarkdownLineDiff(request.server, request.draft)
    return answer?.request === request ? answer.changes : null
  }, [request, local, answer])
  return { changes, local }
}
