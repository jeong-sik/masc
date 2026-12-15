// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
const site = 'https://studio.atlassian.net'
const profile = 'https://avatar-management--avatars.us-west-2.prod.public.atl-paas.net/first/48'
const issue = {
  key: 'ART-42', webUrl: site + '/browse/ART-42',
  fields: { summary: 'Design', assignee: { displayName: 'Ji', avatarUrls: { '48x48': profile } } },
}

function output(tool: string, structuredContent: unknown, input?: unknown) {
  const result = connectorResult(tool, JSON.stringify({ resultType: 'complete', content: [], structuredContent }), input)
  if (!result) throw new Error('No service card for ' + tool)
  return html`<${ConnectorOutput} result=${result}><pre>Original</pre><//>`
}

function portraits(root: HTMLElement) {
  return [...root.querySelectorAll<HTMLImageElement>('img.cr-avatar')].map(img => img.src)
}

describe('Profile pictures in recorded results', () => {
  afterEach(cleanup)

  it('uses already returned avatars and shows only the available Jira comments with their own authors', () => {
    const fields = {
      ...issue.fields, reporter: {
        displayName: 'Editor', avatarUrls: { '48x48': profile, '16x16': png }, emailAddress: 'omit@example.com',
      },
      comment: { total: 7, comments: [
        { author: { displayName: 'Jun', avatarUrls: { '32x32': png } }, created: '2026-03-01T09:00:00.000+0000',
          body: { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Read the draft.' }] }] } },
        { author: { displayName: 'Seo', avatarUrls: { '24x24': 'https://example.org/other' } }, body: '**Looks good**' },
        { error: 'denied', author: { displayName: 'Hidden' }, body: 'Hidden' },
      ] },
    }
    const view = render(output('atlassian_getJiraIssue', { issues: { nodes: [{ ...issue, fields }] } }))
    expect(portraits(view.container)).toEqual([png])
    expect(view.queryByText(/omit@example/)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /ART-42.*여기서 보기/ }))
    const section = view.getByRole('region', { name: '이슈 댓글' })
    const thread = within(section)
    expect(thread.getByRole('heading').textContent).toContain('전체 7개 중')
    expect(thread.getByText('Jun')).toBeTruthy()
    expect(thread.getByText('Read the draft.')).toBeTruthy()
    expect(section.querySelector('time')?.dateTime).toBe('2026-03-01T09:00:00.000+0000')
    expect(thread.getByText('Looks good').tagName).toBe('STRONG')
    expect(thread.queryByText('Hidden')).toBeNull()
    expect(portraits(section)).toEqual([png])
    expect(thread.queryByRole('button', { name: /Seo/ })).toBeNull()
  })

  it('loads verified people together for this result, retains them in tables and keeps attachments separate', () => {
    const name = 'atlassian_searchJiraIssuesUsingJql'
    const linked = { ...issue, fields: {
      ...issue.fields, attachment: [{ filename: 'Map', thumbnail: '/map.png' }],
    } }
    const second = { key: 'ART-43', webUrl: site + '/browse/ART-43', fields: {
      summary: 'Copy', assignee: { displayName: 'Min', avatarUrls: { '24x24': site + '/photos/m.jpg' } },
    } }
    const view = render(output(name, { issues: [linked, second] }))
    expect(view.container.querySelector('img')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '프로필 사진 보기' }))
    expect(portraits(view.container)).toEqual([profile, site + '/photos/m.jpg'])
    expect(view.container.querySelector('.cr-files img')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(portraits(view.getByRole('table'))).toEqual([profile, site + '/photos/m.jpg'])
    fireEvent.click(view.getByRole('button', { name: '사진 숨기기' }))
    expect(portraits(view.container)).toHaveLength(0)
    fireEvent.click(view.getByRole('button', { name: 'Ji 프로필 사진 불러오기' }))
    expect(portraits(view.container)).toEqual([profile])
    view.rerender(output(name, { issues: [linked, second] }))
    expect(portraits(view.container)).toHaveLength(0)
    view.rerender(output(name, { issues: [linked] }, { cloudId: 'different.atlassian.net' }))
    expect(view.queryByRole('button', { name: /프로필 사진/ })).toBeNull()
  })

  it('can hide a single loaded picture and retry without fetching the remaining people', () => {
    const view = render(output('atlassian_getJiraIssue', { ...issue, fields: {
      ...issue.fields, reporter: { displayName: 'Seo', avatarUrl: site + '/other.png' },
    } }))
    fireEvent.click(view.getByRole('button', { name: 'Ji 프로필 사진 불러오기' }))
    expect(portraits(view.container)).toEqual([profile])
    fireEvent.error(view.container.querySelector('img.cr-avatar')!)
    fireEvent.click(view.getByRole('button', { name: '사진 숨기기' }))
    expect(portraits(view.container)).toEqual([])
    fireEvent.click(view.getByRole('button', { name: 'Ji 프로필 사진 불러오기' }))
    expect(portraits(view.container)).toEqual([profile])
    fireEvent.click(view.getByRole('button', { name: '사진 숨기기' }))
    expect(portraits(view.container)).toEqual([])
  })

  it('keeps a page editor and a creator distinct and falls back after an unavailable avatar', () => {
    const view = render(output('atlassian_getConfluenceContent', { data: {
      id: '7', title: 'Brief', _links: { base: site + '/wiki', webui: '/spaces/ART/pages/7' },
      history: { createdBy: { displayName: 'Ari', profilePicture: { path: '/images/ari.png' } } },
      metadata: { version: { author: { displayName: 'Kim', avatarUrl: png } } },
    } }))
    expect(portraits(view.container)).toEqual([png])
    fireEvent.click(view.getByRole('button', { name: 'Ari 프로필 사진 불러오기' }))
    expect(portraits(view.container)).toEqual([png, site + '/wiki/images/ari.png'])
    fireEvent.error(view.container.querySelectorAll('img.cr-avatar')[1]!)
    expect(view.getByText('Ari')).toBeTruthy()
    expect(portraits(view.container)).toEqual([png])
  })

  it('recognizes the GitHub connector wrappers and displays requested reviewers without borrowing the author photo', () => {
    const url = 'https://github.com/team/guide/pull/7'
    const row = { number: 7, title: 'Update guide', display_url: url,
      user: { name: 'Ji Park', login: 'ji', avatar_url: png },
      requested_reviewers: [{ login: 'summer', avatar_url: png }, { login: 'robin' }] }
    const view = render(output('github_fetch_pr', { pull_request: row, url, title: row.title, diff: 'private diff' }))
    expect(view.getByRole('link', { name: '#7 · Update guide' }).getAttribute('href')).toBe(url)
    expect(view.getByText('@ji')).toBeTruthy()
    expect(view.getByText('Ji Park')).toBeTruthy()
    expect(view.getByText('summer')).toBeTruthy()
    expect(view.getByText('robin')).toBeTruthy()
    expect(portraits(view.container)).toEqual([png, png])
    expect(view.queryByText('private diff')).toBeNull()
    view.rerender(output('github_fetch_issue', { issue: { issue_number: 2, title: 'Question', user: row.user } }))
    expect(portraits(view.container)).toEqual([png])
    expect(view.queryByText('summer')).toBeNull()
  })

  it('recognizes sender profile sizes and bot icons on Slack and keeps the correct portrait in table cells', () => {
    const view = render(output('slack_search_messages', { messages: { matches: [
      { user_profile: { display_name: 'Studio', image_72: 'https://example.org/ignore', image_24: png }, text: 'Hello' },
      { user: { profile: { real_name: 'Kim', image_192: png } }, text: 'Reply' },
      { bot_profile: { name: 'Builds', icons: { image_48: png } }, text: 'Ready' },
    ] } }))
    expect(portraits(view.container)).toEqual([png, png, png])
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = view.getByRole('table')
    expect(portraits(table)).toEqual([png, png, png])
    expect(table.textContent).toContain('Builds')
    expect(table.textContent).toContain('Kim')
  })

  it('does not attach a mismatched Slack bot or another user profile to a sender', () => {
    const view = render(output('slack_search_messages', { messages: [
      { user: 'U1', username: 'Hana', bot_profile: { user_id: 'UBOT', icons: { image_48: png } }, text: 'Update' },
      { user: 'U2', username: 'Mira', user_profile: { id: 'U3', display_name: 'Another user', image_72: png }, text: 'Reply' },
    ] }))
    expect(portraits(view.container)).toHaveLength(0)
    expect(view.getByText('Hana')).toBeTruthy()
    expect(view.getByText('Mira')).toBeTruthy()
    expect(view.queryByText('Another user')).toBeNull()
  })

  it('uses a generic Slack profile only for a matching user and keeps the identified bot', () => {
    const unrelated = { display_name: 'Unrelated', image_48: png }
    const view = render(output('slack_search_messages', { messages: [
      { user: 'U1', username: 'Hana', profile: unrelated, text: 'Update' },
      { user: 'U2', profile: { user_id: 'U2', display_name: 'Mira', image_48: png }, text: 'Reply' },
      { bot_id: 'B1', profile: unrelated, bot_profile: { id: 'B1', name: 'Agent' }, text: 'Ready' },
    ] }))
    expect(view.queryByText('Unrelated')).toBeNull()
    expect(view.getByText('Hana')).toBeTruthy()
    expect(view.getByText('Mira')).toBeTruthy()
    expect(view.getByText('Agent')).toBeTruthy()
    expect(portraits(view.container)).toEqual([png])
  })

  it('withholds photos for unnamed and redacted Asana assignees', () => {
    const view = render(output('asana_search_tasks', { data: [
      { gid: '2', name: 'Booking', assignee: { name: '[REDACTED]', photo: { image_60x60: png } } },
      { gid: '3', name: 'Door', assignee: { name: '[REDACTED]', photo: { image_36x36: 'https://app.asana.com/photo.png' } } },
      { gid: '4', name: 'Map', assignee: { photo: { image_60x60: png } } },
    ] }))
    expect(view.getByText('Booking')).toBeTruthy()
    expect(portraits(view.container)).toHaveLength(0)
    expect(view.queryByRole('button', { name: /프로필 사진/ })).toBeNull()
  })

  it('uses Drive modification metadata, Notion people and the Asana assignee in their respective roles', () => {
    const view = render(output('googledrive_get_file_metadata', {
      id: 'design', title: 'Posters', mime_type: 'application/vnd.google-apps.folder',
      modified_time: '2026-06-15T09:00:00Z', display_url: 'https://drive.google.com/drive/folders/design',
    }))
    expect(view.getByRole('link', { name: 'Posters' }).getAttribute('href')).toContain('/folders/design')
    expect(view.getByText('2026-06-15')).toBeTruthy()
    view.rerender(output('googledrive_get_file_metadata', {
      id: 'photo', name: 'Exhibit', owners: [{ displayName: 'Kim', photoLink: png }],
      lastModifyingUser: { displayName: 'Jun', photoLink: png },
    }))
    expect(portraits(view.container)).toEqual([png, png])
    view.rerender(output('notion_get_page', {
      id: 'page', title: 'Tasks', created_by: { name: 'Kim', avatar_url: png }, last_edited_by: { id: 'private' },
    }))
    expect(portraits(view.container)).toEqual([png])
    expect(view.queryByText('private')).toBeNull()
    view.rerender(output('asana_get_task', { gid: '1', name: 'Show', assignee: { name: 'Sam', photo: { image_60x60: png } } }))
    expect(portraits(view.container)).toEqual([png])
  })
})
