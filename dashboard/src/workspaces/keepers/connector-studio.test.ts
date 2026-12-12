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

  it('converts LSP positions once and treats paths and snippets as inert text', () => {
    const view = preview('vscode_get_diagnostics', { diagnostics: [
      { file: 'main.ts', range: { start: { line: 0, character: 7 } }, message: 'Undefined', snippet: '<button>code</button>' },
    ] })
    expect(view.getByText('main.ts:1:8')).toBeTruthy()
    expect(view.getByText('<button>code</button>')).toBeTruthy()
    expect(view.container.querySelector('a,button')).toBeNull()
  })

  it('keeps a failing Playwright test visible within a successful report lookup', () => {
    const view = preview('playwright_test_report', { suites: [{ specs: [], suites: [{ specs: [
      { title: 'Launch', file: 'app.ts', tests: [{ projectName: 'Web', status: 'unexpected',
        results: [{ status: 'failed', duration: 20, error: { message: 'Timeout' } }] }] },
    ] }] }] })
    expect(view.getByText('Timeout')).toBeTruthy()
    expect(view.getByText('unexpected')).toBeTruthy()
  })

  const examples: Array<[string, unknown, string]> = [
    ['spotify_search_tracks', { tracks: { items: [{ name: 'Origin', artists: [{ name: 'Duo' }], duration_ms: 185000 }] } }, '3:05'],
    ['applemusic_search', { results: { songs: { data: [{ attributes: { name: 'Lumen', artistName: 'Band' } }] } } }, 'Band'],
    ['ide_getDiagnostics', { diagnostics: [{ message: 'Oops', file: 'a.ts', code: 0 }] }, '0'],
    ['xcode_XcodeListNavigatorIssues', { issues: [{ filePath: 'View.swift', message: 'Build', line: 8 }] }, 'View.swift:8'],
    ['adb_devices', { devices: [{ serial: 'local-5554', state: 'offline' }] }, 'offline'],
    ['ego-lite_list_tabs', { tabs: [{ title: 'App', url: 'https://docs.example.test/dashboard' }] }, 'docs.example.test'],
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
      ['playwright_test_report', { suites: [{ specs: [], suites: [null] }] }],
      ['ego-lite_list_tabs', [{ title: 'Invalid', url: 'javascript:void(0)' }]],
    ] as const) expect(connectorResult(name, JSON.stringify(output))).toBeNull()
  })
})
