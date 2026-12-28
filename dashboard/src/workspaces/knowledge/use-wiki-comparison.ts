import { useEffect, useMemo, useRef, useState } from 'react'
import { computeMarkdownLineDiff, type LineDiffChunk } from './wiki-diff'
import type { WikiComparisonRequest } from './wiki-diff-worker'

interface Comparison {
  readonly request: WikiComparisonRequest
  readonly changes: readonly LineDiffChunk[]
}

// A final LF belongs to the preceding line, including when it ends a CRLF.
function hasMoreThanOneLine(text: string) {
  const end = text.indexOf('\n')
  return end !== -1 && end < text.length - 1
}

export function useWikiComparison(server: string | undefined, draft: string) {
  const request = useMemo(() => server === undefined || server === draft ? null : { server, draft }, [server, draft])
  const [answer, setAnswer] = useState<Comparison | null>(null)
  const [unavailable, setUnavailable] = useState(() => typeof Worker !== 'function')
  // With at most one line on either side there is no alignment to search for.
  // Compare during this render so saving does not wait for a worker or a paint.
  const multiline = useMemo(() => request !== null
    && (hasMoreThanOneLine(request.server) || hasMoreThanOneLine(request.draft)), [request])
  const background = multiline && !unavailable
  const submit = useRef<((input: WikiComparisonRequest) => void) | null>(null)

  useEffect(() => {
    if (!background) return
    let worker: Worker
    try {
      worker = new Worker(new URL('./wiki-diff-worker.ts', import.meta.url), { type: 'module' })
    } catch {
      setUnavailable(true)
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
    const failed = () => {
      if (closed) return
      close()
      setUnavailable(true)
    }
    const compare = (input: WikiComparisonRequest) => {
      cancelDraw()
      if (running) {
        waiting = input
      } else {
        running = input
        try {
          worker.postMessage(input)
        } catch {
          failed()
        }
      }
    }
    worker.onerror = event => {
      event.preventDefault()
      failed()
    }
    worker.onmessageerror = failed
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
  }, [background])

  useEffect(() => {
    if (background && request) submit.current?.(request)
  }, [background, request])

  // A late reply can arrive between a render and its effect. Only the
  // comparison for this pair can be shown or used to retry the write.
  const changes = useMemo(() => {
    if (!request) return []
    if (!background) return computeMarkdownLineDiff(request.server, request.draft)
    return answer?.request === request ? answer.changes : null
  }, [request, background, answer])
  return { changes, local: multiline && unavailable }
}
