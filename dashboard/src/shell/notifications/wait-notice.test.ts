import { describe, expect, it, vi } from 'vitest'
import {
  closeWaitNotices,
  openWaitMessage,
  readOpenWaitMessage,
  readWaitNoticeData,
  waitNoticeData,
  waitNoticeTag,
} from './wait-notice'

describe('wait notice', () => {
  it('names one tag per Inbox path', () => {
    expect(waitNoticeTag('/work/inbox/a?source=tool_approval')).toBe('masc.wait:/work/inbox/a?source=tool_approval')
  })

  it('reads back the data it writes', () => {
    const data = waitNoticeData('gate', '/work/inbox/g?source=channel_gate')
    expect(readWaitNoticeData(structuredClone(data))).toEqual(data)
  })

  it.each([
    ['another kind of notice', { kind: 'shell', source: 'asks', path: '/work/inbox/a' }],
    ['an unknown list', { kind: 'wait', source: 'verification', path: '/work/inbox/a' }],
    ['a path off the dashboard', { kind: 'wait', source: 'asks', path: 'https://evil.example/' }],
    ['a path to another origin', { kind: 'wait', source: 'asks', path: '//evil.example/work/inbox' }],
    ['a path off the Inbox', { kind: 'wait', source: 'asks', path: '/work/inboxes' }],
    ['a path that climbs out of the Inbox', { kind: 'wait', source: 'asks', path: '/work/inbox/../lanes' }],
    ['a path that climbs out with %2e', { kind: 'wait', source: 'asks', path: '/work/inbox/%2E%2e/lanes' }],
    ['no data', undefined],
  ])('leaves %s alone', (_label, value) => {
    expect(readWaitNoticeData(value)).toBeNull()
  })

  it('takes the Inbox and the items below it as paths', () => {
    for (const path of ['/work/inbox', '/work/inbox/a', '/work/inbox?source=tool_approval']) {
      expect(readWaitNoticeData(waitNoticeData('asks', path))?.path).toBe(path)
    }
  })

  it('closes the notices of one wait and leaves the rest', async () => {
    const notice = (data: unknown) => ({ data, close: vi.fn() })
    const same = [notice(waitNoticeData('asks', '/work/inbox/a')), notice(waitNoticeData('gate', '/work/inbox/a'))]
    const others = [notice(waitNoticeData('asks', '/work/inbox/b')), notice({ kind: 'shell', path: '/work/inbox/a' }), notice(undefined)]
    await closeWaitNotices({ getNotifications: async () => [...same, ...others] }, '/work/inbox/a')
    for (const item of same) expect(item.close).toHaveBeenCalledOnce()
    for (const item of others) expect(item.close).not.toHaveBeenCalled()
    await expect(closeWaitNotices({ getNotifications: () => Promise.reject(new Error('no list')) }, '/work/inbox/a')).resolves.toBeUndefined()
  })

  it('reads the message a clicked notice sends', () => {
    expect(readOpenWaitMessage(openWaitMessage('/work/inbox/a'))).toEqual({ kind: 'open-wait', path: '/work/inbox/a' })
    expect(readOpenWaitMessage({ kind: 'open-wait', path: 'javascript:alert(1)' })).toBeNull()
    expect(readOpenWaitMessage('open-wait')).toBeNull()
  })
})
