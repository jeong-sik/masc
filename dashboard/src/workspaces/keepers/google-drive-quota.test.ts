import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { decodeGoogleDriveQuota, GoogleDriveQuotaLines } from './google-drive-quota'
import type { KeeperAttachedAccount } from './types'

const GIB = 1024 ** 3
const held = (account: string): KeeperAttachedAccount => ({ kind: 'held', account, toolCount: 8 })
const ok = (used: number, limit: number | null, email: string | null = null) => ({
  status: 'ok',
  usage_bytes: String(used * GIB),
  limit_bytes: limit === null ? null : String(limit * GIB),
  unlimited: limit === null,
  email,
})

function serve(answer: (account: string) => Response | Promise<Response>) {
  const asked: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://masc.test')
    expect(url.pathname).toBe('/api/v1/keepers/oauth/google-drive-quota')
    expect(url.searchParams.get('keeper')).toBe('luna')
    const account = url.searchParams.get('account') ?? 'default'
    asked.push(account)
    return answer(account)
  }))
  return asked
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('Google Drive quota of a Keeper’s accounts', () => {
  it('reads an answer it knows and says so when it does not', () => {
    expect(decodeGoogleDriveQuota(ok(30, 100, 'a@example.com')))
      .toEqual({ kind: 'ok', usageBytes: 30 * GIB, limitBytes: 100 * GIB, trashBytes: null, email: 'a@example.com' })
    expect(decodeGoogleDriveQuota(ok(30, null))).toMatchObject({ kind: 'ok', limitBytes: null })
    expect(decodeGoogleDriveQuota({ status: 'not_attached' })).toEqual({ kind: 'not_attached' })
    expect(decodeGoogleDriveQuota({ status: 'error', reason: 'token expired' })).toEqual({ kind: 'error', reason: 'token expired' })
    for (const raw of [null, {}, { status: 'later' }, { ...ok(1, 2), usage_bytes: '-1' }, { ...ok(1, 2), limit_bytes: null }, { ...ok(1, 2), unlimited: 'no' }]) {
      expect(decodeGoogleDriveQuota(raw).kind).toBe('error')
    }
  })

  it('shows one account without its name, and marks a drive that is nearly full', async () => {
    serve(() => Response.json(ok(95, 100, 'a@example.com')))
    const view = render(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    const line = await view.findByRole('listitem')
    expect(line.textContent?.replace(/\s+/g, ' ').trim()).toBe('용량 95.0 GiB / 100.0 GiB 95.0% · a@example.com')
    expect(line.querySelector('[data-tone]')?.getAttribute('data-tone')).toBe('bad')
  })

  it('says what the trash holds once a drive is filling up, and that an empty plan is not full', async () => {
    let answer = { ...ok(85, 100), usage_in_trash_bytes: String(5 * GIB) }
    serve(() => Response.json(answer))
    const view = render(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    await view.findByText(/휴지통을 비우면 5\.0 GiB 줄어듭니다/)
    answer = { ...ok(0, 0), usage_in_trash_bytes: '0' }
    view.rerender(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    const percent = await view.findByText(/^\s*0\.0%$/)
    expect(percent.hasAttribute('data-tone')).toBe(false)
    expect(view.queryByText(/휴지통/)).toBeNull()
  })

  it('reads again from the line that failed', async () => {
    let answer: unknown = { status: 'error', reason: 'token expired' }
    serve(() => Response.json(answer))
    const view = render(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    const again = await view.findByRole('button', { name: 'Google Drive 용량 다시 시도' })
    answer = ok(10, 100)
    fireEvent.click(again)
    await view.findByText(/10\.0 GiB/)
  })

  it('shows each account as it answers, and asks nothing for one whose catalog does not read', async () => {
    let answerWork: (response: Response) => void = () => {}
    const asked = serve(account => account === 'work'
      ? new Promise<Response>(resolve => { answerWork = resolve })
      : Response.json(ok(10, null)))
    const accounts: readonly KeeperAttachedAccount[] = [held('default'), held('work'), { kind: 'unreadable', account: 'old', problem: 'bad file' }]
    const view = render(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${accounts} />`)
    expect((await view.findByRole('listitem')).textContent).toContain('한도 없음')
    expect(asked).toEqual(['default', 'work'])
    await act(async () => { answerWork(Response.json({ status: 'error', reason: 'token expired' })) })
    await waitFor(() => expect(view.getAllByRole('listitem')).toHaveLength(2))
    expect(view.getAllByRole('listitem')[1]?.textContent).toContain('용량을 읽지 못했습니다 · token expired')
  })

  it('reads again when the connections were read again', async () => {
    let used = 10
    const asked = serve(() => Response.json(ok(used, 100)))
    const view = render(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    await view.findByText(/10\.0 GiB/)
    used = 85
    view.rerender(html`<${GoogleDriveQuotaLines} keeper="luna" accounts=${[held('default')]} />`)
    await view.findByText(/85\.0 GiB/)
    expect(asked).toHaveLength(2)
  })
})
