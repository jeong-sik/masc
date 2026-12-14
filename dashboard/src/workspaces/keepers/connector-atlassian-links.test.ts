import { describe, expect, it } from 'vitest'
import { connectorResult } from './connector-results'

const site = 'https://studio.atlassian.net'
const other = 'https://other.atlassian.net'
const contentUrl = site + '/wiki/spaces/SHOW/pages/41'
const cloudId = 'studio.atlassian.net'
const page = { id: '41', title: 'Exhibition' }
const issue = { key: 'ART-4', fields: { summary: 'Plan the opening' } }

function first(tool: string, response: unknown, input?: unknown) {
  const result = connectorResult('atlassian_' + tool, JSON.stringify(response), input)
  if (result?.kind !== 'list' || !result.items[0]) throw new Error('missing Atlassian result')
  return result.items[0]
}

function links(origin: string) {
  return {
    user: { displayName: 'Artist', webUrl: origin + '/people/artist', avatarUrls: { '48x48': origin + '/artist.png' } },
    files: [{ filename: 'exhibition.jpg', content: origin + '/files/art', thumbnail: origin + '/files/thumb' }],
  }
}

function expectUnlinked(item: ReturnType<typeof first>) {
  expect(item.href).toBeNull()
  expect(item.people?.[0]?.name).toBe('Artist')
  expect(item.people?.[0]?.href).toBeUndefined()
  expect(item.people?.[0]?.avatar).toBeUndefined()
  expect(item.files?.[0]?.name).toBe('exhibition.jpg')
  expect(item.files?.[0]?.href).toBeUndefined()
  expect(item.files?.[0]?.thumbnail).toBeUndefined()
}

describe('Atlassian links follow the recorded site and document', () => {
  it.each([
    [other, '41', { cloudId, contentUrl }],
    [other, '41', { contentUrl }],
    [site, '42', { cloudId, contentUrl }],
    [site, '41', { cloudId, contentUrl: contentUrl + '2' }],
    [site, '41', { cloudId, pageId: '42' }],
  ] as const)('keeps a conflicting Confluence page readable without remote actions (%s, %s, %j)', (origin, id, input) => {
    const { user, files } = links(origin)
    const item = first('getConfluenceContent', { data: {
      ...page, _links: { base: origin + '/wiki', webui: '/spaces/SHOW/pages/' + id }, author: user, attachments: files,
    } }, JSON.stringify(input))
    expect(item.title).toBe('Exhibition')
    expectUnlinked(item)
  })

  it('checks individual search hits against the call site and their own IDs', () => {
    const result = connectorResult('atlassian_searchConfluenceUsingCql', JSON.stringify({ results: [
      { content: page, url: other + '/wiki/pages/41' },
      { content: page, url: site + '/wiki/pages/42' },
      { content: page, url: contentUrl + '/Any-title' },
    ] }), { cloudId })
    expect(result?.kind === 'list' && result.items.map(item => item.href)).toEqual([null, null, contentUrl + '/Any-title'])
  })

  it('retains an aligned page, resolves relative children, and checks children of a fallback page', () => {
    const item = first('getConfluencePage', {
      ...page, _links: { base: site + '/wiki', webui: '/spaces/SHOW/pages/41/Plan' },
      author: { displayName: 'Artist', _links: { webui: '/people/artist' } },
      attachments: [{ filename: 'exhibition.jpg', _links: { download: '/download/41' } }],
    }, { cloudId, contentUrl })
    expect(item.href).toBe(contentUrl + '/Plan')
    expect(item.people?.[0]?.href).toBe(site + '/wiki/people/artist')
    expect(item.files?.[0]?.href).toBe(site + '/wiki/download/41')
    const { user, files } = links(other)
    const fallback = first('getConfluenceContent', { ...page, author: user, attachments: files }, { cloudId, contentUrl })
    expect(fallback.href).toBe(contentUrl)
    expect(fallback.files?.[0]?.href).toBeUndefined()
    expect(fallback.people?.[0]?.avatar).toBeUndefined()
  })

  it('resolves child paths after verifying a contentUrl as the only page link', () => {
    const item = first('getConfluenceContent', {
      ...page,
      author: { displayName: 'Artist', _links: { webui: '/people/artist' }, profilePicture: { path: '/people/photo' } },
      attachments: [{ filename: 'exhibition.jpg', _links: { download: '/download/art', thumbnail: '/thumb/art' } }],
    }, { cloudId, contentUrl })
    expect(item.href).toBe(contentUrl)
    expect(item.people?.[0]).toMatchObject({ href: site + '/wiki/people/artist', avatar: site + '/wiki/people/photo' })
    expect(item.files?.[0]).toMatchObject({ href: site + '/wiki/download/art', thumbnail: site + '/wiki/thumb/art' })
  })

  it('uses a version timestamp or lastModified, never a document creation time as the update date', () => {
    const createdAt = '2025-02-01T10:00:00Z'
    const updated = '2026-09-01T15:00:00Z'
    const change = (data: unknown) => first('getConfluenceContent', data).metadata.updated
    expect(change({ ...page, createdAt, metadata: { createdAt } })).toBeUndefined()
    expect(change({ ...page, createdAt, metadata: { version: { createdAt: updated } } })).toBe('2026-09-01')
    expect(change({ ...page, version: { when: updated } })).toBe('2026-09-01')
    expect(change({ ...page, lastModified: updated, version: { when: createdAt } })).toBe('2026-09-01')
  })

  it.each([
    [other, 'ART-4', 'ART-4'],
    [site, 'ART-5', 'ART-4'],
    [site, 'ART-4', 'ART-5'],
  ])('checks the site, browse key and requested issue for single Rovo nodes (%s, %s, %s)', (origin, key, issueIdOrKey) => {
    const { user, files } = links(origin)
    const item = first('getJiraIssue', { structuredContent: { issues: { nodes: [{
      ...issue, webUrl: origin + '/browse/' + key, fields: { ...issue.fields, assignee: user, attachment: files },
    }] } } }, { cloudId, issueIdOrKey })
    expect(item.title).toBe('ART-4 · Plan the opening')
    expectUnlinked(item)
  })

  it('uses the recorded Jira site for a gateway issue, its people and its attachments', () => {
    const { user, files } = links(site)
    const self = 'https://api.atlassian.com/ex/jira/cloud-1/rest/api/3/issue/42'
    const row = { ...issue, id: '42', self, fields: { ...issue.fields, assignee: user, attachment: files } }
    const item = first('getJiraIssue', row, { cloudId, issueIdOrKey: issue.key })
    expect(item.href).toBe(site + '/browse/ART-4')
    expect(item.people?.[0]?.avatar).toBe(site + '/artist.png')
    expect(item.files?.[0]?.thumbnail).toBe(site + '/files/thumb')
    expect(first('searchJiraIssuesUsingJql', { issues: [row] }, { cloudId }).href).toBe(item.href)
    expectUnlinked(first('getJiraIssue', row, { cloudId: 'cloud-1' }))
    expectUnlinked(first('getJiraIssue', { ...row, self: self.replace('/42', '/43') }, { cloudId }))
    expectUnlinked(first('getJiraIssue', { ...row, self: self.replace('/42', '/ART-5') }, { cloudId }))
  })

  it('agrees with numeric REST issue IDs without treating them as Jira keys', () => {
    const row = { ...issue, self: site + '/rest/api/3/issue/42' }
    expect(first('getJiraIssue', row, { issueIdOrKey: '41' }).href).toBeNull()
    expect(first('getJiraIssue', row, { issueIdOrKey: '42' }).href).toBe(site + '/browse/ART-4')
    expect(first('getJiraIssue', { ...row, webUrl: site + '/browse/42' }).href).toBeNull()
  })

  it('retains absolute links with aligned IDs and keeps title-based page URLs intact', () => {
    const webUrl = site + '/wiki/pages/41'
    const content = { ...page, _links: { webui: '/spaces/SHOW/pages/41' } }
    expect(first('searchConfluence', { results: [{ content, url: webUrl }] }).href).toBe(webUrl)
    const titleUrl = site + '/wiki/display/SHOW/Opening'
    expect(first('getConfluencePage', { ...page, webUrl: titleUrl }, { cloudId }).href).toBe(titleUrl)
    expect(first('getConfluencePage', { ...page, webUrl: site + '/wiki/pages/viewpage.action?pageId=42' }, { cloudId }).href).toBeNull()
  })

  it('keeps matching Jira search links and rejects another issue even on the right site', () => {
    const { user, files } = links(site)
    const row = { ...issue, webUrl: site + '/browse/ART-4', fields: { ...issue.fields, reporter: user, attachment: files } }
    const item = first('searchJiraIssuesUsingJql', { issues: [row] }, { cloudId })
    expect(item.href).toBe(row.webUrl)
    expect(item.people?.[0]?.href).toBe(user.webUrl)
    expect(item.files?.[0]?.thumbnail).toBe(files[0]?.thumbnail)
    expectUnlinked(first('searchJiraIssuesUsingJql', { issues: [{ ...row, webUrl: site + '/browse/ART-5' }] }, { cloudId }))
  })
})
