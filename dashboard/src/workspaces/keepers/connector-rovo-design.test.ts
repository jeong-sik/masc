// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const site = 'https://studio.atlassian.net'
const key = 'ART-4'
const issue = { key, fields: { summary: 'Rehearsal' } }
const call = { cloudId: site, name: 'getJiraIssue', inputs: { issueIdOrKey: key } }
const read = (input: unknown, content: unknown = { data: issue }) =>
  connectorResult('atlassian_executeRead', JSON.stringify(content), input)
const commentTool = 'atlassian_listJiraIssueComments'
const args = { ...call.inputs, cloudId: call.cloudId }

describe('Rovo read projections', () => {
  afterEach(cleanup)
  it('routes known delegated reads through the same contract as direct operations on one tenant', () => {
    const direct = connectorResult('atlassian_getJiraIssue', issue, args)
    expect(direct).toMatchObject({ items: [{ href: site + '/browse/' + key }] })
    for (const input of [call, { ...call, inputs: { ...call.inputs, cloudId: 'studio' } },
      { name: call.name, inputs: args }, JSON.stringify(call)]) expect(read(input)).toEqual(direct)
    for (const input of [{ ...call, name: 'executeRead' }, { ...call, name: 'createJiraIssue' },
      { ...call, name: 'github_get_pr_info' }, { ...call, cloudId: undefined },
      { ...call, inputs: { ...call.inputs, cloudId: 'other' } }, { ...call, inputs: '{}' },
      { ...call, cloudId: 'https://example.org' }]) expect(read(input)).toBeNull()
    expect(read(call, { data: issue, issues: [] })).toBeNull()
    expect(read(call, { data: { ...issue, webUrl: 'https://other.atlassian.net/browse/ART-4' } }))
      .toMatchObject({ items: [{ href: null }] })
    expect(connectorResult('atlassian_executeWrite', issue, call)).toBeNull()
  })

  it('resolves literal Jira URLs and carries format and issue identity through data', () => {
    const url = site + '/browse/' + key
    const input = { ...args, issueIdOrKey: url, responseContentFormat: 'html' }
    expect(read({ ...call, cloudId: url, inputs: input })).toMatchObject({ items: [{ href: url }] })
    expect(read({ ...call, inputs: { issueIdOrKey: 'https://other.atlassian.net/browse/' + key } })).toBeNull()
    const data = { comments: [{ body: '<p>Hi</p>', author: {
      displayName: 'Min', avatarUrls: { '48x48': site + '/user.png' },
    } }] }
    expect(connectorResult(commentTool, { data }, input)).toMatchObject({
      items: [{ href: url, comment: { body: { format: 'html' } } }],
    })
    expect(connectorResult(commentTool, { data, appliedContentFormat: 'markdown' }, input))
      .toMatchObject({ items: [{ comment: { body: { format: 'markdown' } } }] })
    const conflict = connectorResult(commentTool, { issueKey: 'ART-5', data, appliedContentFormat: 'html' }, args)
    expect(conflict).toMatchObject({ items: [{ href: null, comment: { body: { format: 'html' } } }] })
    expect(conflict?.kind === 'list' && conflict.items[0]?.comment?.author?.avatar).toBeUndefined()
    const cloudId = '92e57bf9-fe92-45de-a3e0-b0772144958f'
    const self = 'https://api.atlassian.com/ex/jira/another/rest/api/3/issue/42'
    expect(connectorResult('atlassian_getJiraIssue', { ...issue, id: '42', self, webUrl: url }, { ...args, cloudId }))
      .toMatchObject({ items: [{ href: null }] })
  })

  it('keeps the page outside a bare data array for direct and delegated reads', () => {
    for (const envelope of [{ data: [], total: 4, isLast: false }, { data: [{ body: 'Hi' }], total: 4, isLast: true }]) {
      for (const page of [connectorResult(commentTool, envelope, args), read({ ...call, name: 'listJiraIssueComments' }, envelope)]) {
        expect(page).toMatchObject({ page: { total: 4, more: !envelope.isLast } })
        expect(page?.kind === 'list' && page.items).toHaveLength(envelope.data.length)
      }
    }
  })

  it('keeps reply, visibility, byline, document formatting and page evidence for a standalone thread', () => {
    const author = { displayName: 'Min', avatarUrls: { '48x48': site + '/user.png' }, webUrl: site + '/people/min' }
    const adf = { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Rehearsal' }] }] }
    const comments = [
      { id: '2', parentId: '1', author, body: '**Bring snacks**', created: '2026-01-01T12:00:00Z',
        jsdPublic: false, visibility: { type: 'role', value: 'Staff' } },
      { id: '1', author, body: adf },
    ]
    const envelope = { data: { comments, isLast: false }, total: 5 }
    const result = read({ ...call, name: 'listJiraIssueComments' }, envelope)
    expect(result).toMatchObject({ kind: 'list', page: { total: 5, more: true }, items: [
      { comment: { id: '1', author: { avatar: site + '/user.png' }, body: { format: 'adf' } } },
      { comment: { id: '2', parentId: '1' } },
    ] })
    const view = render(html`<${ConnectorOutput} result=${result}>Original<//>`)
    expect(view.getByText('Rehearsal')).toBeTruthy()
    expect(view.getByText('답글')).toBeTruthy()
    const photos = () => view.container.querySelectorAll('img.cr-avatar')
    expect(photos()).toHaveLength(0)
    fireEvent.click(view.getByRole('button', { name: '프로필 사진 보기' }))
    expect(photos()).toHaveLength(2)
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(photos()).toHaveLength(2)
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    fireEvent.click(view.getByRole('button', { name: '사진 숨기기' }))
    expect(photos()).toHaveLength(0)
    expect(view.getByText('Bring snacks').closest('details')?.open).toBe(false)
    fireEvent.click(view.getByText('내부 메모 · Staff 공개 보기'))
    expect(view.getByText('Bring snacks').closest('details')?.open).toBe(true)
    expect(view.getByText('Bring snacks').tagName).toBe('STRONG')
    expect(view.getByText('현재 페이지 2건 · 전체 5건')).toBeTruthy()
    expect(view.getAllByRole('link', { name: key })[0]?.getAttribute('href')).toBe(site + '/browse/' + key)
    expect(connectorResult(commentTool, { values: [], isLast: false, total: 4 }, args)).toMatchObject({
      items: [], page: { more: true, total: 4 },
    })
    expect(connectorResult(commentTool, { comments, values: [] }, args)).toBeNull()
    expect(connectorResult(commentTool, { comments: [comments[0], comments[0]] }, args)).toBeNull()
    expect(connectorResult(commentTool, { comments: [{ body: 'Sample' }, { error: 'unavailable' }] }, args)).toBeNull()
    expect(connectorResult(commentTool, { comments, issueKey: 'ART-6' }, args)).toMatchObject({
      items: [{ href: null }, { href: null }],
    })
  })
})

const metadata = 'figma_get_metadata'
const context = 'figma_get_design_context'
const frame = { fileKey: 'sample', nodeId: '1:2' }
const text = (value: string) => ({ type: 'text', text: value })
const xml = '<frame id="1:2" name="Opening" width="390" height="844"><text id="1:3" name="Hello" /></frame>'

describe('Figma tool content', () => {
  afterEach(cleanup)
  it('presents nested XML as ordinary named layers, scoped to the requested frame', () => {
    const record = { content: [text(xml)] }
    const result = connectorResult(metadata, record, frame)
    expect(result).toMatchObject({ items: [
      { title: 'Opening', metadata: { screen: '390 × 844' }, href: 'https://www.figma.com/design/sample?node-id=1-2' },
      { title: 'Hello', metadata: { type: 'TEXT', parent: 'Opening' } },
    ] })
    expect(connectorResult(metadata, record, { ...frame, nodeId: '1:5' })).toBeNull()
    const selected = 'Currently selected nodes:\n1:2 Opening'
    for (const content of [[text(selected), text(xml)], [text(selected + '\n' + xml)]]) {
      expect(connectorResult(metadata, { content }, frame)).toMatchObject({ note: selected, items: [{ title: 'Opening' }, {}] })
    }
    expect(connectorResult(metadata, { fileKey: 'other', xml }, frame)).toBeNull()
    for (const value of ['<frame>', xml + '<node/>', xml.replace('text ', 'unknown '), xml.replace('1:2', '')]) {
      expect(connectorResult(metadata, { content: [text(value)] }, frame)).toBeNull()
    }
    expect(connectorResult(metadata, { content: [{ ...text(xml), annotations: { audience: ['assistant'] } }] }, frame)).toBeNull()
    for (const flattened of [xml, JSON.stringify(record)]) expect(connectorResult(metadata, flattened, frame)).toBeNull()
  })

  it('renders code and notes once without turning a JSX string into DOM', () => {
    const code = 'export const Title = () => <h1>Opening</h1>'
    const content = [text(code), text('See linked variables.')]
    const result = connectorResult(context, { resultType: 'complete', content }, frame)
    expect(result).toMatchObject({ kind: 'document', pages: [{ text: code }, { text: 'See linked variables.' }] })
    const view = render(html`<${ConnectorOutput} result=${result}>Original<//>`)
    expect(view.queryByRole('heading', { name: 'Opening' })).toBeNull()
    expect(view.container.textContent).toContain('Opening')
    fireEvent.click(view.getByLabelText('다음 페이지'))
    expect(view.getByText('See linked variables.')).toBeTruthy()
    expect(connectorResult(context, { content, structuredContent: {} }, frame)).toBeNull()
    expect(connectorResult(context, code, frame)).toBeNull()
    const asset = text(JSON.stringify({ 'hero.png': 'https://figma.com/download/hero.png' }))
    const shot = { type: 'image', mimeType: 'image/png',
      data: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=' }
    const compound = connectorResult(context, { content: [text(code), asset, shot] }, frame)
    expect(compound).toMatchObject({ pages: [{ text: code }, { text: 'hero.png' }], supplementalImages: [{ mime: 'image/png' }] })
    expect(JSON.stringify(compound)).not.toContain('download/hero')
    expect(connectorResult(context, { content: [text(code), asset, asset] }, frame)).toBeNull()
  })
})
