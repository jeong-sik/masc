import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function preview(name: string, result: unknown) {
  const value = connectorResult(name, JSON.stringify({ structuredContent: result }))
  if (!value) throw new Error('Expected a workspace presentation for ' + name)
  return render(html`<${ConnectorOutput} result=${value} inChat=${true}><pre>원문</pre><//>`)
}

describe('Workspace connector projections', () => {
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
  })

  it('shows channel context and preserves literal Slack markup without fetching anything', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = preview('slack_search_messages', { messages: { matches: [
      { channel: { name: 'studio' }, user: 'Jae', text: '<img src="x"/>', permalink: 'https://demo.slack.com/archives/A' },
      { channel: 'support', user: 'Yun', text: 'Hello', permalink: 'https://demo.slack.com.invalid/' },
    ] } })
    expect(view.getByText('#studio')).toBeTruthy()
    expect(view.getByText('<img src="x"/>')).toBeTruthy()
    expect(view.container.querySelector('img')).toBeNull()
    expect(view.getAllByRole('link')).toHaveLength(1)
    expect(view.getByRole('link', { name: 'Jae' }).getAttribute('href')).toBe('https://demo.slack.com/archives/A')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('keeps a file-only Slack message and named reactions without exposing private file URLs or reactors', () => {
    const view = preview('slack_search_messages', { messages: { matches: [{
      ts: '1704067200.000123', text: '', username: 'fallback', user_profile: { display_name: 'Mira' },
      files: [{ title: 'schedule.png', permalink: 'https://studio.slack.com/files/F1',
        url_private: 'https://files.slack.com/private', thumb_360: 'https://other.example/image' }],
      reactions: [{ name: 'eyes', count: 4, users: ['U123'] }, { name: 'team_wave', count: 2 }],
    }] } })
    const card = within(view.getByRole('region'))
    expect(card.getByText('Mira')).toBeTruthy()
    expect(card.getByRole('link', { name: 'schedule.png' }).getAttribute('href')).toBe('https://studio.slack.com/files/F1')
    expect(card.getByRole('group', { name: '메시지 반응' }).textContent).toContain(':team_wave: 2')
    expect(card.getByText('👀 4')).toBeTruthy()
    expect(view.container.innerHTML).not.toMatch(/U123|files.slack.com|other.example/)
    expect(view.container.querySelector('time')?.dateTime).toBe('2024-01-01T00:00:00.000123Z')
  })

  it('keeps all Slack files when drilling from the chart into an otherwise empty message', () => {
    const file = (name: string) => ({ name, permalink: 'https://demo.slack.com/files/' + name })
    const common = { user: 'Mina', channel: 'builds', ts: '1704150000.000123', timestamp: '2024-01-01T23:00:00Z' }
    const view = preview('slack_search_messages', { messages: { matches: [
      { ...common, files: ['one', 'two', 'three', 'four'].map(file) },
      { ...common, files: [file('five')], ts: '1704150002.000123' },
    ] } })
    expect(view.queryByText('2024-01-01')).toBeNull()
    expect(view.getByText(/첨부 4개 중 3개/)).toBeTruthy()
    expect(view.queryByRole('link', { name: 'four' })).toBeNull()
    fireEvent.click(view.getAllByRole('button', { name: /Mina 여기서 보기/ })[0]!)
    expect(view.getByRole('link', { name: 'four' })).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“#builds” 2건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getByRole('link', { name: 'four' }).getAttribute('href')).toBe(file('four').permalink)
    expect(table.getByRole('link', { name: 'five' })).toBeTruthy()
  })

  it('links a PR and its author independently and keeps the exact edit totals', () => {
    const view = preview('github_get_pr_info', {
      number: 31, title: 'Schedules', state: 'open', html_url: 'https://github.com/team/shows/pull/31',
      user: { id: 157, html_url: 'https://github.com/unknown' },
      author: { login: 'mira', url: 'https://github.com/mira', avatar_url: 'https://avatars.githubusercontent.com/u/8' },
      labels: [{ name: 'preview' }, { name: 'scheduling' }], additions: 0, deletions: 2,
    })
    expect(view.getByRole('link', { name: 'mira' }).getAttribute('href')).toBe('https://github.com/mira')
    expect(view.getByText('team/shows')).toBeTruthy()
    expect(view.getByText('preview')).toBeTruthy()
    expect(view.getByRole('img', { name: '추가 0줄, 삭제 2줄' })).toBeTruthy()
    expect(view.container.querySelector('img')).toBeNull()
  })

  it('uses the recorded Drive owner and keeps precise byte counts in the details', () => {
    const view = preview('googledrive_search_files', { files: [{
      id: 'mix', title: 'Notes', fileSize: '1048576', ownerName: 'Yun',
      thumbnailLink: 'https://lh3.googleusercontent.com/image',
      owners: [{ displayName: 'Another owner', photoLink: 'https://lh3.googleusercontent.com/photo' }],
    }] })
    expect(view.getByText('Yun')).toBeTruthy()
    expect(view.queryByRole('button', { name: /프로필 사진/ })).toBeNull()
    expect(view.getByText('1 MiB')).toBeTruthy()
    expect(view.getByRole('button', { name: 'Notes 이미지 불러오기' })).toBeTruthy()
    expect(view.container.querySelector('img')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Notes 여기서 보기' }))
    expect(view.getByText('1048576 B')).toBeTruthy()
  })

  it('keeps Slack text and exact send times in channel drilldown for the same author', () => {
    const messages = [{ text: 'First', ts: '1704067200.000123' }, { text: 'Second', ts: '1704067201.000456' }]
      .map(message => ({ ...message, channel: 'builds', user: 'Teo' }))
    const view = preview('slack_conversations_history', { messages })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“#builds” 2건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('First')).toBeTruthy()
    expect(table.getByText('Second')).toBeTruthy()
    expect(table.getByText('2024-01-01T00:00:00.000123Z')).toBeTruthy()
    expect(table.getByText('2024-01-01T00:00:01.000456Z')).toBeTruthy()
  })

  it('separates completed, outstanding, and unspecified tasks in the chart', () => {
    const data = [false, true, undefined].map((completed, i) => ({ gid: String(i), name: 'Review ' + i, completed }))
    const view = preview('asana_get_tasks', { data })
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.click(view.getByRole('button', { name: '“미완료” 1건 표로 보기' }))
    expect(within(view.getByRole('table')).getByText('Review 0')).toBeTruthy()
    expect(view.queryByText('Review 1')).toBeNull()
  })

  it('reads Gmail threads and never interprets the optional HTML body', () => {
    const view = preview('gmail_search_threads', { threads: [{ viewUrl: 'https://mail.google.com/mail/u/0/#inbox/test',
      messages: [
        { id: 'a', subject: 'Agenda', sender: 'Yun', snippet: 'First', htmlBody: '<h1>Danger</h1>' },
        { id: 'b', payload: { headers: [{ name: 'Subject', value: 'Re' }, { name: 'From', value: 'Kim' }] } },
      ],
    }] })
    expect(view.getByRole('link', { name: 'Agenda' })).toBeTruthy()
    expect(view.getByText('Kim')).toBeTruthy()
    expect(view.queryByText('Danger')).toBeNull()
  })

  it('reads tab text, keeps document order and opens the original source only on request', () => {
    const tabs = ['Design', 'Review'].map(title => ({ title, documentTab: { body: { content: [{
      paragraph: { elements: [{ textRun: { content: title + ' ' } }, { textRun: { content: 'notes' } }] },
    }] } } }))
    const view = preview('googledocs_read_doc', { content: { documentId: 'ABC', title: 'Draft', tabs } })
    expect(view.getByRole('link', { name: 'Draft' }).getAttribute('href')).toBe('https://docs.google.com/document/d/ABC/edit')
    expect(view.getByText('Design notes')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '다음 페이지' }))
    expect(view.getByText('Review notes')).toBeTruthy()
    expect(view.queryByText('Design notes')).toBeNull()
    fireEvent.change(view.getByRole('combobox', { name: '페이지 이동' }), { target: { value: '0' } })
    expect(view.getByText('Design notes')).toBeTruthy()
  })

  it('walks Docs tables, child tabs and siblings in reading order', () => {
    const line = (content: string) => ({ paragraph: { elements: [{ textRun: { content } }] } })
    const table = { table: { tableRows: [{ tableCells: [{ content: [line('B')] }] }] } }
    const view = preview('googledocs_read_doc', { title: 'Guide', tabs: [
      { title: 'Top', documentTab: { body: { content: [line('A'), table, line('C')] } },
        childTabs: [{ title: 'Nested', documentTab: { body: { content: [line('D')] } } }] },
      { title: 'End', text: 'E' },
    ] })
    expect(view.getByText('A B C')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '다음 페이지' }))
    expect(view.getByText('D')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '다음 페이지' }))
    expect(view.getByText('E')).toBeTruthy()
  })

  it('reads grouped shapes and table cells on a slide', () => {
    const text = (content: string) => ({ text: { textElements: [{ textRun: { content } }] } })
    const view = preview('googleslides_read_presentation', { title: 'Presentation', slides: [{ pageElements: [
      { elementGroup: { children: [{ shape: text('Title') }] } },
      { table: { tableRows: [{ tableCells: [text('Cell')] }] } },
    ] }] })
    expect(view.getByText('Title Cell')).toBeTruthy()
  })

  const examples: Array<[string, unknown, string]> = [
    ['microsoft_list_messages', { value: [{ id: '1', subject: 'Draft', from: { emailAddress: { name: 'Alex' } } }] }, 'Alex'],
    ['resend_list_emails', { data: [{ id: '2', subject: 'Report', last_event: 'delivered' }] }, 'delivered'],
    ['notion_notion-search', { results: [{ id: '2', properties: { Title: {
      type: 'title', title: [{ plain_text: 'All ' }, { plain_text: 'hands' }],
    } } }] }, 'All hands'],
    ['google_search', { items: [{ title: 'Search', snippet: 'Summary', link: 'https://example.test' }] }, 'Summary'],
    ['googlecalendar_list_events', { items: [{ id: 'one', start: { date: '2026-01-02' }, summary: 'Review' }] }, '2026-01-02'],
    ['microsoft_list_drive_items', { value: [{ id: '3', name: 'Capital', folder: {} }] }, '폴더'],
    ['icloud_list_files', { files: [{ id: '4', name: 'Mix.wav', size: 0 }] }, '0 B'],
    ['dropbox_list_folder', { entries: [{ id: '99', name: 'Notes', path_display: '/team/Notes' }] }, '/team/Notes'],
    ['ppt_read_presentation', { title: 'Reports', slides: [{ title: 'May', text: 'Monthly totals' }] }, 'Monthly totals'],
    ['docs_read_pages', { title: 'Guide', pages: [{ text: 'Booklet' }] }, 'Booklet'],
    ['hwp_read_document', { title: '보고서', text: '총계' }, '총계'],
    ['googleslides_read_presentation', { content: { title: 'Deck', slides: [
      { pageElements: [{ shape: { text: { textElements: [{ textRun: { content: 'Q3' } }] } } }] },
    ] } }, 'Q3'],
  ]
  it.each(examples)('presents %s with its own fields', (name, data, expected) => {
    expect(preview(name, data).getByText(expected)).toBeTruthy()
  })

  it('leaves unexpected or incomplete records in the original viewer', () => {
    for (const [name, data] of [
      ['another_slack_search_messages', { messages: [{ user: 'Y', text: 'Hi' }] }],
      ['slack_search_messages', { ok: false, messages: [] }],
      ['asana_get_tasks', { data: [{ name: 'Task' }] }],
      ['gmail_search_threads', { threads: [{ messages: [{ id: '1', subject: 'Title' }, null] }] }],
      ['resend_list_emails', { data: [{ subject: 'Draft', error: 'invalid' }] }],
      ['googledocs_read_doc', { content: { title: 'Doc', error: 'denied', text: 'secret' } }],
      ['googledocs_read_doc', { title: 'Doc', tabs: [{ title: 'Top', childTabs: [null] }] }],
      ['googleslides_read_presentation', { title: 'Data', slides: [{ pageElements: [{ elementGroup: {} }] }] }],
      ['hwp_read_document', { title: 'Data', path: '/private/data.hwp' }],
      ['ppt_read_slides', { title: 'Deck', slides: [{ text: 'Title' }, null] }],
    ] as const) expect(connectorResult(name, JSON.stringify(data))).toBeNull()
  })
})
