import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { AddonCompute } from './addon-compute'
import { askOperator, operatorResult } from './addon-operator'
import type { LaneAddonInstanceRow } from './types'

vi.mock('./addon-operator', () => ({ askOperator: vi.fn(), operatorResult: vi.fn() }))

const instance: LaneAddonInstanceRow = {
  instance_id: 'linux-compute', addon_id: 'compute', title: 'Compute', revision: '0.2.0',
  incarnation: 'generation-1', run_id: 'compute', runtime_presence: 'live', stopping: false,
  phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
}
const job = {
  job_id: 'job-1', request_id: 'arm-build', owner: 'builder', phase: 'running',
  profile: 'arm64', outcome: null, cancel_requested: false,
}
const status = { ...job, files: [{ name: 'files/report.txt', bytes: 1 }], guest: 'vm-1',
  result: null, cleanup_error: null, work_retained: false }
const limits = { max_cpus: 2, max_memory_mib: 1024, max_queued: 10,
  profiles: { arm64: { image: 'arm:1', cpus: 1, memory_mib: 512, timeout_sec: 20, work_size: '64m' } } }
const wrap = (result: unknown) => ({ ok: true as const, value: { status: 'confirmed', result } })

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.clearAllMocks()
})

it('sends scoped operator requests to inspect, download, cancel and save', async () => {
  let cancellation = false
  const settings = { revision: 7, settings: limits, ceilings: limits }
  const download = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
  const blobUrl = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:compute-output')

  vi.mocked(askOperator).mockImplementation(async (_epoch, _address, body) => {
    if (body.mode === 'describe') return { ok: true, value: { schema: { type: 'object' } } }
    const tool = (body.arguments as { tool: string }).tool
    switch (tool) {
      case 'jobs': return wrap({ jobs: [{ ...job, cancel_requested: cancellation }], next_before: null })
      case 'settings': return wrap(settings)
      case 'status': return wrap(status)
      case 'file': return wrap({ name: 'files/report.txt', data: 'YQ==' })
      default: throw new Error(tool)
    }
  })
  vi.mocked(operatorResult).mockImplementation(async (_epoch, _signal, _address, body) => {
    const { tool, arguments: args } = body.arguments as { tool: string; arguments: { settings: typeof limits } }
    if (tool === 'cancel') {
      cancellation = true
      return wrap({ ...status, cancel_requested: true })
    }
    return wrap({ ...settings, revision: 8, settings: args.settings })
  })

  render(html`<${AddonCompute} instance=${instance} epoch=${1} />`)
  const row = await screen.findByRole('button', { name: 'arm-build' })
  await waitFor(() => expect((row as HTMLButtonElement).disabled).toBe(false))
  fireEvent.click(row)
  fireEvent.click(await screen.findByRole('button', { name: 'files/report.txt 다운로드' }))
  await waitFor(() => expect(download).toHaveBeenCalledOnce())
  expect(blobUrl).toHaveBeenCalledWith(expect.objectContaining({ size: 1 }))
  expect(askOperator).toHaveBeenCalledWith(1, {
    instance_id: 'linux-compute', expected_incarnation: 'generation-1',
  }, { mode: 'invoke', arguments: { tool: 'file', arguments: { job_id: 'job-1', name: 'files/report.txt' } } },
  expect.any(AbortSignal))

  fireEvent.click(screen.getByRole('button', { name: '작업 취소' }))
  expect(operatorResult).not.toHaveBeenCalled()
  fireEvent.click(screen.getByRole('button', { name: '취소 요청 보내기' }))
  await screen.findByText('취소 요청을 접수했습니다.')
  expect(operatorResult).toHaveBeenCalledWith(1, expect.any(AbortSignal), {
    instance_id: 'linux-compute', expected_incarnation: 'generation-1',
  }, { mode: 'invoke', arguments: { tool: 'cancel', arguments: { job_id: 'job-1' } } })

  fireEvent.click(screen.getByText('프로필과 자원 한도'))
  fireEvent.change(screen.getByLabelText('총 vCPU'), { target: { value: '1' } })
  fireEvent.click(screen.getByRole('button', { name: '설정 저장' }))
  await screen.findByText('실행기 설정을 저장했습니다.')
  expect(operatorResult).toHaveBeenLastCalledWith(1, expect.any(AbortSignal), {
    instance_id: 'linux-compute', expected_incarnation: 'generation-1',
  }, { mode: 'invoke', arguments: { tool: 'save_settings', arguments: {
    revision: 7, settings: { ...limits, max_cpus: 1 },
  } } })
})
