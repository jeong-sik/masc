import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import * as clipboard from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { formatPayloadPreview, WebhookOutput, webhookResult } from './connector-webhook-output'
import type { WebhookReceiptSource } from './external-activity'

const slack = (payload: unknown) => ({ protocol: 'slack_v1', payload, githubEvent: null })

function show(payload: unknown, source: WebhookReceiptSource = { kind: 'sender', deliveryId: 'sample' }) {
  return render(html`<${WebhookOutput} evidence=${{ ...slack(payload), outputId: 'slack', source, bodySha256: 'a'.repeat(64) }}
    className="ct-receipt-json" />`)
}

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.useRealTimers()
})

describe('verified webhook receipt presentations', () => {
  it('names the delivery only when the sender gave one', () => {
    const named = (source: WebhookReceiptSource) => {
      const view = show({ type: 'shortcut', callback_id: 'review' }, source)
      const cell = Array.from(view.container.querySelectorAll('.wh-receipt-head dt'))
        .find(term => term.textContent === '전달 ID')?.nextElementSibling?.textContent
      cleanup()
      return cell
    }
    expect(named({ kind: 'sender', deliveryId: 'sender-42' })).toBe('sender-42')
    expect(named({ kind: 'unnamed' })).toBe('없음 (보낸 쪽이 주지 않음)')
    expect(named({ kind: 'test_signal' })).toBe('없음 (테스트 신호)')
  })

  it('keeps distinct slash command, actor and workspace identities with the original decoded JSON', () => {
    const payload = { type: 'slash_command', command: '/status', text: 'a+b & c,d', team_id: 'T1',
      team_domain: 'studio', channel_id: 'C1', user_name: 'Ada', user_id: 'U1' }
    const view = show(payload)
    const original = view.container.querySelector('details.connector-original')!
    expect(original.hasAttribute('open')).toBe(false)
    expect(view.getByText('/status')).toBeTruthy()
    expect(view.getByText('a+b & c,d')).toBeTruthy()
    expect(view.getByText('studio · T1')).toBeTruthy()
    expect(view.getByText('Ada · U1')).toBeTruthy()
    expect(JSON.parse(original.querySelector('pre')!.textContent!)).toEqual(payload)
    expect(webhookResult({ protocol: 'bearer_v1', payload, githubEvent: null })).toBeNull()
  })

  it('records selected values without inventing a team or a clickable button', () => {
    const evidence = slack({ type: 'block_actions', team: null, user: { id: 'U2', team_id: 'unrelated' },
      channel: { id: 'C2' }, actions: [
        { type: 'button', action_id: 'open', value: '<script>', block_id: 'approval', url: 'https://example.invalid' },
        { type: 'multi_static_select', action_id: 'pick', selected_options: [{ value: 'one' }, { value: 'two' }] },
      ] })
    const result = webhookResult(evidence)
    if (result?.kind !== 'list') throw new Error('missing actions')
    expect(result.items.map(i => i.title)).toEqual(['open', 'pick'])
    expect(result.items[0]?.metadata.space).toBeUndefined()
    expect(result.items[0]?.metadata.channel).toBe('C2')
    expect(result.items[1]?.excerpt).toBe('one · two')
    const view = show(evidence.payload)
    expect(view.container.querySelector('script, a[href], button[value="open"]')).toBeNull()
    expect(view.getByText('<script>')).toBeTruthy()
    expect(webhookResult(slack({ type: 'block_actions', actions: [{}] }))).toBeNull()
  })

  it('shows only the fields present in a shortcut receipt', () => {
    const view = show({ type: 'shortcut', callback_id: 'review', user: { id: 'U1' } })
    expect(view.getByText('U1')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /review 여기서 보기/ }))
    expect(Array.from(view.container.querySelectorAll('.connector-detail dd'), cell => cell.textContent))
      .toEqual(['U1'])
  })

  it('distinguishes deselection from a missing selector', () => {
    const result = webhookResult(slack({ type: 'block_actions', actions: [
      { action_id: 'sort', selected_option: null }, { action_id: 'tags', selected_options: [] },
      { action_id: 'next' }, { action_id: 'options', selected_options: [{}] },
    ] }))
    expect(result?.kind === 'list' && result.items.map(item => item.excerpt))
      .toEqual(['선택 해제', '선택 해제', undefined, undefined])
  })

  it('uses the existing Slack message formatting and opt-in avatar loader for an event', () => {
    const src = 'https://avatars.slack-edge.com/fixtures/portrait.png'
    const view = show({ type: 'event_callback', team_id: 'T2', event: {
      type: 'app_mention', channel: 'C1', user: 'U1', user_profile: { display_name: 'Ada', image_72: src },
      text: '*배포* 완료 :white_check_mark:',
    } })
    expect(view.getByText('배포', { selector: 'strong' })).toBeTruthy()
    expect(view.container.querySelector('img')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Ada 프로필 사진 불러오기' }))
    expect(view.container.querySelector('img')?.getAttribute('src')).toBe(src)
  })

  it('shows unsupported deliveries as plain JSON and leaves the full payload available for copying', () => {
    const data = { type: 'unknown', text: '한'.repeat(40000) }
    const formatted = formatPayloadPreview(data)
    expect(formatted.preview.length).toBeLessThan(formatted.full.length)
    expect(JSON.parse(formatted.full)).toEqual(data)
    const view = show(data)
    expect(view.container.querySelector('details.connector-original')).toBeNull()
    expect(view.container.querySelector('pre')?.textContent).toBe(formatted.preview)
  })

  // The body of a GitHub delivery does not name its event. Only the event the
  // sender put in X-GitHub-Event chooses the card.
  it('shows a GitHub pull request by the event its sender named', () => {
    const payload = {
      action: 'opened', number: 7, repository: { full_name: 'octo/repo' },
      pull_request: { number: 7, title: 'Keep the header row', state: 'open', draft: false,
        html_url: 'https://github.com/octo/repo/pull/7', user: { login: 'ada' },
        head: { ref: 'feat/header' }, base: { ref: 'main' } },
    }
    const github = (githubEvent: string | null) => webhookResult({ protocol: 'github_v1', payload, githubEvent })
    const card = github('pull_request')
    expect(card?.operation).toBe('PR · opened')
    expect(card?.kind === 'list' && card.items[0]?.title).toBe('#7 · Keep the header row')
    expect(card?.kind === 'list' && card.items[0]?.href).toBe('https://github.com/octo/repo/pull/7')
    expect(github(null)).toBeNull()
    expect(webhookResult({ protocol: 'hmac_sha256_v1', payload, githubEvent: 'pull_request' })).toBeNull()
    const { repository: _repository, ...unnamed } = payload
    expect(webhookResult({ protocol: 'github_v1', payload: unnamed, githubEvent: 'pull_request' })).toBeNull()
  })

  // A comment is the news: it carries its own author and its full text, and
  // its thread is a header without the thread's description.
  it('shows who commented and what they said under the thread', () => {
    const card = webhookResult({ protocol: 'github_v1', githubEvent: 'issue_comment', payload: {
      action: 'created', repository: { full_name: 'octo/repo' },
      issue: { number: 9, title: 'Header row', state: 'open', body: 'The thread description',
        html_url: 'https://github.com/octo/repo/issues/9', user: { login: 'ada' } },
      comment: { body: 'Line one\n\nLine two', user: { login: 'bob' }, created_at: '2026-12-16T00:00:00Z',
        html_url: 'https://github.com/octo/repo/issues/9#issuecomment-5',
        url: 'https://api.github.com/repos/octo/repo/issues/comments/5' },
    } })
    const [thread, comment] = card?.kind === 'list' ? card.items : []
    expect(card?.operation).toBe('댓글 · created')
    expect(thread?.title).toBe('#9 · Header row')
    expect(thread?.bodyText).toBeUndefined()
    expect(comment?.title).toBe('@bob')
    expect(comment?.bodyText).toBe('Line one\n\nLine two')
    expect(comment?.href).toBe('https://github.com/octo/repo/issues/9#issuecomment-5')
  })

  it('links a PR conversation comment even when its parent has an issue API URL', () => {
    const api = 'https://api.github.com/repos/octo/repo'
    const pull = 'https://github.com/octo/repo/pull/9'
    const href = (html_url: string) => {
      const card = webhookResult({ protocol: 'github_v1', githubEvent: 'issue_comment', payload: {
        action: 'created', repository: { full_name: 'octo/repo' },
        issue: { number: 9, title: 'Header row', url: api + '/issues/9', html_url: pull,
          pull_request: { url: api + '/pulls/9', html_url: pull } },
        comment: { body: 'Ready', url: api + '/issues/comments/5', issue_url: api + '/issues/9', html_url },
      } })
      return card?.kind === 'list' && card.items[1]?.href
    }
    expect(href(pull + '#issuecomment-5')).toBe(pull + '#issuecomment-5')
    expect(href('https://github.com/octo/repo/pull/8#issuecomment-5')).toBeNull()
    expect(href('https://github.com/octo/other/pull/9#issuecomment-5')).toBeNull()
    expect(href(pull + '#issuecomment-6')).toBeNull()
  })

  it('shows a review with its state and its reviewer', () => {
    const card = webhookResult({ protocol: 'github_v1', githubEvent: 'pull_request_review', payload: {
      action: 'submitted', repository: { full_name: 'octo/repo' },
      pull_request: { number: 7, title: 'Keep the header row', state: 'open',
        html_url: 'https://github.com/octo/repo/pull/7', user: { login: 'ada' } },
      review: { state: 'approved', body: null, user: { login: 'bob' },
        html_url: 'https://github.com/octo/repo/pull/7#pullrequestreview-3' },
    } })
    const [, review] = card?.kind === 'list' ? card.items : []
    expect(review?.title).toBe('@bob')
    expect(review?.metadata?.status).toBe('APPROVED')
  })

  it('keeps a release link only inside the repository the delivery names', () => {
    const release = (html_url: string) => webhookResult({ protocol: 'github_v1', githubEvent: 'release', payload: {
      action: 'published', repository: { full_name: 'octo/repo' },
      release: { tag_name: 'v1.2.0', name: 'v1.2.0', html_url, author: { login: 'ada' } },
    } })
    const own = release('https://github.com/octo/repo/releases/tag/v1.2.0')
    expect(own?.operation).toBe('릴리스 · published')
    expect(own?.kind === 'list' && own.items[0]?.href).toBe('https://github.com/octo/repo/releases/tag/v1.2.0')
    const other = release('https://github.com/elsewhere/repo/releases/tag/v1.2.0')
    expect(other?.kind === 'list' && other.items[0]?.href).toBeNull()
  })

  it('resets ReceiptHeader copy feedback after the timeout and makes scrollable JSON and delivery history keyboard-focusable', async () => {
    vi.useFakeTimers()
    const copySpy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValueOnce(true).mockResolvedValueOnce(false)
    const view = render(html`<${WebhookOutput}
      evidence=${{
        ...slack({ type: 'unknown', text: 'hello' }),
        eventId: 'evt-1',
        runId: 'default',
        installationId: 'inst-1',
        bindingId: 'bind-1',
        outputId: 'slack',
        source: { kind: 'sender', deliveryId: 'd-1' },
        bodySha256: 'a'.repeat(64),
        delivery: { count: 2, firstAt: 1700000000, lastAt: 1700000060 },
        attempts: [{ number: 2, at: 1700000060 }, { number: 1, at: 1700000000 }],
      }}
      className="ct-receipt-json"
    />`)

    // Scrollable <pre> and delivery <ol> are keyboard-focusable without overriding native semantics
    const pre = view.container.querySelector<HTMLPreElement>('pre.ct-receipt-json')!
    expect(pre.tabIndex).toBe(0)
    expect(pre.getAttribute('aria-label')).toBe('수신 JSON')
    expect(pre.getAttribute('role')).toBeNull()

    const list = view.container.querySelector<HTMLOListElement>('.wh-receipts ol')!
    expect(list.tabIndex).toBe(0)
    expect(list.getAttribute('aria-label')).toBe('수신 시각')
    expect(list.getAttribute('role')).toBeNull()

    // Copy button shows feedback and resets back to 'JSON 복사' after 1500ms
    const copyBtn = view.getByRole('button', { name: 'JSON 복사' })
    await act(async () => { fireEvent.click(copyBtn) })
    expect(copySpy).toHaveBeenCalledTimes(1)
    expect(copyBtn.textContent).toContain('복사됨')
    await act(async () => { vi.advanceTimersByTime(1500) })
    expect(copyBtn.textContent).toContain('JSON 복사')

    // Failure feedback also resets cleanly
    await act(async () => { fireEvent.click(copyBtn) })
    expect(copyBtn.textContent).toContain('복사 실패 · 직접 선택해 주세요')
    await act(async () => { vi.advanceTimersByTime(1500) })
    expect(copyBtn.textContent).toContain('JSON 복사')
  })
})
