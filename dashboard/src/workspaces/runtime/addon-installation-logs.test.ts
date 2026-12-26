// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import type { TimelineEntry } from '../infra/types'
import { AddonInstallationLogs } from './addon-installation-logs'

const readLogsSnapshot = vi.hoisted(() => vi.fn())
vi.mock('../infra/logs-read', () => ({ readLogsSnapshot }))

const snapshot = (entries: readonly TimelineEntry[], unreadableRows = 0) => ok({ entries, unreadableRows })

function row(seq: number, level: TimelineEntry['level'], message: string): TimelineEntry {
  return {
    id: `log:${seq}`,
    kind: 'LOG',
    seq,
    tsUnix: 1_797_388_000 + seq,
    level,
    source: 'structured',
    module: 'LaneAddon',
    keeper: null,
    turnId: null,
    message,
    details: {},
  }
}

/** jsdom queues the `toggle` event itself when `open` changes, as a browser does; one change, one event. */
async function setOpen(container: HTMLElement, open: boolean): Promise<void> {
  const details = container.querySelector<HTMLDetailsElement>('[data-testid="addon-installation-logs"]')!
  await act(async () => {
    details.open = open
    await new Promise((resolve) => setTimeout(resolve, 0))
  })
}

beforeEach(() => {
  readLogsSnapshot.mockReset()
})

afterEach(() => {
  cleanup()
})

describe('AddonInstallationLogs', () => {
  it('reads nothing while collapsed', () => {
    render(html`<${AddonInstallationLogs} installationId="radio" />`)
    expect(readLogsSnapshot).not.toHaveBeenCalled()
  })

  it('reads the installation once on open and lists the rows in the order the server sent', async () => {
    readLogsSnapshot.mockResolvedValue(snapshot([row(9, 'WARN', 'newest line'), row(8, 'INFO', 'older line')]))
    const { container } = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(container, true)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(1)
    expect(readLogsSnapshot.mock.calls[0]![0]).toEqual({ limit: 200, installation: 'radio' })
    const items = [...container.querySelectorAll('[data-testid="addon-installation-logs-rows"] li')]
    expect(items.map((li) => li.textContent)).toEqual([
      expect.stringContaining('newest line'),
      expect.stringContaining('older line'),
    ])
    expect(container.querySelector('summary')!.textContent).toContain('(2)')
  })

  it('separates worker output from host receipts by origin, without fetching another page', async () => {
    const worker = { ...row(3, 'WARN', 'action confirmed'), details: { stream: 'stderr', dropped_bytes: 12 } }
    const action = { ...row(2, 'INFO', 'worker started'), details: { event: 'action', outcome: 'confirmed' } }
    const host = row(1, 'ERROR', 'failed to start')
    readLogsSnapshot.mockResolvedValue(snapshot([worker, action, host]))
    const { container, getByRole, queryByText } = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(container, true)
    const filter = (name: string) => fireEvent.click(getByRole('button', { name }))
    filter('워커 출력')
    expect(queryByText(worker.message)).not.toBeNull()
    expect(queryByText('끝 12바이트 생략')).not.toBeNull()
    expect(queryByText(action.message)).toBeNull()
    filter('명령 결과')
    expect(queryByText(action.message)).not.toBeNull()
    expect(queryByText(worker.message)).toBeNull()
    filter('경고·오류')
    expect(queryByText(worker.message)).not.toBeNull()
    expect(queryByText(host.message)).not.toBeNull()
    expect(queryByText(action.message)).toBeNull()
    filter('전체')
    expect(queryByText(action.message)).not.toBeNull()
    expect(readLogsSnapshot).toHaveBeenCalledTimes(1)
  })

  it('keeps a replacement, its predecessor and installation events apart in a single read', async () => {
    const event = (seq: number, instance: string | null, message: string) => ({
      ...row(seq, seq === 3 ? 'WARN' : 'INFO', message),
      details: { installation_id: 'radio', instance_id: instance },
    })
    readLogsSnapshot.mockResolvedValue(snapshot([
      event(6, 'older', 'current'), event(5, null, 'configuration edited'),
      event(4, 'current', 'start'), event(3, 'other', 'stopped'),
      event(2, 'older', 'before restart'), event(1, 'current', 'created'),
    ]))
    const card = (id: string) => html`<${AddonInstallationLogs} installationId="radio" selectedInstanceId=${id} />`
    const view = render(card('current'))
    await setOpen(view.container, true)
    const sections = () => Array.from(view.getByTestId('addon-installation-logs-rows')
      .querySelectorAll<HTMLDetailsElement>('details'))
    const groups = () => sections().map(section => [
      section.dataset.instanceId, section.open, within(section).queryAllByRole('listitem', { hidden: true })
        .map(li => li.querySelector('bdi')?.textContent),
    ])
    expect(groups()).toEqual([
      ['current', true, ['start', 'created']], ['older', false, ['current', 'before restart']],
      [undefined, true, ['configuration edited']], ['other', false, ['stopped']],
    ])
    await act(async () => {
      sections()[1]!.open = true
      await new Promise(resolve => setTimeout(resolve, 0))
    })
    expect(sections()[1]!.open).toBe(true)
    view.rerender(card('next'))
    expect(groups()[0]).toEqual(['next', true, []])
    expect(groups()[1]).toEqual(['older', false, ['current', 'before restart']])
    fireEvent.click(view.getByRole('button', { name: '경고·오류' }))
    expect(groups()).toEqual([['next', true, []], ['other', false, ['stopped']]])
    expect(readLogsSnapshot).toHaveBeenCalledTimes(1)
  })

  it('uses the worker selected at reply time when a restart happens during a read', async () => {
    const installation = 'a & b'
    const card = (id: string) => html`<${AddonInstallationLogs} installationId=${installation} selectedInstanceId=${id} />`
    const event = (seq: number, instance: string | null, message: string) => ({
      ...row(seq, 'INFO', message),
      details: { installation_id: installation, instance_id: instance },
    })
    const before = [event(2, null, 'configuration edited'), event(1, 'current', 'previous worker stopped')]
    let finish!: (response: ReturnType<typeof snapshot>) => void
    const pending = new Promise<ReturnType<typeof snapshot>>(resolve => { finish = resolve })
    readLogsSnapshot.mockReturnValueOnce(pending)
      .mockResolvedValueOnce(snapshot([event(3, 'replacement', 'replacement ready'), ...before]))
    const view = render(card('current'))
    await setOpen(view.container, true)
    const query = { installation, limit: 200 }
    expect(readLogsSnapshot).toHaveBeenNthCalledWith(1, query, expect.anything())
    view.rerender(card('replacement'))
    await act(async () => finish(snapshot(before)))

    const run = (id: string | undefined) => {
      const sections = view.getByTestId('addon-installation-logs-rows').querySelectorAll<HTMLDetailsElement>('details')
      const section = Array.from(sections).find(el => el.dataset.instanceId === id)
      if (!section) throw new Error(`Missing log group for ${id ?? 'installation'}`)
      return { open: section.open, messages: Array.from(section.querySelectorAll('li bdi'), el => el.textContent) }
    }
    const previous = { open: false, messages: ['previous worker stopped'] }
    const shared = { open: true, messages: ['configuration edited'] }
    expect(run('replacement')).toEqual({ open: true, messages: [] })
    expect(run('current')).toEqual(previous)
    expect(run(undefined)).toEqual(shared)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(1)

    await act(async () => { fireEvent.click(view.getByTestId('addon-installation-logs-refresh')) })
    expect(run('replacement')).toEqual({ open: true, messages: ['replacement ready'] })
    expect(run('current')).toEqual(previous)
    expect(run(undefined)).toEqual(shared)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(2)
    expect(readLogsSnapshot).toHaveBeenNthCalledWith(2, query, expect.anything())
  })

  it('shows a read failure and tries again when the card is opened again', async () => {
    readLogsSnapshot.mockResolvedValueOnce(err({ kind: 'http', status: 500, code: 'x', message: '서버가 읽지 못했습니다', retryable: false }))
    const { container } = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(container, true)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(1)
    expect(container.querySelector('[data-testid="addon-installation-logs-error"]')!.textContent).toContain('서버가 읽지 못했습니다')

    readLogsSnapshot.mockResolvedValueOnce(snapshot([row(1, 'ERROR', 'worker stopped')]))
    await setOpen(container, false)
    await setOpen(container, true)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[data-testid="addon-installation-logs-rows"]')!.textContent).toContain('worker stopped')
  })

  it('reads again each time it is opened and on 새로고침, keeping the old rows until the new ones arrive', async () => {
    readLogsSnapshot.mockResolvedValueOnce(snapshot([row(1, 'INFO', 'first read')]))
    const { container } = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(container, true)
    expect(container.querySelector('[data-testid="addon-installation-logs-rows"]')!.textContent).toContain('first read')

    await setOpen(container, false)
    readLogsSnapshot.mockResolvedValueOnce(snapshot([row(2, 'INFO', 'second read')]))
    await setOpen(container, true)
    expect(readLogsSnapshot).toHaveBeenCalledTimes(2)
    expect(container.querySelector('[data-testid="addon-installation-logs-rows"]')!.textContent).toContain('second read')

    let finish: (value: ReturnType<typeof ok>) => void = () => {}
    readLogsSnapshot.mockReturnValueOnce(new Promise((resolve) => { finish = resolve }))
    const refresh = container.querySelector<HTMLButtonElement>('[data-testid="addon-installation-logs-refresh"]')!
    await act(async () => { refresh.click() })
    expect(readLogsSnapshot).toHaveBeenCalledTimes(3)
    expect(refresh.disabled).toBe(true)
    expect(container.querySelector('[data-testid="addon-installation-logs-rows"]')!.textContent).toContain('second read')
    await act(async () => { finish(snapshot([row(3, 'INFO', 'third read')])) })
    expect(refresh.disabled).toBe(false)
    expect(container.querySelector('[data-testid="addon-installation-logs-rows"]')!.textContent).toContain('third read')
  })

  it('reports a partial read even when no entry survived, then clears it on a complete read', async () => {
    readLogsSnapshot.mockResolvedValueOnce(snapshot([], 4))
      .mockResolvedValueOnce(snapshot([row(1, 'WARN', 'retained row')], 2))
      .mockResolvedValueOnce(snapshot([]))
    const view = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(view.container, true)
    expect(view.queryByTestId('addon-installation-logs-empty')).toBeNull()
    expect(view.getByRole('status').textContent).toContain('4줄')
    const refresh = view.getByTestId('addon-installation-logs-refresh')
    await act(async () => { fireEvent.click(refresh) })
    expect(view.getByText('retained row')).toBeTruthy()
    expect(view.getByText(/2줄을 읽지 못했습니다/)).toBeTruthy()
    await act(async () => { fireEvent.click(refresh) })
    expect(view.queryByText('retained row')).toBeNull()
    expect(view.queryByRole('status')).toBeNull()
    expect(view.getByTestId('addon-installation-logs-empty')).toBeTruthy()
  })

  it('says so when the installation has no rows', async () => {
    readLogsSnapshot.mockResolvedValue(snapshot([]))
    const { container } = render(html`<${AddonInstallationLogs} installationId="radio" />`)
    await setOpen(container, true)
    expect(container.querySelector('[data-testid="addon-installation-logs-empty"]')).not.toBeNull()
  })
})
