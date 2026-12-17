import { describe, expect, it } from 'vitest'
import {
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
    ['no data', undefined],
  ])('leaves %s alone', (_label, value) => {
    expect(readWaitNoticeData(value)).toBeNull()
  })

  it('takes the Inbox and the items below it as paths', () => {
    for (const path of ['/work/inbox', '/work/inbox/a', '/work/inbox?source=tool_approval']) {
      expect(readWaitNoticeData(waitNoticeData('asks', path))?.path).toBe(path)
    }
  })

  it('reads the message a clicked notice sends', () => {
    expect(readOpenWaitMessage(openWaitMessage('/work/inbox/a'))).toEqual({ kind: 'open-wait', path: '/work/inbox/a' })
    expect(readOpenWaitMessage({ kind: 'open-wait', path: 'javascript:alert(1)' })).toBeNull()
    expect(readOpenWaitMessage('open-wait')).toBeNull()
  })
})
