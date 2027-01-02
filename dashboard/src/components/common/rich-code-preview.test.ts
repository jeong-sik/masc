// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  AlphaTexScoreView,
  MidiScorePlayer,
  measureScoreRenderWidth,
  resolveAlphaTabThemePalette,
  resolveCssColorToRgba,
} from './alphatab-score'
import {
  HighlightedCodeBlock,
  PELE_FENCE_TAGS,
  RichCodePreviewCard,
  enhanceRichCode,
  injectPeleThemeIntoSvg,
  isValidSvgDocument,
  resolvePeleThemeVars,
  richCodeKind,
} from './rich-code-preview'
import { parseChartFenceJson } from '../../lib/chart-block'
import { extractIdeMemos, indexLineIdeMemos } from '../../lib/ide-memo'
import { StructuredChartView } from './structured-chart'
import diagramFenceTags from '../../lib/diagram-fence-tags.json'

// Minimal valid SMF Format 0 MIDI file (1 track, middle C quarter note, 120 BPM).
const MINIMAL_MIDI_BYTES = new Uint8Array([
  0x4d, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x01, 0x01, 0xe0,
  0x4d, 0x54, 0x72, 0x6b, 0x00, 0x00, 0x00, 0x13,
  0x00, 0xff, 0x51, 0x03, 0x07, 0xa1, 0x20,
  0x00, 0x90, 0x3c, 0x64,
  0x83, 0x60, 0x80, 0x3c, 0x00,
  0x00, 0xff, 0x2f, 0x00,
])

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  document.documentElement.removeAttribute('data-theme')
  document.documentElement.removeAttribute('data-dashboard-look')
})

function exercisePreview(button: HTMLElement) {
  expect(fireEvent.keyDown(button, { key: 'Enter' })).toBe(true)
  fireEvent.click(button)
  const close = document.querySelector<HTMLElement>('[role="dialog"][aria-modal="true"] button[aria-label="닫기"]')!
  expect(document.activeElement).toBe(close)
  expect(fireEvent.keyDown(close, { key: 'Enter', repeat: true })).toBe(false)
  fireEvent.click(close)
  expect(document.activeElement).toBe(button)
  expect(fireEvent.keyDown(button, { key: 'Enter', repeat: true })).toBe(false)
  expect(fireEvent.keyDown(button, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
}

describe('AlphaTex score rendering, theme palette, profile switching, diagnostics, and synth fallback', () => {
  it('enforces minimum 560px render width when host clientWidth is 0 and resolves dark/light palettes', () => {
    const el = document.createElement('div')
    Object.defineProperty(el, 'clientWidth', { value: 0, configurable: true })
    expect(measureScoreRenderWidth(el)).toBe(560)

    vi.stubGlobal('matchMedia', () => ({ matches: true }))
    el.style.setProperty('--brass-1', '#83ceec')
    const darkPalette = resolveAlphaTabThemePalette(el)
    expect(darkPalette.isLight).toBe(false)
    expect(darkPalette.barNumber).toBe('#83ceec')
    expect(darkPalette.mainGlyph).toBeTruthy()
    expect(darkPalette.staffLine).toBeTruthy()

    document.documentElement.setAttribute('data-theme', 'light')
    el.style.setProperty('--brass-1', '#8f3320')
    const lightPalette = resolveAlphaTabThemePalette(el)
    expect(lightPalette.barNumber).toBe('#8f3320')
    expect(lightPalette.isLight).toBe(true)
    expect(lightPalette.mainGlyph).not.toBe(darkPalette.mainGlyph)

    expect(resolveCssColorToRgba('#123456', '#000000')).toBe('#123456')
    expect(resolveCssColorToRgba('rgb(10, 20, 30)', '#000000')).toBe('rgb(10, 20, 30)')
    expect(resolveCssColorToRgba('', '#abcdef')).toBe('#abcdef')
  })

  it('renders valid AlphaTex SVG, switches StaveProfile (악보+탭 / 탭 / 악보), opens zoom modal, and reports missing AudioContext gracefully', async () => {
    const view = render(html`
      <${AlphaTexScoreView} source=${'\\title "Test Riff" \\tempo 120 . 0.6 2.6 3.6 0.5'} />
    `)

    await waitFor(() => {
      const svgHost = view.getByTestId('alphatex-score-svg')
      expect(svgHost.querySelector('svg')).not.toBeNull()
    }, { timeout: 10000 })

    // Default fretted AlphaTex selects 악보+탭
    const scoreTabBtn = view.getByRole('button', { name: '악보+탭' })
    const tabBtn = view.getByRole('button', { name: '탭' })
    const scoreBtn = view.getByRole('button', { name: '악보' })
    expect(scoreTabBtn.getAttribute('aria-pressed')).toBe('true')

    fireEvent.click(tabBtn)
    expect(tabBtn.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(scoreBtn)
    expect(scoreBtn.getAttribute('aria-pressed')).toBe('true')

    const zoom = view.getByRole('button', { name: '악보 확대 보기' })
    exercisePreview(zoom)
    const scoreSvg = view.getByTestId('alphatex-score-svg')
    expect(scoreSvg.getAttribute('role')).toBe('button')
    expect(scoreSvg.tabIndex).toBe(0)
    expect(scoreSvg.getAttribute('aria-label')).toBe('악보 크게 보기')

    scoreBtn.focus()
    fireEvent.click(scoreSvg)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(document.activeElement).toBe(zoom)

    // Keyboard activation on zoomable score surface (held Space prevents scroll without opening; Enter/Space open zoom)
    expect(fireEvent.keyDown(scoreSvg, { key: ' ', repeat: true })).toBe(false)
    expect(view.queryByRole('button', { name: '닫기' })).toBeNull()
    expect(fireEvent.keyDown(scoreSvg, { key: 'Enter' })).toBe(false)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    expect(fireEvent.keyDown(scoreSvg, { key: ' ' })).toBe(false)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))

    // Clicking Play in jsdom (no AudioContext) surfaces graceful inline notice instead of throwing
    fireEvent.click(view.getByRole('button', { name: '악보 재생' }))
    const errBox = await view.findByTestId('alphatab-synth-error')
    expect(errBox.textContent).toContain('Web Audio')

    // Speed selector cycles 1x -> 1.25x -> 0.5x -> 0.75x -> 1x
    const speedBtn = view.getByTestId('alphatab-speed-btn')
    expect(speedBtn.textContent?.trim()).toBe('1x')
    fireEvent.click(speedBtn)
    expect(speedBtn.textContent?.trim()).toBe('1.25x')
    fireEvent.click(speedBtn)
    expect(speedBtn.textContent?.trim()).toBe('0.5x')

    // Copy source button exists
    expect(view.getByTestId('alphatex-copy-source')).toBeTruthy()
  })

  it('renders explicit inline diagnostic card on malformed AlphaTex instead of removing host', async () => {
    const view = render(html`
      <${AlphaTexScoreView} source=${'\\tempo not-a-number . ::: invalid %%%'} />
    `)

    const errCard = await view.findByTestId('alphatex-error-card', {}, { timeout: 10000 })
    expect(errCard.querySelector('[role="alert"]')).not.toBeNull()
    expect(errCard.textContent).toContain('AlphaTex')
    expect(errCard.querySelector('pre code')?.textContent).toContain('not-a-number')
  })

  it('parses SMF MIDI bytes in <MidiScorePlayer> and toggles inline notation without using <audio>', async () => {
    const view = render(html`<${MidiScorePlayer} bytes=${MINIMAL_MIDI_BYTES} title="melody.mid" />`)

    await waitFor(() => {
      expect(view.getByTestId('midi-player')).toBeTruthy()
    }, { timeout: 10000 })

    expect(view.container.querySelector('audio')).toBeNull()
    expect(view.container.textContent).toContain('♩=120')
    expect(view.container.textContent).toContain('1 트랙')

    // Toggle inline notation view
    fireEvent.click(view.getByRole('button', { name: '악보 보기' }))
    await waitFor(() => {
      const svgHost = view.getByTestId('alphatex-score-svg')
      expect(svgHost.querySelector('svg')).not.toBeNull()
    }, { timeout: 10000 })
  })
})

describe('Pele 33-type diagram support & theme variables', () => {
  it('keeps the shared fence list in the shape the OCaml build accepts', () => {
    // lib/diagram_fence/dune builds OCaml from this file, and
    // scripts/diagram-fence-tags-ml.py stops that build on these same rules.
    // A change to this file alone runs this dashboard check but not
    // `dune build @check` (scripts/ci/pr_source_changes.py counts dashboard/
    // as no build input), so the rules are checked here before merge.
    expect(diagramFenceTags.length).toBeGreaterThan(0)
    expect(new Set(diagramFenceTags).size).toBe(diagramFenceTags.length)
    for (const tag of diagramFenceTags) {
      expect(tag).toMatch(/^[a-z0-9][a-z0-9_-]*$/)
    }
  })

  it('recognizes unambiguous Pele diagram/chart fence tags and excludes generic code-fence words', () => {
    // src/lib/diagram-fence-tags.json is the one list; the server and the TUI
    // build from the same file, so this test reads it instead of keeping a copy.
    expect(PELE_FENCE_TAGS.size).toBe(diagramFenceTags.length)
    for (const tag of diagramFenceTags) {
      expect(PELE_FENCE_TAGS.has(tag)).toBe(true)
      expect(richCodeKind(tag)).toBe('diagram')
      expect(richCodeKind(` ${tag.toUpperCase()} `)).toBe('diagram')
    }
    for (const genericTag of ['class', 'state', 'block', 'er', 'sequence', 'journey', 'packet', 'requirement', 'info']) {
      expect(PELE_FENCE_TAGS.has(genericTag)).toBe(false)
      expect(richCodeKind(genericTag)).toBeNull()
    }
    expect(richCodeKind('alphatex')).toBe('alphatex')
    expect(richCodeKind('atex')).toBe('alphatex')
    expect(richCodeKind('chart')).toBe('chart')
    expect(richCodeKind('typescript')).toBeNull()
  })

  it('resolves all Pele theme CSS variables including --pele-accent, fonts, and --pele-series-1..8', () => {
    const vars = resolvePeleThemeVars(document.createElement('div'))
    expect(vars['--pele-fg']).toBeTruthy()
    expect(vars['--pele-bg']).toBeTruthy()
    expect(vars['--pele-line']).toBeTruthy()
    expect(vars['--pele-font']).toBeTruthy()
    expect(vars['--pele-font-mono']).toBeTruthy()
    expect(vars['--pele-accent']).toBeTruthy()
    for (let i = 1; i <= 8; i += 1) {
      expect(vars[`--pele-series-${i}`]).toBeTruthy()
    }
  })

  it('merges Pele theme vars into an existing root <svg style="..."> without duplicating the XML style attribute', () => {
    const peleStyleSvg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 86 160" style="max-width:100%;height:auto;--_bg:var(--pele-bg,#fff)"><rect width="10" height="10"/></svg>'
    const merged = injectPeleThemeIntoSvg(peleStyleSvg, {
      '--pele-fg': '#ebe6dd',
      '--pele-bg': '#1b1a18',
    })
    const openTag = merged.match(/^<svg\b[^>]*>/)?.[0] ?? ''
    expect(openTag.match(/\bstyle=/g)).toHaveLength(1)
    expect(openTag).toContain('max-width:100%;height:auto;--_bg:var(--pele-bg,#fff);--pele-fg:#ebe6dd;--pele-bg:#1b1a18')
    const parsed = new DOMParser().parseFromString(merged, 'image/svg+xml')
    expect(parsed.querySelector('parsererror')).toBeNull()

    // Also injects xmlns and style cleanly when missing on root <svg>
    const bareSvg = '<svg viewBox="0 0 10 10"><rect width="10" height="10"/></svg>'
    const bareMerged = injectPeleThemeIntoSvg(bareSvg, { '--pele-fg': '#111' })
    const bareOpenTag = bareMerged.match(/^<svg\b[^>]*>/)?.[0] ?? ''
    expect(bareOpenTag).toContain('xmlns="http://www.w3.org/2000/svg"')
    expect(bareOpenTag.match(/\bstyle=/g)).toHaveLength(1)
    expect(new DOMParser().parseFromString(bareMerged, 'image/svg+xml').querySelector('parsererror')).toBeNull()

    // Handles XML prolog, comments mentioning <svg>, attribute text containing style=/xmlns=, and XML-escapes values
    const complexSvg = '<?xml version="1.0" encoding="UTF-8"?>\n<!-- <svg style="wrong" xmlns="http://wrong"> -->\n<svg data-note="a&gt;b style=&quot;fake&quot; xmlns=&quot;fake&quot;" data-style="keep" data-xmlns="custom" style=\'max-width:100%;\'><rect width="4" height="4"/></svg>'
    const complexMerged = injectPeleThemeIntoSvg(complexSvg, {
      '--pele-fg': '#111',
      '--pele-note': 'a&b<c>"\'',
    })
    const complexDoc = new DOMParser().parseFromString(complexMerged, 'image/svg+xml')
    expect(complexDoc.querySelector('parsererror')).toBeNull()
    const complexRoot = complexDoc.documentElement
    expect(complexRoot.localName).toBe('svg')
    expect(complexRoot.namespaceURI).toBe('http://www.w3.org/2000/svg')
    expect(complexRoot.firstElementChild?.namespaceURI).toBe('http://www.w3.org/2000/svg')
    expect(complexRoot.getAttribute('xmlns')).toBe('http://www.w3.org/2000/svg')
    expect(complexRoot.getAttribute('data-style')).toBe('keep')
    expect(complexRoot.getAttribute('data-xmlns')).toBe('custom')
    expect(complexRoot.getAttribute('data-note')).toBe('a>b style="fake" xmlns="fake"')
    expect(complexRoot.getAttribute('style')).toBe('max-width:100%;--pele-fg:#111;--pele-note:a&b<c>"\';color:var(--pele-fg)')

    // Rejects malformed XML, non-SVG roots, and foreign XML namespaces
    expect(isValidSvgDocument('<svg xmlns="http://www.w3.org/2000/svg"><rect/></svg>')).toBe(true)
    expect(isValidSvgDocument('<div>not svg</div>')).toBe(false)
    expect(isValidSvgDocument('<figure><svg xmlns="http://www.w3.org/2000/svg"/></figure>')).toBe(false)
    expect(isValidSvgDocument('<svg xmlns="urn:unrelated"/>')).toBe(false)
    expect(isValidSvgDocument('<svg><unclosed></svg>')).toBe(false)
  })

  it('renders a Pele diagram with injected theme vars, valid single-style XML SVG, lightbox zoom, and explicit error banner on invalid syntax', async () => {
    const view = render(html`
      <${RichCodePreviewCard}
        kind="diagram"
        lang="pie"
        source=${'pie title Distribution\n  "Alpha" : 40\n  "Beta" : 60'}
      />
    `)

    await waitFor(() => {
      const img = view.container.querySelector('img.rich-code-diagram-img') as HTMLImageElement | null
      expect(img).not.toBeNull()
      const decodedSvg = decodeURIComponent(img!.src.replace(/^data:image\/svg\+xml;charset=utf-8,/, ''))
      const openTag = decodedSvg.match(/^<svg\b[^>]*>/)?.[0] ?? ''
      expect(openTag.match(/\bstyle=/g)).toHaveLength(1)
      expect(new DOMParser().parseFromString(decodedSvg, 'image/svg+xml').querySelector('parsererror')).toBeNull()
      expect(decodedSvg).toContain('--pele-accent:')
      expect(decodedSvg).toContain('--pele-font:')
      expect(decodedSvg).toContain('--pele-font-mono:')
      expect(decodedSvg).toMatch(/color:var\(--(?:pele-fg|_fg)\)/)
      expect(decodedSvg).toContain('--pele-series-1:')
      expect(decodedSvg).toContain('--pele-series-8:')
    }, { timeout: 10000 })

    exercisePreview(view.getByRole('button', { name: '다이어그램 확대 보기' }))
    exercisePreview(view.getByRole('button', { name: '다이어그램 크게 보기' }))

    // Invalid syntax shows error card with source fallback
    cleanup()
    const bad = render(html`
      <${RichCodePreviewCard} kind="diagram" lang="mermaid" source=${'totally_unknown_directive >>> ???'} />
    `)
    const errCard = await bad.findByTestId('pele-error-card', {}, { timeout: 10000 })
    expect(errCard.querySelector('[role="alert"]')).not.toBeNull()
    expect(errCard.querySelector('pre code')?.textContent).toContain('totally_unknown_directive')
  })

  it('repaints an open diagram when only the picture is hidden and restored', async () => {
    const style = document.createElement('style')
    style.textContent = `
      .rich-code-card { --fg-1: #111111; --brass-1: #875012; }
      html[data-dashboard-look="ink"] .rich-code-card { --fg-1: #203e54; --brass-1: #911a2b; }
    `
    document.head.append(style)
    const root = document.documentElement
    root.dataset.dashboardLook = 'ink'
    try {
      const view = render(html`
        <${RichCodePreviewCard} kind="diagram" lang="mermaid" source=${'flowchart LR\n  A --> B'} />
      `)
      const image = await view.findByRole('img', {}, { timeout: 10000 })
      const colors = () => {
        const url = image.getAttribute('src') ?? ''
        const xml = decodeURIComponent(url.slice(url.indexOf(',') + 1))
        const svg = new DOMParser().parseFromString(xml, 'image/svg+xml').querySelector('svg')
        return [svg?.style.getPropertyValue('--pele-fg'), svg?.style.getPropertyValue('--pele-accent')]
      }
      expect(colors()).toEqual(['#203e54', '#911a2b'])
      await act(async () => { delete root.dataset.dashboardLook })
      expect(colors()).toEqual(['#111111', '#875012'])
      await act(async () => { root.dataset.dashboardLook = 'ink' })
      expect(colors()).toEqual(['#203e54', '#911a2b'])
    } finally {
      style.remove()
    }
  })

  it('mounts and cleans up rich previews cleanly via enhanceRichCode', async () => {
    const root = document.createElement('div')
    root.innerHTML = '<pre><code class="language-chart">{"type":"bar","title":"Q1","labels":["A","B"],"series":[{"label":"Rev","values":[10,20]}]}</code></pre>'
    let unmount = () => {}
    // The preview is drawn in the microtask after enhanceRichCode returns.
    await act(async () => { unmount = enhanceRichCode(root) })
    expect(root.querySelector('[data-testid="chart-preview-card"]')).not.toBeNull()
    expect(root.querySelector('[data-testid="structured-chart"]')).not.toBeNull()
    await act(async () => { unmount() })
    expect(root.querySelector('[data-testid="chart-preview-card"]')).toBeNull()
  })
})

describe('Structured charts (line / bar / area / pie) & markdown-blocks fence parsing', () => {
  it('parses valid ```chart JSON fences and returns null for malformed JSON', () => {
    const bar = parseChartFenceJson(JSON.stringify({
      type: 'bar',
      title: 'Latency (ms)',
      labels: ['P50', 'P95', 'P99'],
      yLabel: 'ms',
      series: [{ label: 'API', values: [-2.5, 14.2, 42.5] }],
    }))
    expect(bar).toMatchObject({
      t: 'chart',
      chartType: 'bar',
      title: 'Latency (ms)',
      labels: ['P50', 'P95', 'P99'],
      yLabel: 'ms',
    })

    expect(parseChartFenceJson('{ invalid json')).toBeNull()
    expect(parseChartFenceJson('{"title":"No series"}')).toBeNull()
  })

  it('shows the source, and no chart, when a value is missing or the type is not a chart the server draws', () => {
    const chart = {
      type: 'line', title: '응답 시간', labels: ['월', '화', '수'],
      series: [{ label: 'p95', values: [12, 20, 30] }],
    }
    const shown = (fields: Record<string, unknown>) => {
      cleanup()
      const source = JSON.stringify({ ...chart, ...fields })
      const view = render(html`<${RichCodePreviewCard} kind="chart" source=${source} />`)
      return view.queryByTestId('structured-chart') ? 'chart'
        : view.getByTestId('chart-error-card').textContent!.includes(source) ? 'source' : 'nothing'
    }
    expect(shown({})).toBe('chart')
    // Without the gap the 30 of 수 would be drawn under 화.
    expect(shown({ series: [{ label: 'p95', values: [12, null, 30] }] })).toBe('source')
    expect(shown({ series: [chart.series[0], { label: 'p99' }] })).toBe('source')
    expect(shown({ type: 'scatter' })).toBe('source')
    expect(shown({ title: undefined })).toBe('source')
    expect(shown({ labels: ['월', null, '수'] })).toBe('source')
  })

  it('reads the type under each of its names, and a number as a label', () => {
    const fence = (fields: Record<string, unknown>) => parseChartFenceJson(JSON.stringify({
      title: '연도별 주문', labels: [2025, 0.5], series: [{ label: '주문', values: [3, 5] }], ...fields,
    }))
    for (const name of ['type', 'chart_type', 'chartType', 'kind']) {
      expect(fence({ [name]: 'bar' })).toMatchObject({ chartType: 'bar', labels: ['2025', '0.5'] })
    }
  })

  it('renders line, bar, area, and pie charts with negative/decimal ticks, X labels, and interactive hover readout', () => {
    const baseSeries = [{ label: 'Delta', values: [-12.5, 0, 24.5, 42.5] }]
    const labels = ['Jan', 'Feb', 'Mar', 'Apr']

    for (const chartType of ['line', 'bar', 'area'] as const) {
      cleanup()
      const view = render(html`
        <${StructuredChartView}
          block=${{ t: 'chart', chartType, title: `Test ${chartType}`, labels, series: baseSeries, xLabel: 'Month', yLabel: 'Score' }}
        />
      `)
      const chart = view.getByTestId('structured-chart')
      expect(chart.getAttribute('data-chart-type')).toBe(chartType)
      expect(chart.textContent).toContain('-12.5')
      expect(chart.textContent).toContain('42.5')
      expect(chart.textContent).toContain('Jan')
      expect(chart.textContent).toContain('Apr')

      if (chartType === 'bar') {
        const rect = chart.querySelector('rect')!
        expect(rect).not.toBeNull()
        fireEvent.mouseEnter(rect)
      } else {
        const dot = chart.querySelector('circle')!
        expect(dot).not.toBeNull()
        fireEvent.mouseEnter(dot)
      }
      expect(view.getByTestId('chart-hover-readout').textContent).toContain('Delta: -12.5')
    }

    // Pie chart
    cleanup()
    const pieView = render(html`
      <${StructuredChartView}
        block=${{
          t: 'chart',
          chartType: 'pie',
          title: 'Budget Split',
          labels: ['Compute', 'Storage', 'Network'],
          series: [{ label: 'USD', values: [50, 30, 20] }],
        }}
      />
    `)
    const pieEl = pieView.getByTestId('structured-chart')
    expect(pieEl.getAttribute('data-chart-type')).toBe('pie')
    expect(pieEl.querySelectorAll('path').length).toBe(3)
    expect(pieEl.textContent).toContain('Compute')
    expect(pieEl.textContent).toContain('50%')
  })

  it('exposes keyboard-scrollable region on HighlightedCodeBlock, resets copy timer on double-copy, and cancels timer on unmount', async () => {
    const originalClipboard = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    let pendingWrite: (() => void) | null = null
    let deferWrite = false
    const writeText = vi.fn(async () => {
      if (deferWrite) {
        await new Promise<void>((resolve) => { pendingWrite = resolve })
      }
    })
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { writeText } })
    vi.useFakeTimers()
    const clearSpy = vi.spyOn(globalThis, 'clearTimeout')
    const setSpy = vi.spyOn(globalThis, 'setTimeout')
    const flushMicrotasks = async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    }
    try {
      const view = render(html`<${HighlightedCodeBlock} source=${'const a = 1\nconst b = 2'} rawLang="ts" />`)
      const pre = view.container.querySelector<HTMLPreElement>('pre.rich-code-pre')!
      expect(pre.tabIndex).toBe(0)
      expect(pre.getAttribute('role')).toBe('region')
      expect(pre.getAttribute('aria-label')).toContain('TS')

      const copyBtn = view.getByTestId('rich-code-copy-btn')
      expect(copyBtn.textContent?.trim()).toBe('복사')

      // First copy starts a 1500ms feedback timer.
      await act(async () => {
        fireEvent.click(copyBtn)
        await flushMicrotasks()
      })
      expect(copyBtn.textContent?.trim()).toBe('복사됨')

      // Second copy at 1000ms cancels the earlier timer so feedback does not clear at 1500ms.
      act(() => { vi.advanceTimersByTime(1000) })
      expect(copyBtn.textContent?.trim()).toBe('복사됨')
      await act(async () => {
        fireEvent.click(copyBtn)
        await flushMicrotasks()
      })
      act(() => { vi.advanceTimersByTime(1000) })
      expect(copyBtn.textContent?.trim()).toBe('복사됨')
      act(() => { vi.advanceTimersByTime(600) })
      expect(copyBtn.textContent?.trim()).toBe('복사')

      // Unmount while a copy feedback timer is active cancels the timer cleanly.
      await act(async () => {
        fireEvent.click(copyBtn)
        await flushMicrotasks()
      })
      expect(copyBtn.textContent?.trim()).toBe('복사됨')
      const clearsBeforeUnmount = clearSpy.mock.calls.length
      view.unmount()
      expect(clearSpy.mock.calls.length).toBeGreaterThan(clearsBeforeUnmount)
      act(() => { vi.advanceTimersByTime(2000) })

      // Unmount while clipboard write is still pending schedules no post-unmount timer.
      deferWrite = true
      const view2 = render(html`<${HighlightedCodeBlock} source=${'let x = 1'} rawLang="ts" />`)
      fireEvent.click(view2.getByTestId('rich-code-copy-btn'))
      expect(pendingWrite).not.toBeNull()
      view2.unmount()
      const setsBeforeResolve = setSpy.mock.calls.length
      await act(async () => {
        pendingWrite!()
        await flushMicrotasks()
      })
      expect(setSpy.mock.calls.length).toBe(setsBeforeResolve)
    } finally {
      clearSpy.mockRestore()
      setSpy.mockRestore()
      vi.useRealTimers()
      if (originalClipboard) Object.defineProperty(navigator, 'clipboard', originalClipboard)
      else Reflect.deleteProperty(navigator, 'clipboard')
    }
  })

  it('clears line selection, recent-added checkmarks, and memo-jump state immediately when switching between byte-identical files via scopeKey', () => {
    const identicalSource = [
      '// masc(alpha) decision: keep linear history',
      'export const first = 1',
      'export const second = 2',
    ].join('\n')
    const memos = indexLineIdeMemos(extractIdeMemos(identicalSource))
    const onLineSteer = vi.fn()
    const onBatchLinesSteer = vi.fn()

    const view = render(html`
      <${HighlightedCodeBlock}
        source=${identicalSource}
        rawLang="ts"
        scopeKey="lib/file-a.ts"
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    // 1. Select lines 1..2, click quick-steer `+` on line 2, and jump to memo line 1
    const selectBtns = view.getAllByTestId('code-line-select-btn')
    fireEvent.click(selectBtns[0]!)
    fireEvent.click(selectBtns[1]!, { shiftKey: true })
    expect(view.getByTestId('code-line-batch-bar').textContent).toContain('선택 2줄')
    expect(view.container.querySelectorAll('.rich-code-row.is-line-selected')).toHaveLength(2)

    const steerBtns = view.getAllByTestId('code-line-steer-btn')
    fireEvent.click(steerBtns[1]!)
    expect(steerBtns[1]!.getAttribute('data-added')).toBe('true')
    expect(steerBtns[1]!.textContent).toBe('✓')

    fireEvent.click(view.container.querySelector('.ide-memo-chip')!)
    expect(view.container.querySelector('.rich-code-row.is-memo-jumped')).not.toBeNull()

    // 2. Switch to a byte-identical second file (only scopeKey changes) -> all 3 transient states clear immediately
    view.rerender(html`
      <${HighlightedCodeBlock}
        source=${identicalSource}
        rawLang="ts"
        scopeKey="lib/file-b.ts"
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    expect(view.queryByTestId('code-line-batch-bar')).toBeNull()
    expect(view.container.querySelectorAll('.rich-code-row.is-line-selected')).toHaveLength(0)
    for (const btn of view.getAllByTestId('code-line-select-btn')) {
      expect(btn.getAttribute('aria-pressed')).toBe('false')
    }
    for (const btn of view.getAllByTestId('code-line-steer-btn')) {
      expect(btn.getAttribute('data-added')).toBeNull()
      expect(btn.textContent).toBe('+')
    }
    expect(view.container.querySelector('.rich-code-row.is-memo-jumped')).toBeNull()

    // 3. Returning to file-a must NOT resurrect the cleared selection, checkmark, or memo-jump
    view.rerender(html`
      <${HighlightedCodeBlock}
        source=${identicalSource}
        rawLang="ts"
        scopeKey="lib/file-a.ts"
        ideMemos=${memos}
        onLineSteer=${onLineSteer}
        onBatchLinesSteer=${onBatchLinesSteer}
      />
    `)

    expect(view.queryByTestId('code-line-batch-bar')).toBeNull()
    expect(view.container.querySelectorAll('.rich-code-row.is-line-selected')).toHaveLength(0)
    expect(view.getAllByTestId('code-line-steer-btn')[1]!.getAttribute('data-added')).toBeNull()
    expect(view.container.querySelector('.rich-code-row.is-memo-jumped')).toBeNull()
  })
})
