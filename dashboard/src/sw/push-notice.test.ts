import { describe, expect, it } from 'vitest'
import { waitNoticeTag } from '../shell/notifications/wait-notice'
import {
  UNREADABLE_PUSH_TITLE,
  clickPlan,
  isDashboardWindow,
  pushNoticePlan,
  readPushedWait,
} from './push-notice'

// The server sends the four fields alone if adding labels costs a character.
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
    const plan = pushNoticePlan(wait, 'ko')
    expect(plan.title).toBe('Question from keeper-a')
    expect(plan.options.body).toBe('Which way?')
    expect(plan.options.tag).toBe(waitNoticeTag('/work/inbox/ask-1'))
    expect(plan.options.data).toEqual({ kind: 'wait', source: 'asks', path: '/work/inbox/ask-1' })
  })

  it('always sounds, closing the wait\'s notices first', () => {
    const plan = pushNoticePlan(wait, 'en')
    expect(plan.options.renotify).toBe(true)
    expect(plan.closeFirst).toBe('/work/inbox/ask-1')
  })

  it('still shows a notice for a push it cannot read', () => {
    const plan = pushNoticePlan(null, 'ko')
    expect(plan.title).toBe(UNREADABLE_PUSH_TITLE)
    expect(plan.options.body).toBe('확인할 일이 있습니다')
    expect(pushNoticePlan(null, 'en').options.body).toBe('Check your Inbox')
    expect(plan.options.data).toBeUndefined()
    expect(plan.closeFirst).toBeNull()
  })
})

describe('the same push in two dashboard languages', () => {
  const path = '/work/inbox/q'
  const title = '여행 준비'
  const body = 'Take the train?'
  const message = (source: string, labels: unknown) =>
    readPushedWait(JSON.stringify({ source, path, title, body, labels }))

  it('preserves the question, add-on title and goal title as written', () => {
    const question = message('asks', { keeper: '나래' })
    expect(pushNoticePlan(question, 'ko')).toMatchObject({ title: '새 Keeper 질문 · 나래', options: { body, lang: 'ko' } })
    expect(pushNoticePlan(question, 'en')).toMatchObject({ title: 'Keeper question · 나래', options: { body, lang: 'en' } })
    expect(pushNoticePlan(message('addon_asks', { count: 1 }), 'en')).toMatchObject({ title, options: { body: '1 new question' } })
    expect(pushNoticePlan(message('addon_asks', { count: 2 }), 'en').options.body).toBe('2 new questions')
    expect(pushNoticePlan(message('addon_asks', { count: 2 }), 'ko').options.body).toBe('질문 2개가 도착했습니다.')
    expect(pushNoticePlan(message('planning', undefined), 'ko')).toMatchObject({ title: 'Goal 완료 확인 요청', options: { body } })
  })

  it.each([
    ['approvals', undefined, '도구', '승인이나 거절을 기다립니다.', 'Waiting for approval or rejection.'],
    ['gate', 'queued', 'Gate', '승인이나 거절을 기다립니다.', 'Waiting for approval or rejection.'],
    ['gate', 'human_required', 'Gate', '자동 판정이 사람에게 넘겼습니다.', 'The Auto Judge needs a human decision.'],
    ['gate', 'blocked', 'Gate', '자동 판정이 멈췄습니다. 재개하거나 직접 판정하세요.', 'The Auto Judge stopped. Resume it or decide yourself.'],
  ] as const)('uses the tool name and the decision for %s %s', (source, phase, kind, ko, en) => {
    const approval = message(source, { keeper: 'A', tool: 'publish', phase, args: 'hidden', path: '/other' })
    const korean = pushNoticePlan(approval, 'ko')
    expect(korean.title).toBe(`${kind} 승인 요청 · A`)
    expect(korean.options.body).toBe(`publish — ${ko}`)
    expect(korean.options.data).toEqual({ kind: 'wait', source, path })
    expect(pushNoticePlan(approval, 'en').options.body).toBe(`publish — ${en}`)
  })

  it.each([
    ['addon_asks', { count: -1 }], ['asks', { keeper: 1 }], ['approvals', { keeper: 'A' }],
    ['gate', { keeper: 'A', tool: 'publish', phase: 'judging' }],
    ['gate', { keeper: 'A', tool: 'publish', phase: 'unknown' }],
  ] as const)('keeps the complete original %s notice when the labels cannot be used', (source, labels) => {
    const plan = pushNoticePlan(message(source, labels), 'ko')
    expect(plan.title).toBe(title)
    expect(plan.options.body).toBe(body)
    expect(plan.options.lang).toBeUndefined()
    expect(plan.options.data).toEqual({ kind: 'wait', source, path })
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
