// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { decodeActivity } from './external-activity'
import { ConnectorTimeline } from './connector-timeline'
import { receiptRow } from './connector-timeline-model'

const baseTs = new Date(2026, 11, 28, 16, 50, 0).getTime() / 1000

const discordAmbient = (id: number, offsetSec: number, author: string, text: string, label: string | null = '잡담') => ({
  id: id.toString(16).padStart(64, '0'),
  keeper: 'sangsu',
  ts: baseTs + offsetSec,
  kind: 'ambient',
  service: 'discord',
  state: 'received',
  label,
  http_status: null,
  installation: null,
  tenant_id: 'G100',
  message: {
    status: 'shown',
    writer: 'sender',
    author,
    author_id: 'u-' + author,
    text,
    truncated: false,
    context: { kind: 'conversation', id: 'd'.repeat(64) },
  },
})

const slackReply = (id: number, offsetSec: number, fields: Record<string, unknown> = {}) => ({
  id: id.toString(16).padStart(64, '0'),
  keeper: 'masc-keeper',
  ts: baseTs + offsetSec,
  kind: 'reply',
  service: 'slack',
  state: 'confirmed',
  label: 'be-chatbot',
  http_status: null,
  installation: null,
  tenant_id: 'T100',
  message: {
    status: 'shown',
    writer: 'keeper',
    author: null,
    author_id: null,
    text: '답변 ' + id,
    truncated: false,
    context: { kind: 'thread', id: 'e'.repeat(64) },
    ...(fields.message as Record<string, unknown> | undefined),
  },
  ...Object.fromEntries(Object.entries(fields).filter(([k]) => k !== 'message')),
})

const decodeRows = (...entries: unknown[]) =>
  decodeActivity({ schema: 'masc.external_activity.v1', entries, next: null }).entries.map(receiptRow)

afterEach(() => cleanup())

describe('Connector hierarchical conversation card', () => {
  it('renders a single Discord channel header, groups consecutive speaker bursts, and unfolds chronologically', () => {
    const entries = [
      discordAmbient(7, 66, 'KYUNG', '새해 첫 회동은 운봉도르 가야것네'),
      discordAmbient(6, 54, 'KYUNG', '몸보신 좀 해야것는디'),
      discordAmbient(5, 49, 'KYUNG', '아파서 그런거야??'),
      discordAmbient(4, 44, 'KYUNG', '너무 빠르게 빠졌다'),
      discordAmbient(3, 28, 'KYUNG', '끄억'),
      discordAmbient(2, 23, 'awkwarder', '한달만에 72키로에서 66키로가 되었습니다 호호,,,'),
      discordAmbient(1, 4, 'awkwarder', '대충 묶어서 적으신듯,,,'),
    ]
    const view = render(html`<${ConnectorTimeline} sources=${[]} rows=${decodeRows(...entries)} sourcesReady renderResult=${() => null} />`)
    const card = view.getByRole('region', { name: '대화 7건' })

    // Single Discord header + channel badge + action pill, never repeated per message.
    expect(within(card).getAllByRole('button', { name: 'Discord만 보기' })).toHaveLength(1)
    expect(within(card).getByText('#잡담')).toBeTruthy()
    expect(within(card).getAllByText('채널 관찰')).toHaveLength(1)

    // Collapsed shows only the newest leading message and hidden participant summary with full title tooltip.
    expect(within(card).getByText('새해 첫 회동은 운봉도르 가야것네')).toBeTruthy()
    expect(within(card).queryByText('대충 묶어서 적으신듯,,,')).toBeNull()
    const convNames = card.querySelector('.ct-conv-names')
    expect(convNames?.textContent).toBe('외 awkwarder')
    expect(convNames?.getAttribute('title')).toBe('외 awkwarder')

    // Expanding shows oldest at top, newest at bottom, grouped into 2 speaker bursts.
    fireEvent.click(within(card).getByRole('button', { name: '이 대화의 다른 메시지 6건' }))
    expect(within(card).getAllByRole('button', { name: 'Discord만 보기' })).toHaveLength(1)
    expect(within(card).getAllByText('채널 관찰')).toHaveLength(1)
    const bursts = [...card.querySelectorAll('.ct-burst')]
    expect(bursts).toHaveLength(2)
    expect(bursts[0]!.querySelector('.ct-burst-speaker')?.textContent).toBe('awkwarder')
    expect(bursts[0]!.querySelectorAll('.ct-chat-msg')).toHaveLength(2)
    expect(bursts[1]!.querySelector('.ct-burst-speaker')?.textContent).toBe('KYUNG')
    expect(bursts[1]!.querySelectorAll('.ct-chat-msg')).toHaveLength(5)
    const orderedTexts = [...card.querySelectorAll('.ct-message')].map(el => el.textContent?.trim())
    expect(orderedTexts).toEqual([
      '대충 묶어서 적으신듯,,,',
      '한달만에 72키로에서 66키로가 되었습니다 호호,,,',
      '끄억',
      '너무 빠르게 빠졌다',
      '아파서 그런거야??',
      '몸보신 좀 해야것는디',
      '새해 첫 회동은 운봉도르 가야것네',
    ])

    // Collapsing returns cleanly to the single leading preview.
    fireEvent.click(within(card).getByRole('button', { name: '대화 접기' }))
    expect(card.querySelectorAll('.ct-chat-msg')).toHaveLength(1)
    expect(within(card).getByText('새해 첫 회동은 운봉도르 가야것네')).toBeTruthy()
  })

  it('distinguishes Keeper replies, delivery warnings, uploads, and header filters inside Slack threads', () => {
    const onKeeper = vi.fn()
    const entries = [
      slackReply(2, 40, {
        state: 'unconfirmed',
        uploads: [{ state: 'not_sent', count: 1, required: true }],
        message: { text: '로그 첨부를 시도했습니다.' },
      }),
      slackReply(1, 10, {
        kind: 'message',
        state: 'received',
        message: { writer: 'sender', author: 'Vincent', author_id: 'U1', text: '워커 원인 확인해 줘요' },
      }),
    ]
    const view = render(html`<${ConnectorTimeline} sources=${[]} rows=${decodeRows(...entries)}
      sourcesReady onKeeper=${onKeeper} renderResult=${() => null} />`)
    const thread = view.getByRole('region', { name: '스레드 2건' })
    expect(within(thread).getByText('#be-chatbot')).toBeTruthy()
    expect(within(thread).getByText('스레드')).toBeTruthy()
    expect(within(thread).getByText('Keeper 답장')).toBeTruthy()
    expect(within(thread).getByText('전송 미확인 · 첨부 누락')).toBeTruthy()

    fireEvent.click(within(thread).getByRole('button', { name: '이 스레드의 다른 메시지 1건' }))
    const bursts = [...thread.querySelectorAll('.ct-burst')]
    expect(bursts.map(b => [b.getAttribute('data-flow'), b.querySelector('.ct-burst-speaker')?.textContent])).toEqual([
      ['in', 'Vincent'],
      ['out', 'masc-keeper'],
    ])
    expect(bursts[1]!.getAttribute('data-issue')).toBe('unsettled')
    expect(within(thread).getByText('첨부 1개 중 0개 확인', { selector: 'summary' })).toBeTruthy()

    fireEvent.click(within(thread).getByRole('button', { name: '대화 열기' }))
    expect(onKeeper).toHaveBeenCalledWith('masc-keeper')
  })

  it.each([
    ['keeper', 'Keeper 발신', 'Keeper 답장'],
    ['operator', '운영자 발신', '운영자 답장'],
  ])('keeps a %s post and reply distinct under one speaker when expanded', (writer, post, reply) => {
    const entries = [
      slackReply(13, 40, { message: { writer, text: '질문에 답해요' } }),
      slackReply(12, 20, { kind: 'post', message: { writer, text: '공지해요' } }),
    ]
    const view = render(html`<${ConnectorTimeline} sources=${[]} rows=${decodeRows(...entries)}
      sourcesReady renderResult=${() => null} />`)
    const thread = view.getByRole('region', { name: '스레드 2건' })
    const toggle = within(thread).getByRole('button', { name: '이 스레드의 다른 메시지 1건' })
    expect(within(thread).getByText(reply)).toBeTruthy()
    fireEvent.click(toggle)
    expect(thread.querySelectorAll('.ct-burst')).toHaveLength(1)
    const messages = within(thread).getAllByRole('article')
    expect(messages).toHaveLength(2)
    expect(messages.map(row => row.querySelector('.ct-burst-role')?.textContent)).toEqual([post, reply])
    expect(messages.map(row => row.textContent)).toEqual([
      expect.stringContaining('공지해요'), expect.stringContaining('질문에 답해요'),
    ])
    fireEvent.click(toggle)
    expect(within(thread).queryByText(post)).toBeNull()
    expect(within(thread).getByText(reply)).toBeTruthy()
  })

  it('labels outbound posts distinctly, marks hard failures as failed, and keeps direct receipt links ungrouped', () => {
    const failedPost = slackReply(10, 10, { kind: 'post', state: 'not_sent', message: { text: '전송 실패 공지' } })
    const sentPost = slackReply(11, 20, { kind: 'post', state: 'confirmed', message: { text: '재전송 완료 공지' } })
    const grouped = render(html`<${ConnectorTimeline} sources=${[]} rows=${decodeRows(sentPost, failedPost)}
      sourcesReady renderResult=${() => null} />`)
    const thread = grouped.getByRole('region', { name: '스레드 2건' })
    expect(within(thread).getByText('Keeper 발신')).toBeTruthy()
    fireEvent.click(within(thread).getByRole('button', { name: /이 스레드의 다른 메시지 1건.*발신 안 됨 1건/ }))
    expect(thread.querySelector('.ct-burst')?.getAttribute('data-issue')).toBe('failed')
    grouped.unmount()

    const linked = render(html`<${ConnectorTimeline} sources=${[]} rows=${decodeRows(sentPost, failedPost)}
      sourcesReady target=${{ kind: 'receipt', id: failedPost.id }} renderResult=${() => null} />`)
    expect(linked.queryByRole('region', { name: '스레드 2건' })).toBeNull()
    const selected = linked.container.querySelector('article.ct-row[aria-current="location"]')
    expect(selected?.textContent).toContain('전송 실패 공지')
    expect(selected?.textContent).toContain('선택한 기록')
  })
})
