import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function preview(name: string, output: unknown) {
  const result = connectorResult(name, JSON.stringify(output))
  if (!result) throw new Error('Expected presentation for ' + name)
  return render(html`<${ConnectorOutput} result=${result} />`)
}

describe('Studio and developer tools', () => {
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
  })
  it('keeps the YouTube player offline until a user plays a validated video id', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = preview('youtube_search', { items: [{
      id: { videoId: 'abcdefghijk' }, snippet: { title: 'Concert', thumbnails: { default: { url: 'https://example.test' } } },
    }] })
    expect(view.container.querySelector('iframe, img')).toBeNull()
    expect(view.queryByRole('button', { name: /넓게 보기/ })).toBeNull()
    expect(fetch).not.toHaveBeenCalled()
    fireEvent.click(view.getByTestId('youtube-play-btn'))
    expect(view.container.querySelector('iframe')?.src).toBe('https://www.youtube-nocookie.com/embed/abcdefghijk?autoplay=1')
  })

  it('uses the actual fills, opacity, and frame sizes without executing paint strings', () => {
    const view = preview('figma_get_file', { document: { children: [{ type: 'CANVAS', children: [
      { id: '1:3', type: 'FRAME', name: 'Home', absoluteBoundingBox: { width: 320, height: 640 }, fills: [
        { type: 'SOLID', color: { r: 1, g: 0.5, b: 0 }, opacity: 0.5 },
        { type: 'SOLID', color: { r: 1, g: 'url(evil)', b: 0 } },
        { type: 'SOLID', visible: false, color: { r: 0, g: 0, b: 0 } },
      ] },
    ] }] } })
    expect(view.getByText('320 × 640')).toBeTruthy()
    expect(view.getByRole('group', { name: '채우기 색상' }).textContent).toBe('#ff800080')
  })

  it('draws only uniformly spaced Sentry occurrence buckets, preserving zero and the lifetime count', () => {
    const fields = { title: 'Timeout', shortId: 'API-2', count: '52', firstSeen: '2026-10-02T00:00:00Z' }
    const view = preview('sentry_search_issues', { issues: [
      { ...fields, stats: { '24h': [[1710000000, 4], [1710003600, 0], [1710007200, 2]] } },
      { ...fields, shortId: 'API-3', stats: { '24h': [[1710000000, 1], [1710003600, 1], [1710010800, 2]] } },
      { ...fields, shortId: 'API-4', stats: { '24h': [[1710000000, -1], [1710003600, 0]] } },
    ] })
    expect(view.getByRole('img', { name: /24h.*4, 0, 2/ })).toBeTruthy()
    expect(view.getAllByText('건수 52')).toHaveLength(3)
    expect(view.getAllByText('2026-10-02')).toHaveLength(3)
  })

  it('uses only the returned child bounds and solid colors for a Figma layout', () => {
    const child = { type: 'RECTANGLE', name: 'Hero', absoluteBoundingBox: { x: 30, y: 60, width: 80, height: 24 },
      fills: [{ type: 'SOLID', color: { r: 0, g: 0, b: 1 } }] }
    const view = preview('figma_get_node', {
      id: '0:1', type: 'FRAME', name: 'Page', absoluteBoundingBox: { x: 10, y: 35, width: 240, height: 340 },
      children: [{ ...child, opacity: 0.1 }, { ...child, opacity: 'invalid' }, { ...child, visible: false }, { ...child, fills: [{ type: 'IMAGE', imageRef: 'ignored' }] }],
    })
    const diagram = view.getByRole('img', { name: /Page.*레이어/ })
    const shapes = diagram.querySelectorAll('rect')
    expect(shapes).toHaveLength(1)
    expect(shapes[0]?.getAttribute('x')).toBe('20')
    expect(shapes[0]?.getAttribute('y')).toBe('25')
    expect(shapes[0]?.getAttribute('fill')).toBe('#0000ff')
    expect(shapes[0]?.getAttribute('opacity')).toBe('0.1')
  })

  it('uses a common seconds axis for the clips on every DAW track', () => {
    const view = preview('daw_list_tracks', { tracks: [
      { name: 'Drums', clips: [{ name: 'Fill', start: 6, duration: 2 }] },
      { name: 'Bass', clips: [{ name: 'Intro', start: 0, duration: 2 }] },
    ] })
    const fill = view.getByRole('img', { name: 'Fill · 6초부터 2초' })
    const intro = view.getByRole('img', { name: 'Intro · 0초부터 2초' })
    expect(fill.style.left).toBe('75%')
    expect(fill.style.width).toBe('25%')
    expect(intro.style.left).toBe('0%')
    expect(intro.style.width).toBe(fill.style.width)
  })

  it('places overlapping clips separately and reuses space for adjacent clips', () => {
    const view = preview('daw_list_tracks', [{ name: 'FX', clips: [
      { name: 'B', start: 1, duration: 2 }, { name: 'A', start: 0, duration: 2 }, { name: 'C', start: 2, duration: 2 },
    ] }])
    const lane = (name: string) => view.getByRole('img', { name: new RegExp('^' + name) }).style.getPropertyValue('--clip-lane')
    expect(lane('A')).not.toBe(lane('B'))
    expect(lane('A')).toBe(lane('C'))
  })

  it('resolves Figma nodes by id and preserves snippet indentation', () => {
    const view = preview('figma_get_nodes', { nodes: { '1:3': { document: { id: '1:3', type: 'FRAME', name: 'Home' } } } })
    expect(view.getByText('Home')).toBeTruthy()
    const snippet = '    if x:\n        run()\n    done()'
    const ide = preview('ide_diagnostics', [{ file: 'main.py', message: 'Indentation', snippet }])
    expect(ide.container.querySelector('pre')?.textContent).toBe(snippet)
  })

  it('converts LSP positions once and treats paths and snippets as inert text', () => {
    const view = preview('vscode_get_diagnostics', { diagnostics: [
      { file: 'main.ts', range: { start: { line: 0, character: 7 } }, message: 'Undefined', snippet: '<button>code</button>' },
    ] })
    expect(view.getByText('main.ts:1:8')).toBeTruthy()
    expect(view.getByText('<button>code</button>')).toBeTruthy()
    expect(view.container.querySelector('a, pre button')).toBeNull()
    expect(view.queryByRole('button', { name: 'code' })).toBeNull()
  })

  it('keeps a failing Playwright test visible within a successful report lookup', () => {
    const view = preview('playwright_test_report', { suites: [{ specs: [], suites: [{ specs: [
      { ok: false, title: 'Launch', file: 'app.ts', tests: [{ projectName: 'Web', status: 'unexpected',
        results: [{ status: 'failed', duration: 20, error: { message: 'Timeout' } }] }] },
    ] }] }] })
    expect(view.getByText('Timeout')).toBeTruthy()
    expect(view.getByText('unexpected')).toBeTruthy()
  })

  const examples: Array<[string, unknown, string]> = [
    ['spotify_search_tracks', { tracks: { items: [{ name: 'Origin', artists: [{ name: 'Duo' }], duration_ms: 185000 }] } }, '3:05'],
    ['applemusic_search', { results: { songs: { data: [{ attributes: { name: 'Lumen', artistName: 'Band' } }] } } }, 'Band'],
    ['ide_getDiagnostics', { diagnostics: [{ message: 'Oops', file: 'a.ts', code: 0 }] }, '코드 0'],
    ['vscode_get_diagnostics', { diagnostics: [{ message: 'Oops', file: 'a.ts', severity: 1 }] }, '등급 1'],
    ['daw_list_tracks', { tracks: [{ name: 'Vocal', clips: [] }] }, '클립 0'],
    ['xcode_XcodeListNavigatorIssues', { issues: [{ filePath: 'View.swift', message: 'Build', line: 8 }] }, 'View.swift:8'],
    ['adb_devices', { devices: [{ serial: 'local-5554', state: 'offline' }] }, 'offline'],
    ['ego-lite_list_tabs', { tabs: [{ title: 'App', url: 'https://docs.example.test/dashboard' }] }, 'docs.example.test'],
    ['BrowserTabs', { tabs: [{ title: '', url: 'about:blank' }, { title: '', url: 'https://example.test' }] }, 'example.test'],
    ['masc_browser_tabs', { tabs: [{ title: 'Page', url: 'https://docs.example.test/dashboard' }] }, 'Page'],
  ]
  it.each(examples)('presents %s', (tool, data, text) => {
    expect(preview(tool, data).getByText(text)).toBeTruthy()
  })

  it('falls back on invalid or purely textual results without inferring output from the tool name', () => {
    for (const [name, output] of [
      ['youtube_search', { items: [{ id: 'x/y', snippet: { title: 'video' } }] }],
      ['daw_list_tracks', [{ name: 'A', clips: [{ start: -2, duration: 3 }] }]],
      ['spotify_search_tracks', { tracks: { items: [{ name: 'A', artists: [null] }] } }],
      ['figma_get_metadata', '<frame>'],
      ['figma_get_nodes', { nodes: { X: { document: { id: 'Y', type: 'FRAME', name: 'Home' } } } }],
      ['playwright_test_report', { suites: [{ specs: [], suites: [null] }] }],
      ['playwright_test_report', { ok: false, suites: [] }],
      ['playwright_test_report', { suites: [{ specs: [{ ok: false, error: 'unavailable', tests: [] }] }] }],
      ['BrowserTabs', { tabs: [], complete: false, unavailableTabs: [] }],
      ['masc_browser_tabs', { tabs: [], complete: false, unavailableTabs: [{ id: 7, error: 'unavailable' }] }],
      ['masc_browser_tabs', { tabs: [{ title: 'A', url: 'https://example.test' }], unavailableTabs: [{ id: 3, error: 'closed' }] }],
      ['ego-lite_list_tabs', [{ title: 'Invalid', url: 'javascript:void(0)' }]],
    ] as const) expect(connectorResult(name, JSON.stringify(output))).toBeNull()
  })
})
