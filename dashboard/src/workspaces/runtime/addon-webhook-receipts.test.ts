// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { WebhookReceipts } from './addon-webhook-receipts'

const { fetchRelaySnapshot } = vi.hoisted(() => ({ fetchRelaySnapshot: vi.fn() }))
vi.mock('../../core/relay-environment', () => ({ fetchRelaySnapshot }))

afterEach(() => {
  cleanup()
  fetchRelaySnapshot.mockReset()
})

describe('host Webhook receipts', () => {
  it('queries the exact installation and run and renders receipt metadata only', async () => {
    fetchRelaySnapshot.mockResolvedValue({ ok: true, value: { laneAddonWebhookReceipts: [
      { observedAt: 1, direction: 'INBOUND', status: 'received', httpStatus: null, payload: 'fixture-body' },
      { observedAt: 2, direction: 'OUTBOUND', status: 'confirmed', httpStatus: 202, url: 'https://fixture.invalid' },
    ] } })
    const { container } = render(html`<${WebhookReceipts} installationId="hook" runId="run" />`)
    fireEvent.click(screen.getByRole('button', { name: '영수증 조회' }))
    expect(await screen.findByText(/전달 확인 · HTTP 202/)).toBeTruthy()
    expect(screen.getAllByRole('listitem')).toHaveLength(2)
    expect(container.textContent).not.toContain('fixture-body')
    expect(container.textContent).not.toContain('fixture.invalid')
    expect(fetchRelaySnapshot.mock.calls[0]?.[1]).toEqual({ installationId: 'hook', runId: 'run' })
  })

  it('distinguishes an empty result from a denied or failed lookup', async () => {
    fetchRelaySnapshot
      .mockResolvedValueOnce({ ok: true, value: { laneAddonWebhookReceipts: [] } })
      .mockResolvedValueOnce({ ok: false, error: { message: 'internal detail' } })
    render(html`<${WebhookReceipts} installationId="hook" runId="run" />`)
    fireEvent.click(screen.getByRole('button', { name: '영수증 조회' }))
    expect(await screen.findByText('이 설치 실행의 영수증이 없습니다.')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: '영수증 새로고침' }))
    expect((await screen.findByRole('alert')).textContent).toBe('영수증을 조회할 수 없습니다.')
  })
})
