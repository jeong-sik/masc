// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { decodeActivity, decodeFullMessage } from './external-activity'
import { MessageSource } from './connector-message-source'

const row = {
  id: 'a'.repeat(64), service: 'discord', keeper: 'one', ts: 10, label: '공유', state: 'received',
  kind: 'message', tenant_id: '100', http_status: null, installation: null,
  message: { status: 'shown', author: 'Mina', author_id: 'sender', writer: 'sender', text: '앞부분',
    truncated: true, context: { kind: 'thread', id: 'c'.repeat(64) } },
}
const source = '앞부분\n\t격자\t[REDACTED]\n<img src=x>'
const full = { ...row, message: { ...row.message, text: source, truncated: false } }
const page = (...entries: unknown[]) => ({ schema: 'masc.external_activity.v1', next: null, entries })
const emit = (record: unknown) => Response.json(page(record))

function receipt(record: unknown = row) {
  const result = decodeActivity(page(record)).entries[0]!
  if (result.service === 'webhook') throw new Error('expected a chat receipt')
  return result
}

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  resetAuthStateForTests()
})

describe('Read one masked message', () => {
  it.each([false, true])('loads the exact receipt only when opened, personal=%s', async personal => {
    const fetch = vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(emit(full))
      .mockResolvedValueOnce(emit({ ...row, message: { status: 'missing' } }))
    const view = render(html`<${MessageSource} personal=${personal} receipt=${receipt()} />`)
    const button = view.getByRole('button', { name: '원문 전체 보기' })
    expect(fetch).not.toHaveBeenCalled()
    fireEvent.click(button)
    await waitFor(() => expect(view.container.querySelector('pre')?.textContent).toBe(source))
    expect(view.container.querySelector('img')).toBeNull()
    expect(fetch.mock.calls[0]?.[0]).toBe(`/api/v1/external-activity${personal ? '/mine' : ''}?message_for=${row.id}`)
    expect(fetch.mock.calls[0]?.[1]?.cache).toBe('no-store')
    fireEvent.click(view.getByRole('button', { name: '원문 접기' }))
    expect(view.container.querySelector('pre')).toBeNull()
    fireEvent.click(button)
    await view.findByText('이 기록의 원문을 볼 수 없습니다.')
    expect(fetch).toHaveBeenCalledTimes(2)
    expect(view.container.querySelector('pre')).toBeNull()
  })

  it('ignores a response after collapse and clears a loaded transcript at the session boundary', async () => {
    let finish!: (result: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    const fetch = vi.spyOn(globalThis, 'fetch').mockReturnValueOnce(pending).mockResolvedValueOnce(emit(full))
    const view = render(html`<${MessageSource} personal receipt=${receipt()} />`)
    fireEvent.click(view.getByRole('button'))
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1))
    fireEvent.click(view.getByRole('button', { name: '원문 접기' }))
    expect(fetch.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
    await act(async () => { finish(emit(full)); await pending })
    expect(view.container.querySelector('pre')).toBeNull()
    fireEvent.click(view.getByRole('button'))
    await waitFor(() => expect(view.container.querySelector('pre')?.textContent).toBe(source))
    act(() => { sessionEpoch.value += 1 })
    await waitFor(() => expect(view.container.querySelector('pre')).toBeNull())
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('refuses a neighbouring, ambiguous, stale or truncated response', () => {
    for (const invalid of [
      page(), page(row), page(full, { ...full, id: 'b'.repeat(64), ts: 9 }), { ...page(full), next: full.id },
      ...[{ id: 'b'.repeat(64) }, { keeper: 'two' }, { tenant_id: '200' }, { label: 'other' },
        { service: 'slack' }, { kind: 'ambient' }].map(fields => page({ ...full, ...fields })),
      ...[{ author_id: 'other' }, { writer: 'keeper' }, { context: undefined },
        { context: { kind: 'thread', id: 'b'.repeat(64) } }].map(fields =>
        page({ ...full, message: { ...full.message, ...fields } })),
    ]) expect(() => decodeFullMessage(invalid, receipt())).toThrow()
  })

  it('preserves tabs and line breaks, removes terminal codes and ignores unsupported sources', () => {
    const slack = { ...full, service: 'slack', message: { ...full.message, text: '첫째\r\n\t\u001b[31m파랑\u202e' } }
    expect(decodeFullMessage(page(slack), receipt({ ...row, service: 'slack' }))).toBe('첫째\n\t파랑')
    const view = render(html`<${MessageSource} receipt=${receipt(full)} personal />`)
    expect(view.queryByRole('button')).toBeNull()
    view.rerender(html`<${MessageSource} receipt=${receipt({ ...row, service: 'telegram', tenant_id: null })} personal />`)
    expect(view.queryByRole('button')).toBeNull()
  })
})
