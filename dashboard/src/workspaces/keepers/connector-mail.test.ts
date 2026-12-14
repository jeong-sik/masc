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

  it('keeps adjacent and nested lines separate in an HTML-only message', () => {
    const view = show('microsoft_get_message', { ...mail, body: {
      contentType: 'html',
      content: '<div>Room 3</div><div>14 people<div>Doors open 19:00</div><div>20:00 show starts</div></div>',
    } })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    for (const line of ['Room 3', '14 people', 'Doors open 19:00', '20:00 show starts']) {
      expect(getComputedStyle(view.getByText(line)).display).toBe('block')
    }
  })

  it('keeps mixed text and HTML in order and switches only matching alternatives', () => {
    const plain = (content: string) => ({ mime_type: 'text/plain', body: { content } })
    const markup = (content: string) => ({ mime_type: 'text/html', body: { content } })
    const view = show('gmail_get_thread', { messages: [
      { id: 'a', subject: 'Entry', payload: { mime_type: 'multipart/mixed', parts: [
        plain('<b>Intro</b>'),
        { mime_type: 'multipart/alternative', parts: [plain('Body'), markup('<strong>Rich</strong>')] },
        markup('<i>Aside</i>'), plain('End'),
      ] } },
      { id: 'b', subject: 'Other' },
    ] })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    const contents = () => view.container.querySelector('.cm-content')?.textContent
    expect(contents()).toMatch(/<b>Intro<\/b>\s*Body\s*Aside\s*End/)
    expect(view.queryByText('Rich')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(contents()).toMatch(/<b>Intro<\/b>\s*Rich\s*Aside\s*End/)
    expect(view.getByText('Rich').tagName).toBe('STRONG')
    expect(view.queryByText('Body')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('table').textContent).toMatch(/<b>Intro<\/b>\s+Body\s+End/)
    expect(view.getByRole('table').textContent).not.toMatch(/<i>|<strong>/)
  })

  it.each([
    { mimeType: 'text/plain', body: { data: Buffer.from([0xff]).toString('base64url') } },
    { mimeType: 'text/plain', body: { data: '', size: 1 } },
    { mime_type: 'text/html', body: { base64_url_content: Buffer.from('truncated').toString('base64url'), size: 20 } },
  ])('marks a missing message part in place in both views (%#)', part => {
    const view = show('gmail_get_message', { id: 'm', payload: { headers, mimeType: 'multipart/mixed', parts: [
      { mimeType: 'text/plain', body: { content: 'Before' } },
      part,
      { mimeType: 'multipart/alternative', parts: [
        { mimeType: 'text/plain', body: { content: 'After' } },
        { mimeType: 'text/html', body: { content: '<b>Formatted</b>' } },
      ] },
    ] } })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    const contents = () => view.container.querySelector('.cm-content')?.textContent
    expect(contents()).toMatch(/Before\s*본문 일부를 표시할 수 없습니다\.\s*After/)
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(contents()).toMatch(/Before\s*본문 일부를 표시할 수 없습니다\.\s*Formatted/)
    expect(contents()).not.toContain('truncated')
  })

  it('uses a readable alternative without marking blank parts or attachments as missing text', () => {
    const invalid = { mimeType: 'text/plain', body: { data: '_w' } }
    const view = show('gmail_get_message', { id: 'm', payload: { headers, mimeType: 'multipart/mixed', parts: [
      { ...invalid, filename: 'agenda.txt' },
      { mimeType: 'text/plain', body: { data: '', size: 0 } },
      { mimeType: 'multipart/alternative', parts: [
        invalid,
        { mimeType: 'text/html', body: { content: '<strong>Doors</strong>' } },
      ] },
    ] } })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    expect(view.getByText('Doors').tagName).toBe('STRONG')
    expect(view.getByText('agenda.txt')).toBeTruthy()
    expect(view.queryByText('본문 일부를 표시할 수 없습니다.')).toBeNull()
  })

  it('marks unnamed attachments on cards and in the table without rendering handles or file contents', () => {
    const parts = [
      { headers: [{ name: 'Content-Disposition', value: 'Attachment; size=6' }], body: { content: 'hidden-file' } },
      { body: { attachment_id: 'private-handle', content: 'hidden-file' } },
      { body: { attachmentId: 'private-handle', content: 'hidden-file' } },
    ]
    const messages = parts.map((part, i) => ({
      id: String(i), payload: { mimeType: 'text/plain', ...part },
    }))
    const view = show('gmail_list_messages', { messages })
    expect(view.getAllByText('첨부 있음')).toHaveLength(parts.length)
    expect(view.container.textContent).not.toMatch(/private-handle|hidden-file/)
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getAllByText('첨부 있음')).toHaveLength(parts.length)
    expect(view.container.textContent).not.toMatch(/private-handle|hidden-file/)
  })

  it('opens an HTML-only message even without headers and rejects a malformed sibling', () => {
    const body = { id: 'b', payload: { mime_type: 'text/html', body: { content: '<p>Body</p>' } } }
    const view = show('gmail_get_message', body)
    fireEvent.click(view.getByRole('button', { name: '제목 없음 여기서 보기' }))
    expect(view.getByText('Body').tagName).toBe('P')
    const mixed = { structuredContent: { messages: [body, { id: 'bad' }] } }
    expect(connectorResult('gmail_list_messages', JSON.stringify(mixed))).toBeNull()
  })

  it('keeps Outlook categories literal even when they coincide with Gmail system labels', () => {
    const view = show('microsoft_list_messages', { value: [
      { id: 'm', subject: 'A', categories: ['UNREAD', 'STARRED', 'SENT'] },
      { id: 'n', subject: 'B', isRead: true },
    ] })
    for (const tag of ['UNREAD', 'STARRED', 'SENT', '읽음']) expect(view.getByText(tag)).toBeTruthy()
    expect(view.queryByRole('img', { name: '별표' })).toBeNull()
    expect(view.container.textContent).not.toMatch(/읽지 않음|보낸편지함/)
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('table').textContent).not.toMatch(/읽지 않음|보낸편지함/)
  })

  it('disambiguates Outlook contacts only when expanded, even without a body, and omits Bcc', () => {
    const contact = (address: string) => ({ emailAddress: { name: 'Alex', address } })
    const view = show('microsoft_get_message', {
      id: 'm', subject: 'Entry', from: contact('sender@example.org'),
      toRecipients: [contact('one@example.org'), contact('two@example.org')],
      ccRecipients: [contact('copy@example.org')], bccRecipients: [contact('private@example.org')],
    })
    expect(view.getByText('Alex')).toBeTruthy()
    expect(view.container.textContent).not.toContain('@')
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    for (const who of ['sender', 'one', 'two', 'copy']) expect(view.container.textContent).toContain(who + '@example.org')
    expect(view.container.textContent).not.toContain('private@example.org')
    fireEvent.click(view.getByRole('button', { name: 'Entry 접기' }))
    expect(view.container.textContent).not.toContain('@')
  })

  it('combines a normalized text body with a single MIME HTML alternative', () => {
    const view = show('gmail_get_message', { id: 'm', subject: 'Entry', plaintextBody: 'Plain', payload: {
      mimeType: 'text/html', body: { content: '<i>Formatted</i>' },
    } })
    fireEvent.click(view.getByRole('button', { name: 'Entry 여기서 보기' }))
    expect(view.getByText('Plain')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '서식 보기' }))
    expect(view.getByText('Formatted').tagName).toBe('I')
  })

  it('allows opening just the Outlook sender address when no other details are present', () => {
    const view = show('microsoft_get_message', {
      id: 'm', sender: { emailAddress: { name: 'Alex', address: 'sender@example.org' } },
    })
    expect(view.getByText('Alex')).toBeTruthy()
    expect(view.container.textContent).not.toContain('@')
    fireEvent.click(view.getByRole('button', { name: '제목 없음 여기서 보기' }))
    expect(view.getByText('sender@example.org')).toBeTruthy()
  })
})
