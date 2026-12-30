/**
 * What the reads behind a list came to, once that is not "answered in time", and the button that reads again.
 *
 * A list follows the server by itself, so the button stands here and in no toolbar. Put after the list, the strip
 * moves no row. A screen draws it in one place, whether there are rows or not: one that is drawn anew somewhere else
 * loses the focus of the person who pressed its button.
 */
import { useRef, useState, type ReactElement } from 'react'
import { READ_LATE_AFTER_MS, useStayedTrue } from '../../core/late-read'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { RefreshButton, useRefreshButton } from '../primitives/refresh-button'
import { InlineSpinner } from './inline-spinner'

export interface ListRead {
  readonly label: string
  readonly observation: Observed<unknown>
  /** `useLateRead` of the observation. */
  readonly late?: boolean
  /** The rows on screen are from an earlier read, whatever the cache says. The next one is told of only once it is slow. */
  readonly retained?: boolean
  /** The read answered, and said why this list could not be read. */
  readonly problem?: string | null
  /** Rows in the returned list that could not be decoded. */
  readonly unreadable?: number
}

interface Failure {
  readonly reason: string | undefined
  /** Rows of an earlier read are still on screen. */
  readonly earlier: boolean
}

function failureOf({ observation, retained = false, problem }: ListRead): Failure | null {
  switch (observation.kind) {
    case 'loading':
      return null
    case 'value':
      if (observation.refreshError) return { reason: observation.refreshError.message, earlier: true }
      return problem ? { reason: problem, earlier: false } : null
    case 'absent':
    case 'unreported':
      return { reason: observation.reason, earlier: retained }
    case 'failed':
      return { reason: observation.error.message, earlier: retained }
  }
}

/** The button stays under the person who pressed it: until the read ends, and then for as long as the focus is on it. */
function useReread(onReread: () => Promise<unknown>) {
  const strip = useRef<HTMLDivElement>(null)
  const presses = useRef(0)
  const [pressed, setPressed] = useState<'no' | 'reading' | 'read'>('no')
  const reread = async () => {
    presses.current += 1
    const press = presses.current
    setPressed('reading')
    try {
      await onReread()
    } finally {
      if (press === presses.current) setPressed(strip.current?.contains(document.activeElement) ? 'read' : 'no')
    }
  }
  return { strip, pressed, reread, onBlur: () => { if (pressed === 'read') setPressed('no') } }
}

/**
 * The button alone, for a screen whose parts say in their own place what could not be read. It stands while a read
 * has failed, while the first one stays out too long, or when the screen reports a delayed re-read.
 */
export function ReadAgain({ reads, late = false, onReread }: {
  readonly reads: readonly (Observed<unknown> | { readonly kind: 'failed' })[]
  /** The screen tells of a re-read that stays out. A press replaces the request that does not answer. */
  readonly late?: boolean
  readonly onReread: () => Promise<unknown>
}): ReactElement | null {
  const { strip, pressed, reread, onBlur } = useReread(onReread)
  const { button, busy } = useRefreshButton({ label: '다시 읽기', onRefresh: reread })
  const failed = reads.some((read) => read.kind === 'failed' || (read.kind === 'value' && read.refreshError !== undefined))
  const slow = useStayedTrue(reads.some((read) => read.kind === 'loading'), READ_LATE_AFTER_MS)
  if (!failed && !slow && !late && !busy && pressed === 'no') return null
  return html`
    <div ref=${strip} style=${{ display: 'flex' }} data-testid="read-again" onBlur=${onBlur}>
      ${button}
    </div>
  `
}

export function ReadState({ reads, onReread }: {
  readonly reads: readonly ListRead[]
  readonly onReread: () => Promise<unknown>
}): ReactElement | null {
  // Reads that failed alike, as all of them do while the server is down, are told of together.
  const failed = new Map<string, Failure & { readonly labels: string[] }>()
  const late: string[] = []
  const partial: string[] = []
  const reading: ListRead[] = []
  for (const read of reads) {
    if (read.observation.kind === 'value' && read.unreadable !== undefined && read.unreadable > 0) {
      partial.push(`${read.label} ${read.unreadable}건을 읽지 못했습니다.`)
    }
    const failure = failureOf(read)
    if (failure) {
      const key = JSON.stringify([failure.earlier, failure.reason])
      const alike = failed.get(key)
      if (alike) alike.labels.push(read.label)
      else failed.set(key, { ...failure, labels: [read.label] })
    }
    else if (read.observation.kind === 'loading') reading.push(read)
    else if (read.late || read.retained) late.push(read.label)
  }
  const { strip, pressed, reread, onBlur } = useReread(onReread)

  // A first read has no time limit of its own, so one that stays out is offered again.
  const slow = useStayedTrue(reading.length > 0, READ_LATE_AFTER_MS)
  const waiting = reading.filter((read) => slow || pressed === 'reading' || !read.retained).map((read) => read.label)
  const warning = partial.length > 0 || late.length > 0
  const quiet = failed.size === 0 && !warning && waiting.length === 0
  if (quiet && pressed === 'no') return null

  const tone = failed.size > 0 ? 'err' : warning ? 'warn' : 'info'
  return html`
    <div
      ref=${strip}
      className=${`read-state read-state--${tone}`}
      data-testid="read-state"
      onBlur=${onBlur}
    >
      <div className="read-state-words">
        ${[...failed].map(([key, { labels, reason, earlier }]) => html`
          <p key=${key} role="alert">
            ${labels.join(', ')} 조회 불가${earlier ? ' · 마지막 조회 결과' : ''}${reason ? ` · ${reason}` : ''}
          </p>
        `)}
        ${late.length > 0 && html`<p role="status">${late.join(', ')} · 마지막 조회 결과</p>`}
        ${partial.length > 0 && html`<p role="status">${partial.join(' ')}</p>`}
        ${waiting.length > 0 && html`<p role="status"><${InlineSpinner} size="xs" /> ${waiting.join(', ')} 불러오는 중…</p>`}
        ${quiet && pressed === 'read' && html`<p role="status">다시 읽었습니다.</p>`}
      </div>
      ${(failed.size > 0 || warning || slow || pressed !== 'no') && html`
        <${RefreshButton} label="다시 읽기" onRefresh=${reread} />
      `}
    </div>
  `
}
