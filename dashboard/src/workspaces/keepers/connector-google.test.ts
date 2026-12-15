// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'
import { callScopes } from './connector-timeline-scope'
import type { KeeperToolCallEntry } from './types'

const read = (tool: string, structuredContent: unknown, input?: unknown) =>
  connectorResult(tool, { resultType: 'complete', content: [], structuredContent }, input)

const open = (tool: string, data: unknown, input?: unknown) => {
  const result = read(tool, data, input)
  expect(result).toBeTruthy()
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}

describe('Google Workspace reads', () => {
  afterEach(cleanup)

  it('keeps Drive text, Markdown and discussion with the matching file', () => {
    const viewUrl = 'https://drive.google.com/file/d/first/view'
    const data = { viewUrl, title: 'Notes.md', fileContent: '# Decisions\n**Ready**',
      commentThreads: [{ status: 'OPEN', headPost: { authorName: 'Jo', content: 'Ship?' },
        replies: [{ authorName: 'Bo', content: 'Friday' }] }] }
    const tool = 'googledrive_read_file_content'
    const view = open(tool, data, JSON.stringify({ fileId: 'first' }))
    expect(view.getByRole('link', { name: 'Notes.md' }).getAttribute('href')).toBe(viewUrl)
    expect(view.getByText('Ready').tagName).toBe('STRONG')
    fireEvent.click(view.getByLabelText('다음 페이지'))
    expect(view.getByText(/Ship\?/).textContent).toContain('Bo\nFriday')
    expect(read(tool, data, { fileId: 'second' })).toMatchObject({ href: null })
    expect(read(tool, { ...data, commentsNotSupported: true })).toBeNull()
    expect(read(tool, { ...data, commentThreads: [{ headPost: { error: true } }] })).toBeNull()
    expect(read(tool, { title: 'Unsupported', textFormattingNotSupported: true, commentsNotSupported: true }))
      .toMatchObject({ note: expect.stringMatching(/본문.*댓글/) })
    expect(read(tool, { title: 'Empty', fileContent: '' })).toMatchObject({ pages: [{ text: '' }] })
    expect(read(tool, { title: 'Missing' })).toBeNull()
  })

  it('reads only returned permissions, revisions and shared drive capabilities', () => {
    expect(read('googledrive_get_file_permissions', { permissions: [
      { type: 'user', displayName: 'Jo', role: 'writer' }, { type: 'anyone', role: 'reader' },
    ] })).toMatchObject({ items: [{ title: 'Jo', metadata: { access: '편집자' } }, { title: '모든 사용자' }] })
    expect(read('googledrive_list_file_revisions', { revisions: [{ id: '12', lastModifyingUserName: 'Bo', pinned: true }] }))
      .toMatchObject({ items: [{ title: '수정본 12', metadata: { status: '고정됨', editor: 'Bo' } }] })
    expect(read('googledrive_get_file_permissions', {
      permissions: [{ id: 'anyoneWithLink', type: 'anyone', role: 'reader', view: 'metadata' }],
    })).toMatchObject({ items: [{ title: '링크가 있는 모든 사용자', metadata: { access: '뷰어 · 메타데이터만' } }] })
    const drive = { name: 'Studio', id: 'a', restrictions: { driveMembersOnly: true } }
    expect(read('googledrive_get_shared_drive_metadata', drive, { sharedDriveId: 'b' })).toBeNull()
    for (const result of [read('googledrive_list_shared_drives', { sharedDrives: [drive] }),
      read('googledrive_get_shared_drive_metadata', drive)]) {
      expect(result).toMatchObject({ items: [{ title: 'Studio', metadata: { access: '멤버 전용' } }] })
    }
  })

  it('keeps sheet zero, separate offsets and typed values, without evaluating a formula', () => {
    const content = { spreadsheetId: 'abc', properties: { title: 'Index' }, sheets: [
      { properties: { sheetId: 0, title: 'Stock', gridProperties: { rowCount: 4, columnCount: 4 } }, data: [
        { rowData: [{ values: [{ formattedValue: '42', userEnteredValue: { formulaValue: '=3*14' } }, {}] }] },
        { startColumn: 2, startRow: 3, rowData: [{ values: [{ effectiveValue: { numberValue: 0 } },
          { effectiveValue: { boolValue: false } }] }] },
      ] },
    ] }
    const data = { content }
    const tool = 'googlesheets_get_spreadsheet'
    const result = read(tool, data)
    expect(result).toMatchObject({ items: [{ title: 'Stock', href: 'https://docs.google.com/spreadsheets/d/abc/edit#gid=0',
      grids: [{ range: 'Stock · R1C1', rows: [['42', null]] }, { range: 'Stock · R4C3', rows: [[0, false]] }] }] })
    expect(JSON.stringify(result)).not.toContain('=3*14')
    expect(read(tool, data, { spreadsheetId: 'other' })).toBeNull()
    expect(read(tool, data, { fields: ['sheets.data.rowData.values.formattedValue'] })).toMatchObject({
      items: [{ grids: [{ range: 'Stock · 시작 위치 미제공' }, { range: 'Stock · R4C3' }] }],
    })
    expect(open(tool, data).getByRole('table', { name: 'Stock · R4C3' })).toBeTruthy()
  })

  it('reads slide alt text and waits for an explicit request before loading thumbnails', () => {
    const content = { objectId: 'p1', pageElements: [{ image: {}, description: 'Spring' },
      { shape: { text: { textElements: [{ textRun: { content: 'Plan' } }] } } }] }
    const input = { presentationId: 'deck', pageId: 'p1' }
    expect(read('googleslides_read_slide_page', { content }, input))
      .toMatchObject({ pages: [{ text: '이미지 · Spring\nPlan' }], href: expect.stringContaining('/deck/edit#slide=id.p1') })
    expect(read('googleslides_read_slide_page', { content }, { pageId: 'p2' })).toBeNull()
    for (const page of [{ presentationId: 'other', content }, { content: { ...content, presentationId: 'other' } }]) {
      expect(read('googleslides_read_slide_page', page, input)).toBeNull()
    }
    const tool = 'googleslides_read_slide_page_thumbnail'
    const data = { contentUrl: 'https://lh3.googleusercontent.com/slide', widthPx: 400, heightPx: 240 }
    const view = open(tool, data)
    expect(view.queryByAltText('슬라이드')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /이미지 불러오기/ }))
    expect(view.getByAltText('슬라이드').getAttribute('src')).toBe(data.contentUrl)
    expect(read(tool, { ...data, contentUrl: 'https://example.org/page' })).toBeNull()
  })

  it('keeps drafts, omissions, labels and actions distinct from delivered mail', () => {
    const id = 'draft1'
    const draft = { id, subject: 'Hello', plaintextBody: 'Review' }
    expect(read('gmail_get_draft', draft)).toMatchObject({ items: [{ title: 'Hello', mail: { labels: ['임시보관'] } }] })
    expect(read('gmail_get_draft', draft, { draftId: 'unrelated' })).toBeNull()
    expect(read('gmail_list_drafts', { drafts: [{ draft_id: id, message_id: 'another', subject: 'Saved' }],
      unavailable_draft_count: 1, next_page_token: 'next' })).toMatchObject({
      items: [{ title: 'Saved' }], note: expect.stringContaining('1건'), page: { more: true },
    })
    expect(read('gmail_list_drafts', { unavailable_draft_count: 3, next_page_token: 'next' }))
      .toMatchObject({ items: [], note: expect.stringContaining('3건'), page: { more: true } })
    expect(read('gmail_list_drafts', { unavailable_draft_count: -1 })).toBeNull()
    expect(read('gmail_list_drafts', { drafts: [{ message_id: 'another' }] })).toBeNull()
    const view = open('gmail_list_drafts', { drafts: [{ id, toRecipients: ['one@example.org'] }],
      omittedContent: { omittedReasonCounts: [{ reason: 'SPAM', omittedCount: 2 }] } })
    expect(view.getByText(/임시 메일 최소 2건/)).toBeTruthy()
    expect(view.getByText('one@example.org')).toBeTruthy()
    expect(read('gmail_list_labels', { labels: [{ labelId: 'inbox', name: 'Inbox', messagesUnread: 0 }] }))
      .toMatchObject({ items: [{ title: 'Inbox', metadata: { unread: '0' } }] })
    expect(read('gmail_list_filters', { filters: [{ id: '1', criteria: { subject: 'Alert',
        containWords: ['receipt', 'bill'], doesNotContainWords: ['refund'] },
      action: { addLabelIds: ['IMPORTANT'], removeLabelIds: ['INBOX'] } }] }))
      .toMatchObject({ items: [{ title: 'Alert', excerpt: '포함 receipt 또는 bill · 제외 refund', metadata: { labels: '+ 중요 · − 받은편지함' } }] })
  })

  it('keeps the Gmail lower bound separate from pages, visible messages and omitted threads', () => {
    const estimate = '9007199254740993'
    const view = open('gmail_search_threads', { resultCountEstimate: estimate, nextPageToken: 'p2',
      omittedContent: { omittedReasonCounts: [{ reason: 'SPAM', omittedCount: 5 }] } })
    expect(view.getByText('검색된 대화 최소 ' + estimate + '건')).toBeTruthy()
    expect(view.getByText(/대화 최소 5건/)).toBeTruthy()
    expect(view.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    const end = read('gmail_search_threads', { resultCountEstimate: '500' })
    expect(end).toMatchObject({ items: [], page: { more: false } })
    expect(end?.kind === 'list' && end.page?.total).toBeUndefined()
  })

  it('marks unverified calendar availability even when there are no free slots', () => {
    expect(read('googlecalendar_list_calendars', { calendars: [{ id: 'primary', summary: 'Studio', timeZone: 'Asia/Seoul' }] }))
      .toMatchObject({ items: [{ title: 'Studio', metadata: { timeZone: 'Asia/Seoul' } }] })
    const tool = 'googlecalendar_suggest_time'
    const start = { dateTime: '2026-12-14T08:00:00Z' }
    const end = { dateTime: '2026-12-14T09:00:00Z' }
    const omittedAttendees = ['private@example.org']
    expect(read(tool, { timeSlots: [{ start, end }], omittedAttendees }))
      .toMatchObject({ items: [{ agenda: { time: expect.any(String) } }], note: expect.stringContaining('1명') })
    const view = open(tool, { omittedAttendees })
    expect(view.getByText(/1명의 일정/)).toBeTruthy()
    expect(view.container.textContent).not.toContain(omittedAttendees[0])
    expect(read(tool, { timeSlots: [{ start: end, end: start }] })).toBeNull()
  })

  it('renders Chat Markdown and quoted attribution, reactions and attachment names, with no fabricated permalink', () => {
    const message = { messageId: 'spaces/a/messages/1', plaintextBody: '**Ready**', sender: { displayName: 'Jo' },
      quotedMessageMetadata: { plaintextBody: 'Check', sender: 'Bo' },
      attachments: [{ filename: 'notes.pdf' }], reactionSummaries: [{ emoji: '👏', count: 2 }] }
    const data = { messages: [message], nextPageToken: 'keep-out' }
    const view = open('googlechat_list_messages', data)
    expect(view.getByText('Ready').tagName).toBe('STRONG')
    expect(view.getByText('Check').closest('blockquote')?.textContent).toContain('Bo')
    expect(view.getByText('👏 2')).toBeTruthy()
    expect(view.getByText('notes.pdf')).toBeTruthy()
    expect(view.container.textContent).not.toContain('keep-out')
    const forwarded = open('googlechat_list_messages', { messages: [{ messageId: 'spaces/a/messages/2',
      quotedMessageMetadata: { quoteType: 'FORWARD', sender: 'Bo', attachments: [{ filename: 'cover.png' }],
        forwardedMetadata: { conversationDisplayName: 'Studio' } } }] })
    expect(forwarded.getByText('cover.png').closest('blockquote')?.textContent).toContain('Studio')
    expect(read('googlechat_search_messages', data)).toMatchObject({ items: [{ title: 'Jo', href: null }], page: { more: true } })
    expect(read('googlechat_search_messages', { nextPageToken: 'continued' })).toMatchObject({ items: [], page: { more: true } })
    expect(read('googlechat_search_messages', { wrong: [] })).toBeNull()
  })

  it('distinguishes contacts, conversation membership and thread notification settings', () => {
    const person = { name: 'Mina', email: 'one@example.org' }
    for (const result of [read('googlecontacts_get_user_profile', { name: person.name, emailAddress: person.email }),
      read('googlecontacts_search_contacts', { results: [person] }),
      read('googlecontacts_search_directory_people', { results: [person] })]) {
      expect(result).toMatchObject({ items: [{ title: 'Mina', metadata: { email: person.email } }] })
    }
    expect(read('googlecontacts_search_contacts', { contacts: [{ ...person, photos: [
      { default: true, url: 'https://lh3.googleusercontent.com/default' }, { url: 'https://lh3.googleusercontent.com/mina' },
    ] }] })).toMatchObject({ items: [{ portrait: 'https://lh3.googleusercontent.com/mina' }] })
    const view = open('googlecontacts_search_contacts', { contacts: [{ ...person,
      photos: [{ url: 'https://lh3.googleusercontent.com/mina' }] }, { name: 'Bo' }] })
    expect(view.container.querySelector('img.cr-avatar')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    fireEvent.click(view.getByRole('button', { name: '프로필 사진 보기' }))
    expect(view.container.querySelector('img.cr-avatar')?.getAttribute('src')).toBe('https://lh3.googleusercontent.com/mina')
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.container.querySelector('img.cr-avatar')?.getAttribute('src')).toBe('https://lh3.googleusercontent.com/mina')
    expect(read('googlechat_list_memberships', { memberships: [{ member: { displayName: 'Mina' }, role: 'ROLE_MEMBER' }],
      groupMemberships: [{ groupId: 'groups/1' }] })).toMatchObject({ items: [{ title: 'Mina' }, { title: 'groups/1' }] })
    expect(read('googlechat_search_conversations', { conversations: [{ displayName: 'Room', conversationId: 'spaces/a' }] }))
      .toMatchObject({ items: [{ title: 'Room' }] })
    expect(read('googlechat_get_notification_settings', { threadId: 'spaces/a/threads/1', followState: 'FOLLOWING' }))
      .toMatchObject({ items: [{ title: '스레드 알림', metadata: { status: 'FOLLOWING' } }] })
  })

  it('keeps Google Tasks lists, incomplete tasks, and continuation metadata distinct', () => {
    const task = { id: 'task-a', title: 'Board notes', completed: false, deadlineDate: '2026-12-21',
      taskListId: 'list-a', link: 'https://tasks.google.com/task/task-a' }
    expect(read('googletasks_list_task_lists', { taskLists: [{ id: 'list-a', title: 'Design' }], hasMoreItems: true }))
      .toMatchObject({ items: [{ title: 'Design' }], page: { more: true } })
    expect(read('googletasks_list_task_lists', { hasMoreItems: false })).toMatchObject({ items: [] })
    expect(read('googletasks_list_task_lists', { hasMoreItems: 'false' })).toBeNull()
    expect(read('googletasks_list_tasks', { tasks: [task], nextPageToken: 'continue' }))
      .toMatchObject({ items: [{ metadata: { status: '미완료', due: '2026-12-21' } }], page: { more: true } })
    expect(read('googletasks_get_task', task, { taskId: 'task-b' })).toBeNull()
    expect(read('googletasks_complete_task', { ...task, completed: true, link: 'https://example.org/' }, { taskId: task.id }))
      .toMatchObject({ items: [{ metadata: { status: '완료' }, href: null }] })
    const view = open('googletasks_get_task', task, { taskId: task.id })
    expect(view.getByRole('link', { name: task.title }).getAttribute('href')).toBe(task.link)
  })

  it('keeps untitled Google Tasks in mixed lists without accepting malformed task identities', () => {
    const tasks = [
      { id: 'a', title: 'Review' },
      { id: 'b', description: 'Read the notes' },
      { id: 'c', title: '', deleted: true },
      { id: 'd', title: '  ', completed: false },
    ]
    expect(read('googletasks_list_tasks', { tasks })).toMatchObject({ items: [
      { title: 'Review' }, { title: 'b', excerpt: 'Read the notes' },
      { title: 'c', metadata: { status: '삭제됨' } }, { title: 'd', metadata: { status: '미완료' } },
    ] })
    expect(read('googletasks_get_task', { id: 'b' }, { taskId: 'b' })).toMatchObject({ items: [{ title: 'b' }] })
    expect(read('googletasks_list_tasks', { tasks: [{ id: ' ', title: 'Review' }] })).toBeNull()
    expect(read('googletasks_list_tasks', { tasks: [{ id: 'a', title: 42 }] })).toBeNull()
    expect(read('googletasks_list_task_lists', { taskLists: [{ id: 'list-a' }] })).toBeNull()
  })

  it('allows a different occurrence ID only on an explicit Google Tasks series update', () => {
    const returned = { id: 'current', title: 'Sync', link: 'https://tasks.google.com/task/current' }
    const args = { taskId: 'previous', updateSeries: true }
    expect(read('googletasks_update_task', returned, { taskId: returned.id }))
      .toMatchObject({ items: [{ title: 'Sync', href: returned.link }] })
    expect(read('googletasks_update_task', returned, JSON.stringify(args)))
      .toMatchObject({ items: [{ title: 'Sync', href: returned.link }] })
    expect(read('googletasks_update_task', { title: 'Sync' }, args)).toBeNull()
    for (const updateSeries of [undefined, false, 'true']) {
      expect(read('googletasks_update_task', returned, { ...args, updateSeries })).toBeNull()
    }
    for (const op of ['get_task', 'complete_task', 'uncomplete_task', 'delete_task', 'undelete_task']) {
      expect(read(`googletasks_${op}`, returned, args)).toBeNull()
    }
  })

  it('renders dedicated SVG glyphs for Google Workspace services and extracts timeline scopes', () => {
    const allGoogle = [
      'googledrive', 'googledocs', 'googlesheets', 'googleslides',
      'gmail', 'googlecalendar', 'googlecontacts', 'googlechat', 'googletasks',
    ] as const
    for (const id of allGoogle) {
      const view = render(html`<${IdentityMark} providerId=${id} providerLabel=${id} />`)
      expect(view.container.querySelector('svg path')).not.toBeNull()
      view.unmount()
    }

    const baseEntry: KeeperToolCallEntry = {
      ts: 1797266400,
      record_kind: 'tool_call',
      keeper: 'jeongsik-docs',
      tool: 'googledrive_get_file_metadata',
      duration_ms: 42,
      wire_outcome: 'ok',
      input: {},
      output: '',
    }
    expect(callScopes('googledrive', baseEntry, { sharedDriveId: 'drv-1', fileId: 'file_9' }))
      .toEqual(expect.arrayContaining([
        expect.objectContaining({ group: 'tenant', label: 'drv-1', service: 'googledrive' }),
        expect.objectContaining({ group: 'project', label: 'file_9', service: 'googledrive' }),
      ]))
    expect(callScopes('googledocs', baseEntry, { documentId: 'doc-42' }))
      .toEqual([expect.objectContaining({ group: 'project', label: 'doc-42', service: 'googledocs' })])
    expect(callScopes('googlesheets', baseEntry, { spreadsheetId: 'sheet-7' }))
      .toEqual([expect.objectContaining({ group: 'project', label: 'sheet-7', service: 'googlesheets' })])
    expect(callScopes('googleslides', baseEntry, { presentationId: 'deck-3' }))
      .toEqual([expect.objectContaining({ group: 'project', label: 'deck-3', service: 'googleslides' })])
    expect(callScopes('googlecalendar', baseEntry, { calendarId: 'yousleepwhen@gmail.com' }))
      .toEqual([expect.objectContaining({ group: 'tenant', label: 'yousleepwhen@gmail.com', service: 'googlecalendar' })])
    expect(callScopes('googlecalendar', baseEntry, { calendarId: 'en.korean#holiday@group.v.calendar.google.com' }))
      .toEqual([expect.objectContaining({ group: 'tenant', label: 'en.korean#holiday@group.v.calendar.google.com', service: 'googlecalendar' })])
    expect(callScopes('googlecalendar', baseEntry, { calendarId: 'alice+work@gmail.com' }))
      .toEqual([expect.objectContaining({ group: 'tenant', label: 'alice+work@gmail.com', service: 'googlecalendar' })])
    expect(callScopes('googletasks', baseEntry, { filter: { taskListId: 'list-a' } }))
      .toEqual([expect.objectContaining({ group: 'project', label: 'list-a', service: 'googletasks' })])
    for (const args of [{ taskListId: '~default' }, { filter: { taskListId: '~default' } }]) {
      expect(callScopes('googletasks', baseEntry, args))
        .toEqual([expect.objectContaining({ group: 'project', label: '~default', service: 'googletasks' })])
    }
    expect(callScopes('googlechat', baseEntry, { parent: 'spaces/AAAA1234' }))
      .toEqual([expect.objectContaining({ group: 'tenant', label: 'AAAA1234', service: 'googlechat' })])
  })
})
