/**
 * A group's checks on its rack card: the definitions the group file holds and the runs the server read.
 *
 * A definition says which of the fields a run needs the file leaves out: the checker box, the harness bundle,
 * the time limit. A template leaves them for the operator, and a member's start of that check is refused
 * until they are set.
 * A running run says when it started and, once someone asked it to stop, who asked. A run asked to stop runs
 * until its box stops it, so the card keeps showing it as running.
 * An ended run says how it ended. Only 통과, 실패 and 멈춤 are verdicts; every other ending reads 판정 아님.
 * A failure after the first also says what its steps are beside the last failure: fewer, not fewer, or not
 * compared because the server could not read the runs before it.
 * The server announces the patchbay when a run starts, is asked to stop or ends, and the rack rereads, so the
 * card follows the runs without a timer of its own.
 */

import { useEffect, useRef, useState } from 'react'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import {
  formatRelativeTimeKo,
  type PatchbayCheckRun,
  type PatchbayCheckRunCanceller,
  type PatchbayCheckRunEnding,
  type PatchbayCheckRunProgress,
  type PatchbayCheckRuns,
  type PatchbayGroupCheck,
} from '../../patchbay/patchbay-model'
import type { CancelCheckRunOutcome } from '../../patchbay/patchbay-relay'
import './patchbay-group-checks.css'

/** The leading characters of a harness address shown on the card. The full address is in the tooltip. */
const HARNESS_SHOWN_CHARS = 12

export const GROUP_CHECKS_TEXT = {
  region: '검사',
  runnerUnset: '상자 미지정',
  harnessUnset: '하네스 미지정',
  timeoutUnset: '한도 미지정',
  unsetNote: '빠진 칸을 채우기 전에는 이 검사가 시작되지 않습니다.',
  noRuns: '아직 실행한 검사가 없습니다.',
  unavailable: '이 서버는 검사 실행을 읽지 못합니다.',
  endUnverified: '검사 기록의 끝을 확인하지 못했습니다. 가장 최근 실행이 목록에 없을 수 있습니다.',
  stop: '끊기',
  stopping: '끊기 요청을 보내는 중입니다.',
  stopSent: '끊기를 요청했습니다.',
  alreadyEnded: '이미 끝난 실행입니다.',
  unknownRun: '이 서버가 모르는 실행입니다.',
} as const

type Tone = 'ok' | 'info' | 'warn' | 'err' | 'muted'

function progressText(progress: PatchbayCheckRunProgress): string | null {
  switch (progress) {
    case 'FIRST':
      return null
    case 'SHRUNK':
      return '앞 실패보다 줄어듦'
    case 'NOT_SHRINKING':
      return '앞 실패보다 줄지 않음'
    case 'UNREAD':
      return '진척 모름'
  }
}

function failureText(
  verdict: string,
  failedSteps: readonly string[],
  progress: PatchbayCheckRunProgress | null,
): string {
  return [
    verdict,
    failedSteps.length === 0 ? null : failedSteps.join(', '),
    progress === null ? null : progressText(progress),
  ].filter((part) => part !== null).join(' · ')
}

/** What an ending says on the card, and in which tone. Verdicts are the first three. */
export function checkRunEndingText(
  ending: PatchbayCheckRunEnding,
  failedSteps: readonly string[],
  progress: PatchbayCheckRunProgress | null,
): readonly [string, Tone] {
  switch (ending) {
    case 'PASSED':
      return ['통과', 'ok']
    case 'FAILED':
      return [failureText('실패', failedSteps, progress), 'err']
    case 'STOPPED':
      return [failureText('멈춤', failedSteps, progress), 'err']
    case 'NO_VERDICT':
      return ['판정 아님 · 마지막 줄이 판정이 아님', 'warn']
    case 'TIMED_OUT':
      return ['판정 아님 · 한도 지남', 'warn']
    case 'BOX_FAILED':
      return ['판정 아님 · 검사 상자 실패', 'warn']
    case 'COMMAND_UNREACHED':
      return ['판정 아님 · 결과를 받지 못함', 'warn']
    case 'CANCELLED_BY_KEEPER':
      return ['판정 아님 · Keeper가 끊음', 'muted']
    case 'CANCELLED_BY_OPERATOR':
      return ['판정 아님 · 운영자가 끊음', 'muted']
    case 'INTERRUPTED':
      return ['판정 아님 · 끝이 기록되지 않음', 'warn']
    case 'RUN_RAISED':
      return ['판정 아님 · masc 오류', 'warn']
  }
}

function runningText(stopRequestedBy: PatchbayCheckRunCanceller | null, started: string): readonly [string, Tone] {
  switch (stopRequestedBy) {
    case null:
      return [`도는 중 · ${started} 시작`, 'info']
    case 'OPERATOR':
      return [`끊는 중 · 운영자 요청 · ${started} 시작`, 'warn']
    case 'KEEPER':
      return [`끊는 중 · Keeper 요청 · ${started} 시작`, 'warn']
  }
}

/** What a run's status says on the card, and in which tone. */
export function checkRunStatusText(run: PatchbayCheckRun, nowSec: number): readonly [string, Tone] {
  const status = run.status
  switch (status.kind) {
    case 'running':
      return runningText(status.stopRequestedBy, formatRelativeTimeKo(run.startedAt, nowSec) ?? '')
    case 'ended':
      return checkRunEndingText(status.ending, status.failedSteps, status.progress)
  }
}

export function unreadableRowsText(rows: number): string {
  return `검사 기록 ${rows}줄을 읽지 못했습니다. 그 줄의 실행은 목록에 없습니다.`
}

function cancelFailedText(message: string): string {
  return `끊지 못했습니다: ${message}`
}

function seconds(n: number): string {
  return n % 60 === 0 ? `${n / 60}분` : `${n}초`
}

/** What a run's line says on hover: the sentence its Keeper read when it ended, or while it runs the submitted
 *  paths and the time limit. The sentence and the paths are left out when the reader may not read that Keeper. */
function runTitle(run: PatchbayCheckRun): string | undefined {
  if (run.status.kind === 'ended') return run.status.sentence ?? undefined
  const limit = `한도 ${seconds(run.timeoutSec)}`
  return run.artifacts === null ? limit : `${run.artifacts.join(', ')} · ${limit}`
}

/** A stop request this reader sent, until the server's read of the run shows it. A request that did not
 *  reach the server can be sent again. The server's other answers say this run cannot be stopped, so a
 *  second request would get the same answer. */
type StopRequest =
  | { readonly phase: 'sending' }
  | { readonly phase: 'sent' }
  | { readonly phase: 'answered'; readonly note: string }
  | { readonly phase: 'failed'; readonly note: string }

function requestNote(request: StopRequest | undefined): string {
  if (request === undefined) return ''
  switch (request.phase) {
    case 'sending':
      return GROUP_CHECKS_TEXT.stopping
    case 'sent':
      return GROUP_CHECKS_TEXT.stopSent
    case 'answered':
      return request.note
    case 'failed':
      return request.note
  }
}

export interface PatchbayGroupChecksProps {
  readonly groupTitle: string
  readonly checks: readonly PatchbayGroupCheck[]
  readonly runs: PatchbayCheckRuns
  readonly nowSec: number
  /** Present when the reader may stop any run: the operator. */
  readonly cancel: ((runId: string) => Promise<Result<CancelCheckRunOutcome, ApiError>>) | null
}

export function PatchbayGroupChecks(props: PatchbayGroupChecksProps) {
  const [requests, setRequests] = useState<ReadonlyMap<string, StopRequest>>(new Map())
  const sendingRunsRef = useRef<Set<string>>(new Set())
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const setRequest = (runId: string, request: StopRequest) => {
    if (!mountedRef.current) return
    setRequests((prev) => new Map(prev).set(runId, request))
  }

  const stop = async (runId: string) => {
    const cancel = props.cancel
    if (cancel === null || sendingRunsRef.current.has(runId)) return
    sendingRunsRef.current.add(runId)
    setRequest(runId, { phase: 'sending' })
    try {
      const res = await cancel(runId)
      if (!mountedRef.current) return
      if (!res.ok) {
        setRequest(runId, { phase: 'failed', note: cancelFailedText(res.error.message) })
        return
      }
      switch (res.value) {
        case 'stop_requested':
          setRequest(runId, { phase: 'sent' })
          return
        case 'already_ended':
          setRequest(runId, { phase: 'answered', note: GROUP_CHECKS_TEXT.alreadyEnded })
          return
        case 'unknown_run':
          setRequest(runId, { phase: 'answered', note: GROUP_CHECKS_TEXT.unknownRun })
          return
      }
    } catch (error: unknown) {
      if (!mountedRef.current) return
      setRequest(runId, {
        phase: 'failed',
        note: cancelFailedText(error instanceof Error ? error.message : String(error)),
      })
    } finally {
      sendingRunsRef.current.delete(runId)
    }
  }

  const definitions = props.checks.map((check) => {
    const unset = check.runner === null || check.harnessSha256 === null || check.timeoutSec === null
    return html`
      <li
        key=${check.name}
        className="pb-group-check"
        data-testid=${`pb-group-check-${check.name}`}
        data-unset=${unset ? 'true' : 'false'}
        title=${check.argv.join(' ')}
      >
        <span className="pb-group-check-name">${check.name}</span>
        ${check.runner === null
          ? html`<span className="pb-group-check-field" data-tone="warn">${GROUP_CHECKS_TEXT.runnerUnset}</span>`
          : html`<span className="pb-group-check-field">상자 ${check.runner}</span>`}
        ${check.harnessSha256 === null
          ? html`<span className="pb-group-check-field" data-tone="warn">${GROUP_CHECKS_TEXT.harnessUnset}</span>`
          : html`
            <span className="pb-group-check-field" title=${check.harnessSha256}>
              하네스 ${check.harnessSha256.slice(0, HARNESS_SHOWN_CHARS)}
            </span>
          `}
        ${check.timeoutSec === null
          ? html`<span className="pb-group-check-field" data-tone="warn">${GROUP_CHECKS_TEXT.timeoutUnset}</span>`
          : html`<span className="pb-group-check-field">한도 ${seconds(check.timeoutSec)}</span>`}
        ${check.steps.length > 0 && html`
          <span className="pb-group-check-steps">단계 ${check.steps.join(', ')}</span>
        `}
        ${unset && html`<span className="pb-group-check-note" data-tone="warn">${GROUP_CHECKS_TEXT.unsetNote}</span>`}
      </li>
    `
  })

  const runs = (() => {
    switch (props.runs.kind) {
      case 'unavailable':
        return html`
          <p className="pb-group-checks-note" role="status" title=${props.runs.reason}>${GROUP_CHECKS_TEXT.unavailable}</p>
        `
      case 'listing': {
        const listing = props.runs
        return html`
          ${!listing.endVerified && html`
            <p className="pb-group-checks-note" role="status" data-testid="pb-group-check-runs-end-unverified">
              ${GROUP_CHECKS_TEXT.endUnverified}
            </p>
          `}
          ${listing.unreadableRows > 0 && html`
            <p className="pb-group-checks-note" role="status" data-testid="pb-group-check-runs-unreadable">
              ${unreadableRowsText(listing.unreadableRows)}
            </p>
          `}
          ${listing.runs.length === 0
            ? html`<p className="pb-group-checks-note">${GROUP_CHECKS_TEXT.noRuns}</p>`
            : html`
              <ol className="pb-group-check-runs">
                ${listing.runs.map((run) => {
                  const [text, tone] = checkRunStatusText(run, props.nowSec)
                  const request = requests.get(run.id)
                  const stoppable = props.cancel !== null
                    && run.status.kind === 'running'
                    && run.status.stopRequestedBy === null
                  const sendsAgain = request === undefined || request.phase === 'failed'
                  return html`
                    <li key=${run.id} className="pb-group-check-run" data-testid=${`pb-group-check-run-${run.id}`} title=${runTitle(run)}>
                      <span className="pb-group-check-run-check">${run.check}</span>
                      <span className="pb-group-check-run-who">${run.keeper} · ${run.task}</span>
                      <span className="pb-group-check-run-status" data-tone=${tone}>${text}</span>
                      ${run.status.kind === 'ended' && html`
                        <span className="pb-group-check-run-at">${formatRelativeTimeKo(run.status.endedAt, props.nowSec)}</span>
                      `}
                      ${stoppable && sendsAgain && html`
                        <button
                          type="button"
                          className="pb-btn pb-btn--sm"
                          data-testid=${`pb-group-check-run-stop-${run.id}`}
                          aria-label=${`${props.groupTitle}의 ${run.check} 검사 끊기 · ${run.keeper} · ${run.task}`}
                          onClick=${() => { void stop(run.id) }}
                        >
                          ${GROUP_CHECKS_TEXT.stop}
                        </button>
                      `}
                      ${stoppable && html`
                        <span
                          className="pb-group-check-run-request"
                          role="status"
                          data-testid=${`pb-group-check-run-request-${run.id}`}
                          data-tone=${request?.phase === 'failed' ? 'err' : undefined}
                        >${requestNote(request)}</span>
                      `}
                    </li>
                  `
                })}
              </ol>
            `}
        `
      }
    }
  })()

  return html`
    <section className="pb-group-checks" aria-label=${`${props.groupTitle} ${GROUP_CHECKS_TEXT.region}`} data-testid="pb-group-checks">
      <span className="pb-kicker">${GROUP_CHECKS_TEXT.region}</span>
      ${definitions.length > 0 && html`<ul className="pb-group-check-list">${definitions}</ul>`}
      ${runs}
    </section>
  `
}
