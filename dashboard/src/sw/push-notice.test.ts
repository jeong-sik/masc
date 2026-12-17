import { describe, expect, it } from 'vitest'
import { waitNoticeTag } from '../shell/notifications/wait-notice'
import {
  UNREADABLE_PUSH_BODY,
  UNREADABLE_PUSH_TITLE,
  clickPlan,
  isDashboardWindow,
  pushNoticePlan,
  readPushedWait,
} from './push-notice'

// The plaintext lib/server/server_web_push.ml sends for a question.
const pushed = JSON.stringify({
  source: 'asks',
  path: '/work/inbox/ask-1',
  title: 'Question from keeper-a',
  body: 'Which way?',
})

const dashboard = 'https://masc.example/dashboard/#/lanes'

describe('readPushedWait', () => {
  it('reads the four fields the server sends', () => {
    expect(readPushedWait(pushed)).toEqual({
      data: { kind: 'wait', source: 'asks', path: '/work/inbox/ask-1' },
      title: 'Question from keeper-a',
      body: 'Which way?',
    })
  })

  it.each([
    ['no body', null],
    ['not JSON', 'not json'],
    ['an unknown list', JSON.stringify({ source: 'mail', path: '/work/inbox/a', title: 't', body: 'b' })],
    ['a path that is not a route', JSON.stringify({ source: 'asks', path: 'https://evil.example/', title: 't', body: 'b' })],
    ['a path off the Inbox', JSON.stringify({ source: 'asks', path: '/settings', title: 't', body: 'b' })],
    ['no title', JSON.stringify({ source: 'asks', path: '/work/inbox/a', body: 'b' })],
  ])('gives nothing for %s', (_label, text) => {
    expect(readPushedWait(text)).toBeNull()
  })
})

describe('isDashboardWindow', () => {
  it.each([
    ['https://masc.example/dashboard', true],
    ['https://masc.example/dashboard/', true],
    ['https://masc.example/dashboard/#/work/inbox', true],
    ['https://masc.example/', false],
    ['https://masc.example/dashboards', false],
    ['https://masc.example/shared/artifacts/a', false],
    ['not a url', false],
  ])('%s is a dashboard window: %s', (url, expected) => {
    expect(isDashboardWindow(url)).toBe(expected)
  })
})

describe('pushNoticePlan', () => {
  const wait = readPushedWait(pushed)

  it('shows the wait under its own tag and data', () => {
    const plan = pushNoticePlan(wait, [])
    expect(plan.title).toBe('Question from keeper-a')
    expect(plan.options.body).toBe('Which way?')
    expect(plan.options.tag).toBe(waitNoticeTag('/work/inbox/ask-1'))
    expect(plan.options.data).toEqual({ kind: 'wait', source: 'asks', path: '/work/inbox/ask-1' })
  })

  it('sounds again only when no dashboard window will, closing the wait\'s notices first', () => {
    for (const windows of [[], ['https://masc.example/other']]) {
      const plan = pushNoticePlan(wait, windows)
      expect(plan.options.renotify).toBe(true)
      expect(plan.closeFirst).toBe('/work/inbox/ask-1')
    }
    const quiet = pushNoticePlan(wait, [dashboard])
    expect(quiet.options.renotify).toBe(false)
    expect(quiet.closeFirst).toBeNull()
  })

  it('still shows a notice for a push it cannot read', () => {
    const plan = pushNoticePlan(null, [dashboard])
    expect(plan.title).toBe(UNREADABLE_PUSH_TITLE)
    expect(plan.options.body).toBe(UNREADABLE_PUSH_BODY)
    expect(plan.options.data).toBeUndefined()
    expect(plan.closeFirst).toBeNull()
  })
})

describe('clickPlan', () => {
  const data = { kind: 'wait', source: 'asks', path: '/work/inbox/ask-1' }

  it('brings a dashboard window forward and tells it the path, with a new window to fall back to', () => {
    const windows = [{ url: 'https://masc.example/other' }, { url: dashboard }]
    expect(clickPlan(data, windows)).toEqual({
      kind: 'focus',
      window: windows[1],
      message: { kind: 'open-wait', path: '/work/inbox/ask-1' },
      url: '/dashboard/#/work/inbox/ask-1',
    })
  })

  it('opens the item in a new window when no dashboard window is open', () => {
    expect(clickPlan(data, [{ url: 'https://masc.example/other' }])).toEqual({
      kind: 'open',
      url: '/dashboard/#/work/inbox/ask-1',
    })
  })

  it('opens the Inbox for a notice that is not a wait', () => {
    expect(clickPlan(undefined, [])).toEqual({ kind: 'open', url: '/dashboard/#/work/inbox' })
  })
})
