// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { connectorResult } from './connector-results'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperToolCallEntry } from './types'

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
const tool = 'atlassian_getJiraIssue'
const site = 'https://studio.atlassian.net'
const issue = { key: 'ART-15', fields: { summary: 'Poster', assignee: { displayName: 'Jo' } } }
const text = { type: 'text', text: JSON.stringify({ data: issue }) }
const photo = { type: 'image', data: png, mimeType: 'image/png' }
const lookup = (output: unknown) => connectorResult(tool, JSON.stringify(output), { cloudId: site })

function inspect(output: unknown, fields: Partial<KeeperToolCallEntry> = {}) {
  const entry: KeeperToolCallEntry = {
    keeper: 'studio', ts: 1, record_kind: 'tool_call', tool, duration_ms: 20,
    wire_outcome: 'ok', disposition: 'completed', input: { cloudId: site }, output, ...fields,
  }
  return render(html`<${KeeperToolCallInspector} keeperName="studio" ownership=${{ kind: 'operator' }} entry=${entry} />`)
}

describe('Recorded MCP tool results', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('compares a completed SDK text diff without promoting an unmarked Keeper projection', () => {
    const patch = 'diff --git a/guide.md b/guide.md\n--- a/guide.md\n+++ b/guide.md\n@@ -1 +1 @@\n-Old\n+New\n'
    const call = { tool: 'github_pull_request_read', input: { method: 'get_diff', pullNumber: 78 } }
    const block = { type: 'text', text: patch, annotations: { audience: ['user'] } }
    const result = { content: [block] }
    const view = inspect(result, call)
    fireEvent.click(view.getByRole('button', { name: '나란히 보기' }))
    expect(view.getByText('변경 전')).toBeTruthy()
    expect(view.getByText('변경 후')).toBeTruthy()
    expect(view.getByText('guide.md')).toBeTruthy()
    view.unmount()
    for (const [output, fields] of [
      [patch, {}],
      [{ content: [{ ...block, annotations: { audience: ['assistant'] } }] }, {}],
      [JSON.stringify(result), { result_bytes: JSON.stringify(result).length + 1 }],
      [result, { disposition: 'failed' }],
    ] as const) {
      const skipped = inspect(output, { ...call, ...fields })
      expect(skipped.queryByRole('button', { name: '나란히 보기' })).toBeNull()
      expect(skipped.queryByRole('button', { name: 'Diff 복사' })).toBeNull()
      skipped.unmount()
    }
  })

  it('shows the structured Jira issue once with its public images and keeps the original accessible', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = inspect({ jsonrpc: '2.0', id: 0, result: {
      resultType: 'complete', isError: false, _meta: { title: 'unrelated metadata' },
      content: [text, photo, { ...photo, name: 'Hidden', annotations: { audience: ['assistant'] } },
        { type: 'resource', resource: { uri: 'attachment:poster', mimeType: 'image/png', blob: png } },
        { type: 'resource_link', uri: 'https://example.org/new', name: 'not a Jira link' }],
      structuredContent: { issues: { nodes: [{ ...issue, fields: { ...issue.fields, priority: { name: 'Highest' } } }] } },
    } })
    const card = within(view.getByRole('region', { name: 'Atlassian Jira 이슈' }))
    expect(card.getByRole('link', { name: 'ART-15 · Poster' }).getAttribute('href')).toBe(site + '/browse/ART-15')
    expect(card.getByText('Highest')).toBeTruthy()
    expect(card.getByText('Jo')).toBeTruthy()
    const gallery = card.getByRole('group', { name: '이미지 2장' })
    fireEvent.click(view.getByRole('button', { name: 'Atlassian Jira 이슈 넓게 보기' }))
    expect(within(view.getByRole('dialog')).getByRole('group', { name: '이미지 2장' })).toBe(gallery)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(view.queryByRole('button', { name: /Hidden/ })).toBeNull()
    expect(view.queryByRole('link', { name: 'not a Jira link' })).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
    fireEvent.click(view.getByText('결과 원문'))
    expect(view.getByTestId('tool-call-inspector-output')).toBeTruthy()
  })

  it('accepts an older server and a single user-visible text payload alongside plain text', () => {
    const view = inspect({ content: [
      { type: 'text', text: 'Read from Jira' },
      { ...text, annotations: { audience: ['user'] } },
      { type: 'text', text: 'End of results' },
    ] })
    expect(view.getByRole('link', { name: 'ART-15 · Poster' })).toBeTruthy()
    expect(lookup({ content: [text, text] })).toBeNull()
    expect(lookup({ content: [{ ...text, annotations: { audience: ['assistant'] } }] })).toBeNull()
    expect(lookup({ content: [{ ...text, annotations: { audience: 'user' } }] })).toBeNull()
  })

  it('uses public projected values as well as SDK arrays without dropping missing or falsy distinctions', () => {
    const list = [{ number: 1, title: 'Mix' }]
    const name = 'github_list_issues'
    for (const content of [
      'One issue\nstructuredContent: ' + JSON.stringify(list),
      JSON.stringify({ resultType: 'complete', content: [], structuredContent: list }),
    ]) expect(connectorResult(name, content)).toMatchObject({ kind: 'list', items: [{ title: '#1 · Mix' }] })
    for (const structuredContent of [null, false, 0, '', 'not a provider object']) {
      expect(lookup({ resultType: 'complete', content: [text], structuredContent })).toBeNull()
    }
  })

  it('reads one projected Drive response beside Keeper media summaries and retains its pagination', () => {
    const files = JSON.stringify({ files: [{ id: 'poster', name: 'Poster.pdf' }], nextPageToken: 'private-cursor' }, null, 2)
    const summary = '[MCP image: image/png, 68 bytes]'
    const drive = (raw: string) => connectorResult('googledrive_search_files', raw)
    for (const content of [
      [summary, files], [files, summary], ['Drive', summary, files, '[MCP audio: audio/wav, 24 bytes]'],
      [files, 'MCP resource reference: {"uri":"attachment:photo"}', summary],
    ]) {
      const result = drive(content.join('\n'))
      expect(result).toMatchObject({ kind: 'list', items: [{ title: 'Poster.pdf' }], page: { more: true } })
      expect(result?.supplementalImages).toBeUndefined()
      expect(JSON.stringify(result)).not.toContain('private-cursor')
    }
    expect(drive([files, summary, files].join('\n'))).toBeNull()
    expect(drive(files.replace('"files":', '"files":\n' + summary + '\n'))).toBeNull()
  })

  it('reads whole SDK text blocks independently and reserves the final marker for Keeper projections', () => {
    const another = { key: 'ART-22', fields: { summary: 'Other' } }
    const marker = 'structuredContent: ' + JSON.stringify(another)
    const sdk = (...texts: string[]) => lookup({ content: texts.map(text => ({ type: 'text', text })) })
    expect(sdk('{"data":', JSON.stringify(issue) + '}')).toBeNull()
    expect(sdk(marker)).toBeNull()
    expect(sdk('Preamble\n' + text.text)).toBeNull()
    expect(sdk(text.text, marker)).toMatchObject({ items: [{ title: 'ART-15 · Poster' }] })
    expect(sdk(text.text, JSON.stringify(another))).toBeNull()
    expect(connectorResult(tool, text.text + '\n' + marker)).toMatchObject({ items: [{ title: 'ART-22 · Other' }] })
  })

  it('uses public image blocks for screenshots even alongside metadata without selecting another provider', () => {
    const screenshot = (output: unknown) => connectorResult('playwright_browser_take_screenshot', JSON.stringify(output))
    const hidden = { ...photo, name: 'Hidden', annotations: { audience: ['assistant'] } }
    for (const payload of [
      { content: [photo, { type: 'text', text: '{"width":1}' }] },
      { content: [hidden, photo], structuredContent: { width: 1 } },
    ]) {
      const result = screenshot(payload)
      expect(result).toMatchObject({ kind: 'images', images: [{ mime: 'image/png', src: 'data:image/png;base64,' + png }] })
      expect(result?.supplementalImages).toBeUndefined()
      expect(lookup(payload)).toBeNull()
      expect(connectorResult('googledrive_search_files', JSON.stringify(payload))).toBeNull()
    }
    expect(screenshot({ content: [photo], structuredContent: { error: 'failed' } })).toBeNull()
    expect(screenshot({ content: [photo], isError: true })).toBeNull()
    expect(screenshot({ content: [hidden], structuredContent: { width: 1 } })).toBeNull()
  })

  it('keeps supported rasters across mixed resources and normalizes MIME case and parameters', () => {
    const resource = (body: object) => ({ type: 'resource', resource: { uri: 'attachment:poster', ...body } })
    const unsupported = resource({ mimeType: 'image/svg+xml', blob: 'PHN2Zy8+' })
    const redacted = { ...photo, name: 'ghp_' + 'a'.repeat(36) }
    const result = lookup({ content: [text, redacted, unsupported] })
    expect(result?.supplementalImages).toMatchObject([{ title: '이미지 1', mime: 'image/png' }])
    for (const info of [{ mimeType: 'IMAGE/PNG' }, { mime_type: 'Image/PNG; profile=DisplayP3' }]) {
      const output = lookup({ content: [text, unsupported, resource({ ...info, blob: png })] })
      expect(output?.supplementalImages).toMatchObject([{ mime: 'image/png', src: 'data:image/png;base64,' + png }])
    }
    for (const malformed of [
      { text: 42 }, { blob: true }, { blob: png, mimeType: 1 },
      { blob: png, mimeType: 'image/png', mime_type: 'image/jpeg' },
      { blob: png, mimeType: 'image/png', mime_type: 'image/png' },
    ]) expect(lookup({ content: [text, resource(malformed)] })).toBeNull()
  })

  it('accepts a legacy RPC structured-only reply but requires content when resultType is explicit', () => {
    const structured = { structuredContent: { data: issue } }
    const rpc = (result: unknown) => lookup({ jsonrpc: '2.0', id: 1, result })
    expect(rpc(structured)).toMatchObject({ kind: 'list', items: [{ title: 'ART-15 · Poster' }] })
    expect(rpc(structured)).toEqual(lookup(structured))
    expect(rpc({ ...structured, content: null })).toBeNull()
    expect(rpc({ ...structured, resultType: 'complete' })).toBeNull()
    expect(rpc({ ...structured, isError: true })).toBeNull()
    expect(rpc(issue)).toBeNull()
  })

  it('keeps nonfinal results, RPC errors, malformed resources and conflicting projections in the original viewer', () => {
    const valid = { resultType: 'complete', content: [text], structuredContent: issue }
    for (const output of [
      { ...valid, resultType: 'input_required' }, { ...valid, resultType: 'other' }, { ...valid, resultType: null },
      { ...valid, content: {} }, { ...valid, isError: true }, { ...valid, resultType: undefined, isError: 'false' },
      { ...valid, content: [{ type: 'resource', resource: { uri: 'attachment:poster', text: 'x', blob: png } }] },
      { jsonrpc: '2.0', id: 1, error: { code: -1 }, result: valid },
      { jsonrpc: '2.0', id: 1, result: { ...valid, resultType: 'input_required' } },
      { jsonrpc: '2.0', id: 1, result: { ...valid, isError: true } },
    ]) expect(lookup(output)).toBeNull()
    expect(connectorResult('unregistered_getJiraIssue', JSON.stringify(valid))).toBeNull()
    expect(lookup({ ...valid, content: [{ ...photo, mimeType: 'image/svg+xml' }] })?.supplementalImages).toBeUndefined()
  })

  it('retains pagination on a wrapped Atlassian search with an empty page', () => {
    const search = (structuredContent: unknown) =>
      connectorResult('atlassian_searchJiraIssuesUsingJql', JSON.stringify({
        resultType: 'complete', content: [], structuredContent,
      }))
    expect(search({ data: { issues: [] }, nextPageToken: 'next' })).toMatchObject({
      kind: 'list', items: [], page: { more: true },
    })
    expect(search({ data: { issues: [] }, isLast: false })).toMatchObject({
      kind: 'list', items: [], page: { more: true },
    })
    expect(search({ data: { issues: [], isLast: true }, isLast: false })).not.toHaveProperty('page')
  })
})
