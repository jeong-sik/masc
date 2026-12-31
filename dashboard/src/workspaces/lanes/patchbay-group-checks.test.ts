// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { GROUP_CHECKS_TEXT, PatchbayGroupChecks, type PatchbayGroupChecksProps } from './patchbay-group-checks'
import type {
  PatchbayCheckRun,
  PatchbayCheckRunEnding,
  PatchbayCheckRunProgress,
  PatchbayCheckRuns,
  PatchbayGroupCheck,
} from '../../patchbay/patchbay-model'
import type { CancelCheckRunOutcome } from '../../patchbay/patchbay-relay'

const NOW = 1_700_000_600

const READY: PatchbayGroupCheck = {
  name: 'page',
  runner: 'web-checker',
  harnessSha256: 'a'.repeat(64),
  timeoutSec: 600,
  argv: ['sh', 'harness/check.sh'],
  steps: ['render', 'text-overlap'],
}

const AS_SHIPPED: PatchbayGroupCheck = { ...READY, name: 'links', runner: null, harnessSha256: null, timeoutSec: null }

function listing(runs: readonly PatchbayCheckRun[]): PatchbayCheckRuns {
  return { kind: 'listing', runs, unreadableRows: 0, endVerified: true }
}

function run(id: string, status: PatchbayCheckRun['status']): PatchbayCheckRun {
  return {
    id,
    check: 'page',
    keeper: 'keeper-a',
    task: 'task-7',
    runner: 'web-checker',
    artifacts: ['index.html'],
    startedAt: NOW - 180,
    timeoutSec: 600,
    status,
  }
}

function ended(
  secondsAgo: number,
  ending: PatchbayCheckRunEnding,
  failedSteps: readonly string[] = [],
  progress: PatchbayCheckRunProgress | null = null,
): PatchbayCheckRun['status'] {
  return { kind: 'ended', endedAt: NOW - secondsAgo, ending, failedSteps, progress, sentence: 's' }
}

describe('PatchbayGroupChecks', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    cleanup()
    container.remove()
  })

  async function mount(props: Partial<PatchbayGroupChecksProps> = {}) {
    const full: PatchbayGroupChecksProps = {
      groupTitle: 'Page desk',
      checks: [READY],
      runs: listing([]),
      nowSec: NOW,
      cancel: null,
      ...props,
    }
    let show: (ui: ReturnType<typeof h>) => void = () => {}
    await act(async () => {
      show = render(h(PatchbayGroupChecks, full), { container }).rerender
    })
    return async (next: Partial<PatchbayGroupChecksProps>) => {
      await act(async () => {
        show(h(PatchbayGroupChecks, { ...full, ...next }))
      })
    }
  }

  /** A line's fields, each as the reader sees it, in order. */
  const text = (testId: string) => {
    const line = container.querySelector(`[data-testid="${testId}"]`)
    if (line === null) return undefined
    return Array.from(line.children, (field) => (field.textContent ?? '').replace(/\s+/g, ' ').trim()).join(' ')
  }

  it('says which fields a definition leaves out, since a start of it is refused until they are set', async () => {
    await mount({ checks: [READY, AS_SHIPPED] })
    expect(container.querySelector('[data-testid="pb-group-check-page"]')?.getAttribute('data-unset')).toBe('false')
    expect(text('pb-group-check-page')).toBe('page 상자 web-checker 하네스 aaaaaaaaaaaa 한도 10분 단계 render, text-overlap')
    expect(container.querySelector('[data-testid="pb-group-check-links"]')?.getAttribute('data-unset')).toBe('true')
    expect(text('pb-group-check-links')).toBe(
      `links ${GROUP_CHECKS_TEXT.runnerUnset} ${GROUP_CHECKS_TEXT.harnessUnset} ${GROUP_CHECKS_TEXT.timeoutUnset} `
      + `단계 render, text-overlap ${GROUP_CHECKS_TEXT.unsetNote}`,
    )
  })

  it('shows when a running run started, who asked a run to stop, and which endings are no verdict', async () => {
    await mount({
      runs: {
        kind: 'listing',
        unreadableRows: 2,
        endVerified: false,
        runs: [
          run('live', { kind: 'running', stopRequestedBy: null }),
          run('stopping', { kind: 'running', stopRequestedBy: 'KEEPER' }),
          run('failed', ended(60, 'FAILED', ['render'], 'FIRST')),
          run('cut', ended(30, 'INTERRUPTED')),
        ],
      },
    })
    expect(text('pb-group-check-run-live')).toBe('page keeper-a · task-7 도는 중 · 3분 전 시작')
    expect(text('pb-group-check-run-stopping')).toBe('page keeper-a · task-7 끊는 중 · Keeper 요청 · 3분 전 시작')
    expect(text('pb-group-check-run-failed')).toBe('page keeper-a · task-7 실패 · render 1분 전')
    expect(text('pb-group-check-run-cut')).toBe('page keeper-a · task-7 판정 아님 · 끝이 기록되지 않음 30초 전')
    expect(container.querySelector('[data-testid="pb-group-check-runs-unreadable"]')?.textContent?.trim())
      .toBe('검사 기록 2줄을 읽지 못했습니다. 그 줄의 실행은 목록에 없습니다.')
    expect(container.querySelector('[data-testid="pb-group-check-runs-end-unverified"]')?.textContent?.trim())
      .toBe(GROUP_CHECKS_TEXT.endUnverified)
    expect(container.querySelector('button')).toBeNull()
  })

  it('says what a failure is beside the failures before it, and why a run stopped', async () => {
    await mount({
      runs: listing([
        run('shrunk', ended(60, 'FAILED', ['render'], 'SHRUNK')),
        run('unread', ended(60, 'FAILED', ['render'], 'UNREAD')),
        run('not-shrinking', ended(60, 'STOPPED', ['render', 'text-overlap'], 'NOT_SHRINKING')),
        run('by-check', ended(60, 'STOPPED')),
      ]),
    })
    expect(text('pb-group-check-run-shrunk')).toBe('page keeper-a · task-7 실패 · render · 앞 실패보다 줄어듦 1분 전')
    expect(text('pb-group-check-run-unread')).toBe('page keeper-a · task-7 실패 · render · 진척 모름 1분 전')
    expect(text('pb-group-check-run-not-shrinking'))
      .toBe('page keeper-a · task-7 멈춤 · render, text-overlap · 앞 실패보다 줄지 않음 1분 전')
    expect(text('pb-group-check-run-by-check')).toBe('page keeper-a · task-7 멈춤 1분 전')
  })

  it('lets the operator stop a running run and keeps the request on screen until the server shows it', async () => {
    let answer: (outcome: CancelCheckRunOutcome) => void = () => {}
    const cancel = vi.fn((_runId: string) => new Promise<Result<CancelCheckRunOutcome, ApiError>>((resolve) => {
      answer = (outcome) => resolve(ok(outcome))
    }))
    const live = run('live', { kind: 'running', stopRequestedBy: null })
    const show = await mount({ cancel, runs: listing([live]) })
    const stop = container.querySelector<HTMLButtonElement>('[data-testid="pb-group-check-run-stop-live"]')
    expect(stop?.getAttribute('aria-label')).toBe('Page desk의 page 검사 끊기 · keeper-a · task-7')
    expect(container.querySelector('[data-testid="pb-group-check-run-request-live"]')?.textContent).toBe('')
    await act(async () => {
      fireEvent.click(stop!)
    })
    expect(cancel).toHaveBeenCalledWith('live')
    expect(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-group-check-run-request-live"]')?.textContent)
      .toBe(GROUP_CHECKS_TEXT.stopping)
    await act(async () => {
      answer('stop_requested')
    })
    expect(container.querySelector('[data-testid="pb-group-check-run-request-live"]')?.textContent)
      .toBe(GROUP_CHECKS_TEXT.stopSent)

    await show({ cancel, runs: listing([{ ...live, status: { kind: 'running', stopRequestedBy: 'OPERATOR' } }]) })
    expect(text('pb-group-check-run-live')).toBe('page keeper-a · task-7 끊는 중 · 운영자 요청 · 3분 전 시작')
  })

  it('says when the run had already ended and does not offer the stop again', async () => {
    const cancel = vi.fn(async (_runId: string) => ok('already_ended' as const))
    await mount({ cancel, runs: listing([run('live', { kind: 'running', stopRequestedBy: null })]) })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')!)
    })
    expect(container.querySelector('[data-testid="pb-group-check-run-request-live"]')?.textContent)
      .toBe(GROUP_CHECKS_TEXT.alreadyEnded)
    expect(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')).toBeNull()
  })

  it('offers the stop again when the request did not reach the server', async () => {
    const offline: ApiError = { kind: 'network', status: null, code: null, message: 'offline', retryable: true }
    const cancel = vi.fn<(runId: string) => Promise<Result<CancelCheckRunOutcome, ApiError>>>()
      .mockImplementationOnce(async () => err(offline))
      .mockImplementationOnce(async () => {
        throw new Error('transport threw')
      })
    await mount({ cancel, runs: listing([run('live', { kind: 'running', stopRequestedBy: null })]) })
    const note = () => container.querySelector('[data-testid="pb-group-check-run-request-live"]')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')!)
    })
    expect(note()?.textContent).toBe('끊지 못했습니다: offline')
    expect(note()?.getAttribute('data-tone')).toBe('err')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')!)
    })
    expect(note()?.textContent).toBe('끊지 못했습니다: transport threw')
    expect(container.querySelector('[data-testid="pb-group-check-run-stop-live"]')).not.toBeNull()
  })

  it('says the server reads no runs instead of listing none', async () => {
    await mount({ runs: { kind: 'unavailable', reason: 'check_runs_unavailable: this server has no check run service' } })
    expect(container.textContent).toContain(GROUP_CHECKS_TEXT.unavailable)
    expect(container.textContent).not.toContain(GROUP_CHECKS_TEXT.noRuns)
  })

  it('blocks same-tick double-click on stop and ignores settlement after unmount', async () => {
    let settle!: (res: Result<CancelCheckRunOutcome, ApiError>) => void
    const cancel = vi.fn((_runId: string) => new Promise<Result<CancelCheckRunOutcome, ApiError>>((resolve) => {
      settle = resolve
    }))
    const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {})
    const view = render(h(PatchbayGroupChecks, {
      groupTitle: 'Page desk',
      checks: [READY],
      runs: listing([run('live', { kind: 'running', stopRequestedBy: null })]),
      nowSec: NOW,
      cancel,
    }), { container })

    try {
      const stopBtn = container.querySelector<HTMLButtonElement>('[data-testid="pb-group-check-run-stop-live"]')!
      // Two synchronous clicks in the same tick must fire cancel only once
      act(() => {
        stopBtn.click()
        stopBtn.click()
      })
      expect(cancel).toHaveBeenCalledTimes(1)

      // Unmount while cancel is pending -> settling produces zero post-unmount state writes / errors
      view.unmount()
      await act(async () => {
        settle(ok('stop_requested'))
        await Promise.resolve()
      })
      expect(errorSpy).not.toHaveBeenCalled()
    } finally {
      errorSpy.mockRestore()
    }
  })
})
