// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { connectorResult } from './connector-results'
import { ConnectorOutput } from './connector-result-cards'

const mail = {
  id: 'm', display_url: 'https://mail.google.com/mail/u/0/#inbox/test', from_: 'Ji Kim', subject: 'Entry',
  is_read: false, to: ['Guest'], cc: ['Studio'], bcc: ['Private'], labels: ['INBOX', 'STARRED'],
  email_ts: '2026-01-01T12:30:00Z', snippet: 'Tomorrow…',
}
const headers = [{ name: 'Subject', value: 'Entry' }, { name: 'FROM', value: 'Ji Kim' }]
function show(tool: string, value: unknown) {
  const result = connectorResult(tool, JSON.stringify({ structuredContent: value }))
  if (!result) throw new Error('Missing message')
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}

describe('Local mail reading', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals() })

  it('uses the Gmail search envelope without issuing a read and shows attachments including zero-byte files', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = show('gmail_search_emails', { emails: [{
      ...mail, inline_images: [{ filename: 'map.webp', content_location: 'https://example.org/inline' }],
      attachments: [{ filename: 'note.txt', size_bytes: 0, attachment_id: 'private-handle' }],
    }], next_page_token: 'private-token' })
    expect(view.getByRole('link', { name: 'Entry' }).getAttribute('href')).toBe(mail.display_url)
    for (const text of ['Ji Kim', '읽지 않음', '받은편지함', 'Guest', 'note.txt', '0 B', 'map.webp', '본문 삽입', '다음 페이지가 있습니다.']) {
      expect(view.getByText(text)).toBeTruthy()
    }
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    expect(view.getByText('Studio')).toBeTruthy()
    expect(view.container.textContent).not.toMatch(/Private|private-handle|private-token/)
    expect(view.container.querySelector('img')).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('reads nested message text before HTML and never takes the contents of a text attachment for the message', () => {
    const view = show('gmail_read_email_thread', { messages: [{ id: 'm', payload: {
      headers, mime_type: 'multipart/mixed', parts: [
        { mime_type: 'text/plain', filename: 'artist.txt', body: { content: 'Not message text', size: 16 } },
        { mime_type: 'multipart/alternative', parts: [
          { mime_type: 'text/html', body: { content: '<b>alternative</b>' } },
          { mime_type: 'text/plain', body: { content: 'Hello from the venue' } },
        ] },
      ],
    } }] })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    expect(view.getByText('artist.txt')).toBeTruthy()
    expect(view.getByText('Hello from the venue')).toBeTruthy()
    expect(view.container.textContent).not.toMatch(/Not message text|alternative/)
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(view.getByText('alternative').tagName).toBe('B')
    expect(view.queryByText('Hello from the venue')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '일반 텍스트 보기' }))
    expect(view.getByText('Hello from the venue')).toBeTruthy()
  })

  it('decodes UTF-8 from a Gmail REST body and applies the existing masking rules to the decoded value', () => {
    const read = (text: string) => show('gmail_get_message', { id: 'm', payload: {
      headers, mimeType: 'text/plain', body: { data: Buffer.from(text).toString('base64url') },
    } })
    const valid = read('입장 시간')
    expect(valid.getByText('입장 시간')).toBeTruthy()
    valid.unmount()
    const masked = read('ghp_' + 'a'.repeat(36))
    expect(masked.container.textContent).not.toContain('ghp_')
  })

  it.each([
    ['gmail_read_email', { payload: { mime_type: 'text/html', body: { content: '<b>Gate</b><img src="https://example.org/pixel">' } } }],
    ['microsoft_get_message', { body: { contentType: 'html', content: '<b>Gate</b><form><input autofocus></form>' } }],
    ['resend_get_email', { html: '<b>Gate</b><iframe src="https://example.org/pixel"></iframe>' }],
  ] as const)('rebuilds only passive HTML in %s after opening the message', (tool, more) => {
    vi.stubGlobal('fetch', vi.fn())
    const view = show(tool, { ...mail, ...more })
    expect(view.queryByText('Gate')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    expect(view.getByText('Gate').tagName).toBe('B')
    expect(view.container.querySelector('form,img,iframe,input')).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })
})
