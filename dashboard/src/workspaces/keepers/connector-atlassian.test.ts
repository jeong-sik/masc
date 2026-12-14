// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const site = 'https://studio.atlassian.net'
const issueUrl = site + '/browse/ART-4'
const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
const key = 'ART-4'
const link = site + '/wiki/spaces/SHOW/pages/41'
const fields = { summary: 'New exhibition', project: { name: 'Gallery' } }
const issue = 'atlassian_getJiraIssue'
const doc = 'atlassian_getConfluenceContent'

function show(tool: string, output: unknown, input?: unknown) {
  const result = connectorResult(tool, JSON.stringify(output), input)
  if (!result) throw new Error('missing result')
  const view = render(html`<${ConnectorOutput} result=${result}><pre>original</pre><//>`)
  return within(view.getByRole('region'))
}

afterEach(() => {
  vi.unstubAllGlobals()
  cleanup()
})

describe('Atlassian work items', () => {
  it('reads the Rovo single-issue nodes projection, original links, labels, named people and local attachments', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const card = show(issue, { structuredContent: { issues: { nodes: [
      { key, webUrl: issueUrl, fields: {
        ...fields, status: { name: 'In review', statusCategory: { key: 'indeterminate' } },
        labels: ['audio', 'audio', 'release'], comment: { total: 0 },
        assignee: { displayName: 'Ji Han', accountId: 'internal', emailAddress: 'hidden@example.com',
          avatarUrls: { '48x48': png }, webUrl: site + '/people/ji' },
        reporter: { displayName: 'Mina' }, attachment: [{ filename: 'map.png', thumbnail: png, content: site + '/files/map.png' }],
      } },
    ], pageInfo: { hasNextPage: false } } } })
    expect(card.getByRole('link', { name: 'ART-4 · New exhibition' }).getAttribute('href')).toBe(issueUrl)
    expect(card.getByRole('link', { name: 'Ji Han' }).getAttribute('href')).toBe(site + '/people/ji')
    expect(card.getByText('Mina')).toBeTruthy()
    expect(card.getByText('audio')).toBeTruthy()
    expect(card.getByText('In review')).toBeTruthy()
    expect(card.queryByText(/hidden@example|internal/)).toBeNull()
    expect(card.getByRole('img', { name: 'map.png' }).getAttribute('src')).toBe(png)
    fireEvent.click(card.getByRole('button', { name: 'map.png 크게 보기' }))
    expect(card.getByRole('button', { name: 'map.png 작게 보기' }).getAttribute('aria-expanded')).toBe('true')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('derives a browse URL only from a literal cloud site or an observed issue URL', () => {
    const data = { data: { key, fields } }
    for (const cloudId of [site, 'studio.atlassian.net']) {
      const card = show(issue, data, { cloudId })
      expect(card.getByRole('link').getAttribute('href')).toBe(issueUrl)
      cleanup()
    }
    for (const cloudId of ['site-uuid', 'other.example.com', site + '/unknown', site + '?token=sensitive']) {
      expect(show(issue, data, { cloudId }).queryByRole('link')).toBeNull()
      cleanup()
    }
    const mismatched = show(issue, { key, webUrl: issueUrl, fields }, { cloudId: 'other.atlassian.net' })
    expect(mismatched.queryByRole('link')).toBeNull()
  })

  it('keeps external profile and thumbnail hosts idle until individually requested', () => {
    const profile = 'https://avatar-management--avatars.us-west-2.prod.public.atl-paas.net/user/thumb/48'
    const card = show(issue, { key, webUrl: issueUrl, fields: { ...fields,
      assignee: { displayName: 'Hana', avatarUrls: { '48x48': profile } },
      reporter: { displayName: 'Jaime', avatarUrls: { '48x48': 'https://unknown.example/pixel.jpg' } },
      attachment: [
        { filename: 'main.jpg', thumbnail: '/secure/thumbnail/1/main.jpg' },
        { filename: 'private.jpg', thumbnail: site + '/asset?id=1&token=xyz' },
        { filename: 'other', thumbnail: 'https://other.atlassian.net/asset', content: 'https://other.atlassian.net/file' },
      ],
    } })
    expect(document.querySelector('img')).toBeNull()
    expect(card.queryByRole('link', { name: 'other' })).toBeNull()
    expect(card.queryByRole('button', { name: 'Jaime 프로필 사진 불러오기' })).toBeNull()
    expect(card.queryByRole('button', { name: 'private.jpg 이미지 불러오기' })).toBeNull()
    fireEvent.click(card.getByRole('button', { name: 'Hana 프로필 사진 불러오기' }))
    const avatar = document.querySelector('img')!
    expect(avatar.src).toBe(profile)
    expect(avatar.getAttribute('referrerpolicy')).toBe('no-referrer')
    fireEvent.error(avatar)
    expect(document.querySelector('img')).toBeNull()
    fireEvent.click(card.getByRole('button', { name: 'main.jpg 이미지 불러오기' }))
    expect(card.getByRole('img').getAttribute('src')).toBe(site + '/secure/thumbnail/1/main.jpg')
  })

  it('shows selected profile and attachment images as ordinary images and handles load errors', () => {
    const card = show(issue, { key, webUrl: issueUrl, fields: { ...fields,
      assignee: { displayName: 'Hana', avatarUrls: { '48x48': '/people/hana.png' } },
      attachment: [{ filename: 'map.png', thumbnail: '/files/map.png', content: '/download/map.png' }],
    } })
    expect(document.querySelector('img')).toBeNull()
    fireEvent.click(card.getByRole('button', { name: 'Hana 프로필 사진 불러오기' }))
    fireEvent.click(card.getByRole('button', { name: 'map.png 이미지 불러오기' }))
    const images = document.querySelectorAll('img')
    expect(images).toHaveLength(2)
    for (const image of images) {
      expect(image.hasAttribute('crossorigin')).toBe(false)
      expect(image.getAttribute('referrerpolicy')).toBe('no-referrer')
      fireEvent.error(image)
    }
    expect(document.querySelector('img')).toBeNull()
    expect(card.getByText('이미지를 표시할 수 없습니다.')).toBeTruthy()
    expect(card.getByRole('link', { name: 'map.png' }).getAttribute('href')).toBe(site + '/download/map.png')
  })

  it('preserves ADF text, named mentions and verified links without operating on media ids', () => {
    const card = show(issue, { key, fields: { ...fields, description: { type: 'doc', content: [
      { type: 'heading', content: [{ type: 'text', text: 'Checklist' }] },
      { type: 'paragraph', content: [
        { type: 'mention', attrs: { text: '@Hana', id: 'internal-id' } },
        { type: 'text', text: 'Opening', marks: [{ type: 'link', attrs: { href: link } }] },
        { type: 'text', text: 'Example', marks: [{ type: 'link', attrs: { href: 'https://not-atlassian.example' } }] },
      ] }, { type: 'media', attrs: { id: 'private-media-id' } },
    ] } } })
    fireEvent.click(card.getByRole('button', { name: /여기서 보기/ }))
    expect(card.getByRole('heading', { name: 'Checklist' })).toBeTruthy()
    expect(card.getByText('@Hana')).toBeTruthy()
    expect(card.getByRole('link', { name: 'Opening' }).getAttribute('href')).toBe(link)
    expect(card.queryByRole('link', { name: 'Example' })).toBeNull()
    expect(card.queryByText(/internal-id|private-media-id/)).toBeNull()
  })

  it('renders only readable Confluence elements and resolves same-site links', () => {
    const card = show(doc, { data: { id: '41', title: 'Plan', body: { representation: 'storage',
      value: '<h2>Schedule</h2><table><tbody><tr><td>Lobby</td></tr></tbody></table>'
        + '<a href="/browse/ART-4">Issue</a><img src="https://example.net/x"><button>No action</button>'
        + '<a href="https://example.net/">External</a><script>ignored</script>',
    } } }, JSON.stringify({ contentUrl: link }))
    expect(card.getByRole('link', { name: 'Plan' }).getAttribute('href')).toBe(link)
    fireEvent.click(card.getByRole('button', { name: /여기서 보기/ }))
    expect(card.getByRole('cell', { name: 'Lobby' })).toBeTruthy()
    expect(card.getByRole('link', { name: 'Issue' }).getAttribute('href')).toBe(issueUrl)
    expect(card.queryByRole('link', { name: 'External' })).toBeNull()
    expect(card.queryByRole('button', { name: 'No action' })).toBeNull()
    expect(document.querySelector('img,script')).toBeNull()
  })

  it('keeps a mismatched Confluence locator inert and does not drop extra issue rows', () => {
    expect(show(doc, { id: '42', title: 'Another page' }, { contentUrl: link }).queryByRole('link')).toBeNull()
    expect(connectorResult(issue, JSON.stringify({ issues: { nodes: [{ key, fields }, { key, fields }] } }))).toBeNull()
  })

  it('renders rich formatted markdown preview when collapsed and maps Rovo statusCategory names', () => {
    const card = show(issue, {
      data: {
        key,
        fields: {
          ...fields,
          status: { name: 'Closed', statusCategory: { name: 'Done' } },
          description: '## 정해진 방식\n\n* 배포 대상: `main` · `release/*`\n\n```diff\n@@ -1 +1 @@\n-old\n+new\n```',
        },
      },
    })
    const status = card.getByText('Closed')
    expect(status.getAttribute('data-category')).toBe('done')
    const preview = document.querySelector('.ca-body--preview')!
    expect(preview).toBeTruthy()
    expect(preview.querySelector('h2')?.textContent).toBe('정해진 방식')
    expect(preview.querySelector('code')?.textContent).toBe('main')
    expect(preview.textContent).not.toContain('##')
    expect(card.queryByRole('button', { name: '나란히 보기' })).toBeNull()
    fireEvent.click(card.getByRole('button', { name: /여기서 보기/ }))
    expect(document.querySelector('.ca-body--preview')).toBeNull()
    expect(card.getByRole('button', { name: '나란히 보기' })).toBeTruthy()
  })

  it('keeps Confluence search excerpts plain and hides empty ADF fallback while collapsed', () => {
    const hit = show('atlassian_searchConfluenceUsingCql', {
      results: [{
        content: { id: '41', title: 'Runbook', body: { representation: 'storage', value: '<p>Full body</p>' } },
        excerpt: '@@@hl@@@matching@@@endhl@@@ snippet',
      }],
    })
    expect(hit.getByText('matching snippet')).toBeTruthy()
    expect(document.querySelector('.ca-body--preview')).toBeNull()
    cleanup()

    const mediaOnly = show(issue, {
      key,
      fields: {
        ...fields,
        status: { name: 'In Review', statusCategory: { name: 'In Progress' } },
        description: { type: 'doc', content: [{ type: 'mediaSingle', content: [{ type: 'media', attrs: { id: 'hidden' } }] }] },
      },
    })
    expect(mediaOnly.getByText('In Review').getAttribute('data-category')).toBe('indeterminate')
    expect(mediaOnly.queryByText('본문은 결과 원문에서 확인하세요.')).toBeNull()
    fireEvent.click(mediaOnly.getByRole('button', { name: /여기서 보기/ }))
    expect(mediaOnly.getByText('본문은 결과 원문에서 확인하세요.')).toBeTruthy()
  })
})
