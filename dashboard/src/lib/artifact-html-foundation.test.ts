// @vitest-environment jsdom

import { afterEach, describe, expect, it } from 'vitest'
import ELEMENT_CSS from './artifact-foundation/elements.css?raw'
import {
  parseMascChartTable,
  prepareArtifactHtmlPreview,
  prepareArtifactHtmlPreviewWithMeta,
  readArtifactFoundationTheme,
  readDashboardStyleNonce,
} from './artifact-html-foundation'
import KIND_CSS from './artifact-foundation/kinds.css?raw'
import { estimateTextWidthPx } from './artifact-masc-charts'

afterEach(() => {
  document.documentElement.removeAttribute('data-theme')
  document.documentElement.removeAttribute('data-theme-preset')
  document.documentElement.removeAttribute('style')
})

function parseTable(htmlSnippet: string): HTMLTableElement {
  const doc = new DOMParser().parseFromString(htmlSnippet, 'text/html')
  return doc.querySelector('table') as HTMLTableElement
}

describe('element styles', () => {
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(ELEMENT_CSS)
  const inks = Array.from(sheet.cssRules).filter((rule): rule is CSSStyleRule =>
    rule instanceof CSSStyleRule && rule.style.getPropertyValue('color') !== '')
  const box = (content: string) => Object.assign(document.createElement('div'), { innerHTML: content })

  // A rule that gives an element an ink beats the one it would inherit, so a
  // dark box with light text would show its bold words dark.
  it('leave text in a box of the page the ink of that box', () => {
    const page = box(`<h2>제목</h2><h6>작은 제목</h6><p><strong>총액</strong><b>합계</b><small>단위</small></p>
      <ul><li>항목</li></ul><blockquote>인용</blockquote><details><summary>더 보기</summary></details>
      <table><thead><tr><th>품목</th></tr></thead><tbody><tr><th>원두</th><td>20</td></tr></tbody></table>
      <figure><figcaption>설명</figcaption></figure>`)
    const own = inks.filter(rule => rule.style.getPropertyValue('color').startsWith('var(--fg-')
      && rule.style.getPropertyValue('background') === '')
    const recoloured = Array.from(page.querySelectorAll('*')).filter(element =>
      own.some(rule => element.matches(rule.selectorText.replace(/::[\w-]+$/, ''))))
    expect(recoloured.map(element => element.localName)).toEqual([])
  })

  // Every selector of the sheet has no specificity, so the last one that
  // matches decides.
  it.each([
    '<table><thead><tr><th>단가 <small>원</small></th></tr></thead></table>',
    '<h6>작은 제목 <small>더 작게</small></h6>',
    '<figure><figcaption>설명 <small>출처</small></figcaption></figure>',
    '<blockquote>인용 <small>이름</small></blockquote>',
  ])('make quieter text quieter only once in %s', content => {
    const innermost = box(content).querySelector('small')
    let quieter = 0
    for (let element: Element | null = innermost; element; element = element.parentElement) {
      const ink = inks.filter(rule => element?.matches(rule.selectorText.replace(/::[\w-]+$/, ''))).at(-1)
      if (ink?.style.getPropertyValue('color').startsWith('color-mix(')) quieter += 1
    }
    expect(quieter).toBe(1)
  })
})

describe('HTML artifact surfaces', () => {
  const surfaces = {
    '--cta-bg': '#112233', '--cta-fg': '#fff', '--cta-bg-hover': '#123456', '--focus': '#13579b',
    '--look-shadow': '0 1px 0 #aaa', '--look-panel': 'linear-gradient(#fff, #ccc)',
  }
  const custom = '<style>body { background: var(--cta-bg, #eee); color: var(--focus, #123) }</style>'
  const page = (attrs: string) => `<html ${attrs}><head>${custom}</head><body>
    <article class="masc-card"><details><summary class="masc-action">기록</summary></details></article>
  </body></html>`

  // jsdom does not resolve var() inside a layer. Inspect the parsed declarations
  // and match the actual screen selectors against the prepared document.
  function styles(html: string) {
    const doc = new DOMParser().parseFromString(html, 'text/html')
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(doc.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? '')
    const layer = Array.from(sheet.cssRules).find(rule => rule instanceof CSSLayerBlockRule)
    if (!layer) throw new Error('Missing foundation layer')
    const rules = Array.from(layer.cssRules)
    const root = rules.find(rule => rule instanceof CSSStyleRule && rule.selectorText === ':root')
    if (!(root instanceof CSSStyleRule)) throw new Error('Missing foundation root')
    const screen = rules.flatMap(rule => rule instanceof CSSMediaRule ? Array.from(rule.cssRules) : [])
    const applies = (selector: string, property: string) => {
      const target = doc.querySelector(selector)
      if (!target) throw new Error('Missing ' + selector)
      return screen.some(rule => rule instanceof CSSStyleRule &&
        rule.style.getPropertyValue(property) !== '' && target.matches(rule.selectorText))
    }
    return { tokens: root.style, applies }
  }

  it.each(['on', 'theme'])('adds dashboard surfaces when %s explicitly requests them', mode => {
    const root = document.documentElement
    for (const [key, value] of Object.entries(surfaces)) root.style.setProperty(key, value)
    root.style.setProperty('--look-panorama', 'url(/dashboard/custom.svg)')
    const prepared = prepareArtifactHtmlPreviewWithMeta(page(`data-masc-foundation="${mode}" data-masc-surfaces`))
    const { tokens, applies } = styles(prepared.html)
    expect(prepared.colorPreserving).toBe(false)
    // Parse both sides as stylesheets. The CSSOM can omit whitespace
    // between a length and the hash token in a shadow.
    const reference = new CSSStyleSheet()
    reference.replaceSync(`:root { ${root.style.cssText} }`)
    const expected = reference.cssRules[0]
    if (!(expected instanceof CSSStyleRule)) throw new Error('Missing input rule')
    for (const key of Object.keys(surfaces)) {
      const value = expected.style.getPropertyValue(key).trim()
      expect(value).not.toBe('')
      expect(tokens.getPropertyValue(key).trim()).toBe(value)
    }
    expect(applies('.masc-action', 'display')).toBe(true)
    expect(applies('.masc-card', 'box-shadow')).toBe(true)
    expect(prepared.html).not.toContain('custom.svg')
  })

  it.each(['', 'data-masc-foundation="on"', 'data-masc-foundation="theme"', 'data-masc-surfaces',
    'data-masc-foundation="other" data-masc-surfaces'])('leaves author fallbacks available with <%s>', attrs => {
    const html = prepareArtifactHtmlPreview(page(attrs), { colorScheme: 'dark', tokens: surfaces })
    const { tokens, applies } = styles(html)
    for (const key of Object.keys(surfaces)) expect(tokens.getPropertyValue(key)).toBe('')
    expect(applies('.masc-action', 'display')).toBe(false)
    expect(applies('.masc-card', 'box-shadow')).toBe(false)
  })

  it('keeps author colours when only the optional names occur and honours off', () => {
    const prepared = prepareArtifactHtmlPreviewWithMeta(custom + '<p>문서</p>', { colorScheme: 'dark', tokens: surfaces })
    expect(prepared.colorPreserving).toBe(true)
    const { tokens } = styles(prepared.html)
    expect(tokens.getPropertyValue('--focus')).toBe('')
    expect(tokens.getPropertyValue('--cta-bg')).toBe('')
    const off = page('data-masc-foundation="off" data-masc-surfaces')
    expect(prepareArtifactHtmlPreview(off)).toBe(off)
  })

  it('leaves missing or unsafe surfaces to the component defaults', () => {
    const raw = page('data-masc-foundation="ON" data-masc-surfaces')
    for (const value of ['url(/external.svg)', 'image-set("/external.png" 1x)']) {
      document.documentElement.style.setProperty('--look-panel', value)
      expect(readArtifactFoundationTheme().tokens['--look-panel']).toBeUndefined()
      const html = prepareArtifactHtmlPreview(raw, { colorScheme: 'light', tokens: { '--look-panel': value } })
      const { tokens, applies } = styles(html)
      expect(tokens.getPropertyValue('--look-panel')).toBe('')
      expect(tokens.getPropertyValue('--cta-bg')).toBe('')
      expect(applies('.masc-action', 'display')).toBe(true)
    }
  })
})

describe('the steps of a lesson', () => {
  // Pages set the padding of a list and its numbers. A number the sheet draws
  // beside the words does not follow them, and lands on the words.
  it('are numbered by the list, not by something drawn beside it', () => {
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(KIND_CSS)
    const steps = document.createElement('ol')
    steps.className = 'masc-steps'
    steps.innerHTML = '<li>쌀을 넣는다</li><li>예약을 누른다</li>'
    const matching = (element: Element) => Array.from(sheet.cssRules).filter((rule): rule is CSSStyleRule =>
      rule instanceof CSSStyleRule && element.matches(rule.selectorText.replace(/::[\w-]+$/, '')))
    expect(matching(steps).map(rule => rule.style.getPropertyValue('list-style'))).not.toContain('none')
    for (const step of steps.children) {
      const rules = matching(step)
      expect(rules.length).toBeGreaterThan(0)
      expect(rules.filter(rule => rule.style.getPropertyValue('content') !== '').map(rule => rule.selectorText)).toEqual([])
    }
  })
})

describe('a sheet', () => {
  const ROW = '<tr><td>1</td></tr>'
  const heightsOn = (medium: 'screen' | 'print', groups: readonly number[]) => {
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(KIND_CSS)
    const frame = document.createElement('div')
    frame.className = 'masc-sheet'
    frame.innerHTML = `<table>${groups.map(rows => `<tbody>${ROW.repeat(rows)}</tbody>`).join('')}<tfoot>${ROW}</tfoot></table>`
    return Array.from(sheet.cssRules)
      .flatMap(rule => rule instanceof CSSMediaRule && rule.media.mediaText === medium ? Array.from(rule.cssRules) : [rule])
      .flatMap(rule => rule instanceof CSSStyleRule && frame.matches(rule.selectorText) ? [rule.style.getPropertyValue('max-height')] : [])
      .filter(height => height !== '')
  }

  // The total stays at the bottom of a frame that scrolls. Around a short table it
  // covers the last row, and nothing tells the reader that there is one more.
  it('scrolls in a frame only when its rows do not fit a screen', () => {
    expect(heightsOn('screen', [14])).toEqual([])
    expect(heightsOn('screen', [60])).toHaveLength(1)
    expect(heightsOn('screen', [15, 15, 15, 15])).toHaveLength(1)
  })

  // Paper does not scroll: rows past the frame would print over the words below it.
  it('has no height on paper', () => {
    expect(heightsOn('print', [60])).toEqual(['none'])
  })
})

describe('readArtifactFoundationTheme', () => {
  it('keeps the preset brightness when a preview only receives the preset', () => {
    const target = document.documentElement
    target.dataset.themePreset = 'ink'
    expect(readArtifactFoundationTheme(target).colorScheme).toBe('light')
    target.dataset.themePreset = 'cult'
    expect(readArtifactFoundationTheme(target).colorScheme).toBe('dark')
  })

  it('defaults to dark OKLCH tokens with zero network URLs and switches cleanly to light / paper-sepia', () => {
    const dark = readArtifactFoundationTheme(document.documentElement)
    expect(dark.colorScheme).toBe('dark')
    expect(dark.tokens['--bg-0']).toBe('oklch(0.180 0.020 253)')
    expect(dark.tokens['--fg-1']).toBe('oklch(0.955 0.010 248)')
    expect(dark.tokens['--stalled-soft']).toContain('var(--stalled)')
    expect(dark.tokens['--stalled-border']).toContain('var(--stalled)')
    expect(dark.tokens['--font-sans']).toContain('Pretendard')
    expect(dark.tokens['--font-mono']).toContain('JetBrains Mono')

    document.documentElement.setAttribute('data-theme', 'light')
    const light = readArtifactFoundationTheme(document.documentElement)
    expect(light.colorScheme).toBe('light')
    expect(light.tokens['--bg-0']).toBe('oklch(0.968 0.007 75)')
    expect(light.tokens['--fg-1']).toBe('oklch(0.200 0.010 70)')

    document.documentElement.removeAttribute('data-theme')
    document.documentElement.setAttribute('data-theme-preset', 'paper-sepia')
    const sepia = readArtifactFoundationTheme(document.documentElement)
    expect(sepia.colorScheme).toBe('light')
  })

  it('respects --ui-font-family / --code-font-family and rejects obfuscated CSS token payloads', () => {
    const root = document.createElement('div')
    root.style.setProperty('--bg-0', 'oklch(0.2 0.02 250); } body { color: red </style>')
    root.style.setProperty('--fg-1', 'url(https://evil.example/a.png)')
    root.style.setProperty('--fg-2', 'u/*x*/rl(https://evil.example/comment.png)')
    root.style.setProperty('--fg-3', 'u;rl(https://evil.example/semi.png)')
    root.style.setProperty('--fg-4', '\\75 rl(https://evil.example/escape.png)')
    root.style.setProperty('--ui-font-family', 'Georgia, serif')
    root.style.setProperty('--code-font-family', 'var(--font-sans)')
    document.body.appendChild(root)

    try {
      const theme = readArtifactFoundationTheme(root)
      expect(theme.tokens['--bg-0']).not.toContain(';')
      expect(theme.tokens['--bg-0']).not.toContain('{')
      expect(theme.tokens['--bg-0']).not.toContain('}')
      expect(theme.tokens['--bg-0']).not.toContain('</style')
      // Direct and obfuscated url(...) / backslash-escape values rejected back to canonical defaults
      expect(theme.tokens['--fg-1']).toBe('oklch(0.955 0.010 248)')
      expect(theme.tokens['--fg-2']).toBe('oklch(0.830 0.018 248)')
      expect(theme.tokens['--fg-3']).toBe('oklch(0.710 0.022 248)')
      expect(theme.tokens['--fg-4']).toBe('oklch(0.540 0.020 248)')
      expect(theme.tokens['--font-sans']).toBe('Georgia, serif')
      expect(theme.tokens['--font-mono']).toContain('Pretendard')
    } finally {
      root.remove()
    }
  })
})

describe('prepareArtifactHtmlPreview foundation injection', () => {
  it('always emits <!DOCTYPE html>\\n, injects @layer masc-foundation first in <head>, and keeps author <style> after it', () => {
    const raw = '<html><head><style>body { background: #fff; color: #111; }</style></head><body><h1>Report</h1></body></html>'
    const out = prepareArtifactHtmlPreview(raw)

    expect(out.startsWith('<!DOCTYPE html>\n')).toBe(true)
    expect(out).not.toMatch(/url\s*\(/i)

    const parsed = new DOMParser().parseFromString(out, 'text/html')
    const styles = Array.from(parsed.head.querySelectorAll('style'))
    expect(styles.length).toBe(2)
    expect(styles[0]!.getAttribute('data-masc-artifact-foundation')).toBe('v1')
    expect(styles[0]!.textContent?.startsWith('@layer masc-fallback, masc-foundation;\n')).toBe(true)
    expect(styles[0]!.textContent).toContain('@layer masc-foundation')
    expect(styles[0]!.textContent).toContain('--stalled-soft:')
    expect(styles[0]!.textContent).toContain('--stalled-border:')
    expect(styles[0]!.textContent).toContain('.masc-doc')
    expect(styles[0]!.textContent).toContain('.masc-kpi')
    expect(styles[0]!.textContent).toContain('.masc-timeline')
    expect(styles[1]!.textContent).toContain('background: #fff')
  })

  it('uses light default tokens when a partial light theme is provided', () => {
    const out = prepareArtifactHtmlPreview('<p>Light</p>', { colorScheme: 'light', tokens: {} })
    expect(out).toContain('color-scheme: light;')
    expect(out).toContain('--bg-0: oklch(0.968 0.007 75);')
    expect(out).toContain('--fg-1: oklch(0.200 0.010 70);')
  })

  it('works on bare HTML fragments and is idempotent across repeated invocations', () => {
    const fragment = '<main class="masc-doc"><section class="masc-hero"><h1>Hello</h1></section></main>'
    const once = prepareArtifactHtmlPreview(fragment)
    const twice = prepareArtifactHtmlPreview(once)

    expect(once.startsWith('<!DOCTYPE html>\n')).toBe(true)
    expect(twice).toBe(once)

    const parsed = new DOMParser().parseFromString(twice, 'text/html')
    expect(parsed.querySelectorAll('style[data-masc-artifact-foundation]').length).toBe(1)
  })

  it('returns raw HTML unchanged when data-masc-foundation="off" is set on <html>', () => {
    const raw = '<!DOCTYPE html><html data-masc-foundation="off"><body><p>Custom</p></body></html>'
    expect(prepareArtifactHtmlPreview(raw)).toBe(raw)
  })

  it('preserves author color schemes on partially color-styled non-MASC documents without injecting dark bare-element colors', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    expect(darkTheme.colorScheme).toBe('dark')

    const partialCases = [
      '<style>body { background: #fff }</style><p>Hello</p>',
      '<style>.card { background: #fff }</style><div class="card"><p>Hello</p></div>',
      '<style>body { color: #333 }</style><p>Hello</p>',
      '<div style="background:#fff">Inline</div>',
      '<style>:root { --bg-card: #fff } .card { background: var(--bg-card) }</style><div class="card"><p>Hello</p></div>',
      '<style>:root { --bg-color: #fff; --line-height: 1.5 } body { background: var(--bg-color); line-height: var(--line-height); }</style><p>Hello</p>',
      '<style>:root { --bg-1: #fff } .card { background: var(--bg-1) }</style><div class="card"><p>Hello</p></div>',
    ]

    for (const raw of partialCases) {
      const out = prepareArtifactHtmlPreview(raw, darkTheme)
      const parsed = new DOMParser().parseFromString(out, 'text/html')
      const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''

      expect(foundationCss, raw).not.toContain('color-scheme:')
      expect(foundationCss, raw).not.toMatch(
        /:where\([^)]*\)\s*\{[^}]*\b(?:background|color|border-color|color-scheme)\s*:/i,
      )
      // Still bridges light defaults for any synthesized chart SVG and preserves font family
      expect(foundationCss, raw).toContain('--fg-1: oklch(0.200 0.010 70);')
      expect(foundationCss, raw).toContain('font-family: var(--font-sans);')
      // Idempotent in color-preserving mode
      expect(prepareArtifactHtmlPreview(out, darkTheme), raw).toBe(out)
    }
  })

  it('keeps custom-styled documents with data-masc-chart in color-preserving mode across repeated passes', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const raw = `<!DOCTYPE html><html><head><style>body{background:#fff}</style></head><body>
      <figure data-masc-chart="bar">
        <figcaption>지표</figcaption>
        <table>
          <tr><th>항목</th><th>값</th></tr>
          <tr><td>Alpha</td><td>10</td></tr>
          <tr><td>Beta</td><td>20</td></tr>
        </table>
      </figure>
    </body></html>`

    const once = prepareArtifactHtmlPreview(raw, darkTheme)
    const twice = prepareArtifactHtmlPreview(once, darkTheme)
    expect(twice).toBe(once)

    const parsed = new DOMParser().parseFromString(twice, 'text/html')
    const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''
    expect(foundationCss).not.toContain('color-scheme:')
    expect(foundationCss).not.toMatch(
      /:where\([^)]*\)\s*\{[^}]*\b(?:background|color|border-color|color-scheme)\s*:/i,
    )
    expect(parsed.querySelectorAll('svg[data-masc-chart-preview="bar"]').length).toBe(1)
  })

  it('applies full MASC theme for unstyled HTML, layout-only inline styles, and explicit MASC opt-ins', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const fullThemeCases = [
      '<article><h1>Report</h1><p>Plain text</p></article>',
      '<div style="display:flex; gap:8px"><p>Plain</p></div>',
      '<style>.card { background: var(--bg-1); color: var(--fg-1); }</style><div class="card"><p>Undeclared MASC tokens</p></div>',
      '<main class="masc-doc"><style>.x { background: var(--bg-1); }</style><p>MASC</p></main>',
      '<html data-masc-foundation="on"><head><style>.card { background: #fff; color: #111; }</style></head><body><div class="card"><p>Hi</p></div></body></html>',
      '<svg viewBox="0 0 10 10"><rect fill="currentColor" width="10" height="10"/></svg>',
    ]

    for (const raw of fullThemeCases) {
      const out = prepareArtifactHtmlPreview(raw, darkTheme)
      const parsed = new DOMParser().parseFromString(out, 'text/html')
      const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''

      expect(foundationCss, raw).toContain('color-scheme: dark;')
      expect(foundationCss, raw).toContain('background: var(--bg-0);')
      // Bare p, ul/ol, th/td inherit color instead of overriding ancestor foregrounds
      expect(foundationCss, raw).not.toMatch(/:where\(p\)\s*\{[^}]*\bcolor\s*:/i)
      expect(foundationCss, raw).not.toMatch(/:where\(ul,\s*ol\)\s*\{[^}]*\bcolor\s*:/i)
      expect(foundationCss, raw).not.toMatch(/:where\(th,\s*td\)\s*\{[^}]*\bcolor\s*:/i)
      expect(prepareArtifactHtmlPreview(out, darkTheme), raw).toBe(out)
    }
  })

  it('pairs surface and foreground on .masc-chart-wrap and .masc-chart-data for custom dark backgrounds in color-preserving mode', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const raw = `<!DOCTYPE html><html><head><style>body { background: #0b0f14; color: #e6e6e6; }</style></head><body>
      <figure data-masc-chart="bar">
        <figcaption>지연</figcaption>
        <table>
          <tr><th>항목</th><th>ms</th></tr>
          <tr><td>Gateway</td><td>18</td></tr>
          <tr><td>Worker</td><td>42</td></tr>
        </table>
      </figure>
    </body></html>`

    const once = prepareArtifactHtmlPreview(raw, darkTheme)
    const twice = prepareArtifactHtmlPreview(once, darkTheme)
    expect(twice).toBe(once)

    const parsed = new DOMParser().parseFromString(twice, 'text/html')
    const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''
    expect(foundationCss).not.toContain('color-scheme:')
    expect(foundationCss).toMatch(/\.masc-chart-wrap\s*\{[^}]*background:\s*var\(--bg-1\);[^}]*color:\s*var\(--fg-1\);/s)
    expect(foundationCss).toMatch(/\.masc-chart-data\s*\{[^}]*background:\s*var\(--bg-1\);[^}]*color:\s*var\(--fg-1\);/s)
    expect(foundationCss).toMatch(/\.masc-chart-data\s+td\s*\{[^}]*background:\s*var\(--bg-1\);[^}]*color:\s*var\(--fg-1\);/s)
    expect(parsed.querySelectorAll('svg[data-masc-chart-preview="bar"]').length).toBe(1)
  })

  it('keeps inline SVG with hardcoded fill/stroke attributes without CSS or opt-in in color-preserving mode', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const raw = '<svg viewBox="0 0 10 10"><rect fill="#333" width="10" height="10"/></svg>'
    const onceMeta = prepareArtifactHtmlPreviewWithMeta(raw, darkTheme)
    const once = onceMeta.html
    const twice = prepareArtifactHtmlPreview(once, darkTheme)
    expect(twice).toBe(once)
    expect(onceMeta.colorPreserving).toBe(true)

    const parsed = new DOMParser().parseFromString(once, 'text/html')
    const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''
    expect(foundationCss).not.toContain('color-scheme:')
    expect(foundationCss).not.toMatch(
      /:where\([^)]*\)\s*\{[^}]*\b(?:background|color|border-color|color-scheme)\s*:/i,
    )
  })

  it('treats inherit/currentColor/transparent-only CSS as theme-eligible while keeping concrete author palettes color-preserving', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const neutralRaw = `<!DOCTYPE html><html><head><style>
      body { color: inherit; background: inherit; }
      .box { border: 1px solid currentColor; background-color: transparent; }
    </style></head><body><div class="box"><p>Neutral</p></div></body></html>`
    const outMeta = prepareArtifactHtmlPreviewWithMeta(neutralRaw, darkTheme)
    const out = outMeta.html
    expect(outMeta.colorPreserving).toBe(false)
    expect(out).toContain('color-scheme: dark;')
    expect(prepareArtifactHtmlPreview(out, darkTheme)).toBe(out)

    const concreteCases = [
      '<style>body { color: teal }</style><p>Named</p>',
      '<style>body { background-color: rgb(255, 255, 255) }</style><p>RGB</p>',
      '<style>body { background: oklch(0.98 0.01 80) }</style><p>OKLCH</p>',
      '<style>body { color: inherit; background: #fff }</style><p>Mixed</p>',
    ]
    for (const raw of concreteCases) {
      const preserved = prepareArtifactHtmlPreviewWithMeta(raw, darkTheme)
      expect(preserved.colorPreserving, raw).toBe(true)
    }
  })

  it('emits presentation-attribute-safe SVG defaults for Rocq-style and fill="none" diagrams without overriding explicit fills', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const lightTheme = { ...darkTheme, colorScheme: 'light' as const, tokens: {} }
    const rocqRaw = `<!DOCTYPE html><html><body>
      <svg viewBox="0 0 320 120">
        <circle cx="80" cy="60" r="40" fill="none" stroke="currentColor" stroke-width="2"/>
        <text x="80" y="64" text-anchor="middle">leR: 왼쪽에서 오른쪽으로 이어져요</text>
      </svg>
      <figure data-masc-chart="bar">
        <figcaption>분포</figcaption>
        <table>
          <tr><th>항목</th><th>값</th></tr>
          <tr><td>짝</td><td>3</td></tr>
          <tr><td>홀</td><td>2</td></tr>
        </table>
      </figure>
    </body></html>`

    for (const theme of [darkTheme, lightTheme]) {
      const outMeta = prepareArtifactHtmlPreviewWithMeta(rocqRaw, theme)
      const out = outMeta.html
      const parsed = new DOMParser().parseFromString(out, 'text/html')
      const foundationCss = parsed.head.querySelector('style[data-masc-artifact-foundation]')?.textContent ?? ''

      expect(outMeta.colorPreserving).toBe(false)
      expect(foundationCss).not.toMatch(/:where\(svg\s+text\)\s*\{/)
      expect(foundationCss).toContain(':where(svg:not([fill]))')
      expect(foundationCss).toContain('fill: currentColor;')
      expect(
        foundationCss,
      ).toContain(':where(svg[fill="none" i] :is(text, tspan):not([fill]):not([fill]:not([fill="none" i]) *))')

      const chartTick = Array.from(parsed.querySelectorAll('svg[data-masc-chart-preview="bar"] text'))
        .find((el) => el.getAttribute('fill') === 'var(--fg-3)')
      expect(chartTick).not.toBeUndefined()
      expect(prepareArtifactHtmlPreview(out, theme)).toBe(out)
    }

    const fillNoneRaw = `<!DOCTYPE html><html><body>
      <svg fill="none" stroke="currentColor" viewBox="0 0 200 80">
        <text x="10" y="24" stroke="none">Label</text>
        <g fill="var(--brass-1)"><text x="10" y="54">Accent</text></g>
      </svg>
    </body></html>`
    const fillNoneMeta = prepareArtifactHtmlPreviewWithMeta(fillNoneRaw, darkTheme)
    const fillNoneDoc = new DOMParser().parseFromString(fillNoneMeta.html, 'text/html')
    const plainText = fillNoneDoc.querySelector('svg > text')!
    const accentText = fillNoneDoc.querySelector('svg > g > text')!
    expect(plainText.getAttribute('fill')).toBeNull()
    expect(accentText.getAttribute('fill')).toBeNull()
    expect(accentText.parentElement?.getAttribute('fill')).toBe('var(--brass-1)')
    expect(fillNoneMeta.colorPreserving).toBe(false)
  })

  it('rescues hardcoded near-black SVG text in dark theme, preserves light backdrops, and stays idempotent', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const lightTheme = { ...darkTheme, colorScheme: 'light' as const, tokens: {} }
    const raw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg id="bare" viewBox="0 0 200 80">
        <text id="hex" x="10" y="20" fill="#111827">Hex</text>
        <text id="named" x="10" y="40" fill="black">Named</text>
        <text id="rgb" x="10" y="60" fill="rgb(15, 23, 42)"><tspan id="sp" fill="#333333">RGB</tspan></text>
      </svg>
      <svg id="light-rect" viewBox="0 0 200 100">
        <rect x="0" y="0" width="200" height="100" fill="#ffffff"/>
        <text id="on-white" x="10" y="50" fill="#111827">Keep dark</text>
      </svg>
      <div style="background: #f8fafc">
        <svg id="light-ancestor" viewBox="0 0 100 60">
          <text id="on-ancestor" x="10" y="30" fill="#222">Keep ancestor</text>
        </svg>
      </div>
    </body></html>`

    const darkOnce = prepareArtifactHtmlPreview(raw, darkTheme)
    const darkTwice = prepareArtifactHtmlPreview(darkOnce, darkTheme)
    expect(darkTwice).toBe(darkOnce)

    const darkDoc = new DOMParser().parseFromString(darkOnce, 'text/html')
    expect(darkDoc.querySelector('#hex')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(darkDoc.querySelector('#named')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(darkDoc.querySelector('#rgb')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(darkDoc.querySelector('#sp')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(darkDoc.querySelector('#on-white')?.getAttribute('fill')).toBe('#111827')
    expect(darkDoc.querySelector('#on-ancestor')?.getAttribute('fill')).toBe('#222')

    const lightOut = prepareArtifactHtmlPreview(raw, lightTheme)
    const lightDoc = new DOMParser().parseFromString(lightOut, 'text/html')
    expect(lightDoc.querySelector('#hex')?.getAttribute('fill')).toBe('#111827')
    expect(lightDoc.querySelector('#named')?.getAttribute('fill')).toBe('black')
    expect(lightDoc.querySelector('#rgb')?.getAttribute('fill')).toBe('rgb(15, 23, 42)')
  })

  it('preserves dark text inside a small light flowchart rect while rescuing dark text on the dark canvas', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const raw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg viewBox="0 0 300 100">
        <rect x="10" y="20" width="120" height="60" fill="#ffffff"/>
        <text id="in-box" x="20" y="55" fill="#111827">Label</text>
        <text id="on-dark" x="180" y="55" fill="#111827">Canvas Label</text>
      </svg>
    </body></html>`

    const once = prepareArtifactHtmlPreview(raw, darkTheme)
    const twice = prepareArtifactHtmlPreview(once, darkTheme)
    expect(twice).toBe(once)

    const doc = new DOMParser().parseFromString(once, 'text/html')
    expect(doc.querySelector('#in-box')?.getAttribute('fill')).toBe('#111827')
    expect(doc.querySelector('#on-dark')?.getAttribute('fill')).toBe('var(--fg-1)')
  })

  it('handles transformed SVG light shapes, painter order, child tspans, and conservative bailout', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)
    const shapesRaw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg viewBox="0 0 360 200">
        <text id="before-rect" x="25" y="45" fill="#111827">Before</text>
        <g transform="translate(40, 20)">
          <circle cx="30" cy="30" r="24" fill="#ffffff"/>
          <ellipse cx="130" cy="30" rx="28" ry="18" fill="#f8fafc"/>
          <polygon points="190,10 250,10 250,50 190,50" fill="white"/>
          <path d="M 10 90 h 60 v 40 h -60 Z" fill="#fefefe"/>
          <text id="in-circle" x="18" y="34" fill="#18181b">C</text>
          <text id="in-ellipse" x="118" y="34" fill="#27272a">E</text>
          <text id="in-poly" x="200" y="34" fill="darkslategray">P</text>
          <text id="in-path" x="20" y="114" style="font-size: 12px; fill: #111827">D</text>
          <text id="out-group" x="275" y="114" style="font-size: 12px; fill: #111827">Out</text>
          <text id="moved-tspan-parent" x="275" y="34" fill="#111827"><tspan x="18" y="114">Moved</tspan></text>
          <text id="blue-keep" x="275" y="140" fill="#2563eb">Blue</text>
          <text id="red-keep" x="275" y="160" fill="#dc2626">Red</text>
        </g>
      </svg>
    </body></html>`

    const shapesOnce = prepareArtifactHtmlPreview(shapesRaw, darkTheme)
    const shapesTwice = prepareArtifactHtmlPreview(shapesOnce, darkTheme)
    expect(shapesTwice).toBe(shapesOnce)
    const shapesDoc = new DOMParser().parseFromString(shapesOnce, 'text/html')
    expect(shapesDoc.querySelector('#before-rect')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(shapesDoc.querySelector('#in-circle')?.getAttribute('fill')).toBe('#18181b')
    expect(shapesDoc.querySelector('#in-ellipse')?.getAttribute('fill')).toBe('#27272a')
    expect(shapesDoc.querySelector('#in-poly')?.getAttribute('fill')).toBe('darkslategray')
    expect(shapesDoc.querySelector('#in-path')?.getAttribute('style')).toContain('fill: #111827')
    expect(shapesDoc.querySelector('#out-group')?.getAttribute('style')).toBe('font-size: 12px; fill: var(--fg-1)')
    expect(shapesDoc.querySelector('#moved-tspan-parent')?.getAttribute('fill')).toBe('#111827')
    expect(shapesDoc.querySelector('#blue-keep')?.getAttribute('fill')).toBe('#2563eb')
    expect(shapesDoc.querySelector('#red-keep')?.getAttribute('fill')).toBe('#dc2626')

    const generalizedRaw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg viewBox="0 0 240 120">
        <text id="zinc9" x="10" y="20" fill="#18181b">Zinc 900</text>
        <text id="zinc8" x="10" y="40" fill="#27272a">Zinc 800</text>
        <text id="slate" x="10" y="60" fill="darkslategray">Slate</text>
        <text id="inline-both" x="10" y="80" fill="#111827" style="font-size: 12px; fill: #111827">Both</text>
        <text id="sat-blue" x="10" y="100" fill="#2563eb">Blue</text>
        <text id="sat-red" x="100" y="100" fill="#dc2626">Red</text>
      </svg>
    </body></html>`
    const genDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(generalizedRaw, darkTheme), 'text/html')
    expect(genDoc.querySelector('#zinc9')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(genDoc.querySelector('#zinc8')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(genDoc.querySelector('#slate')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(genDoc.querySelector('#inline-both')?.getAttribute('style')).toBe('font-size: 12px; fill: var(--fg-1)')
    expect(genDoc.querySelector('#inline-both')?.getAttribute('fill')).toBe('var(--fg-1)')
    expect(genDoc.querySelector('#sat-blue')?.getAttribute('fill')).toBe('#2563eb')
    expect(genDoc.querySelector('#sat-red')?.getAttribute('fill')).toBe('#dc2626')

    const useBailoutRaw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg viewBox="0 0 200 100">
        <use href="#card" fill="#ffffff"/>
        <text id="after-use" x="20" y="40" fill="#111827">After Use</text>
      </svg>
    </body></html>`
    const useDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(useBailoutRaw, darkTheme), 'text/html')
    expect(useDoc.querySelector('#after-use')?.getAttribute('fill')).toBe('#111827')

    const skewBailoutRaw = `<!DOCTYPE html><html data-masc-foundation="on"><body>
      <svg viewBox="0 0 200 100">
        <g transform="skewX(15)"><rect x="0" y="0" width="40" height="40" fill="#ffffff"/></g>
        <text id="after-skew" x="150" y="40" fill="#111827">After Skew</text>
      </svg>
    </body></html>`
    const skewDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(skewBailoutRaw, darkTheme), 'text/html')
    expect(skewDoc.querySelector('#after-skew')?.getAttribute('fill')).toBe('#111827')
  })

  it('detects inline style fill/stroke in SVG color-preserving mode and reports metadata in one pass', () => {
    const darkTheme = readArtifactFoundationTheme(document.documentElement)

    const inlineSvgRes = prepareArtifactHtmlPreviewWithMeta(
      '<svg viewBox="0 0 10 10"><rect style="fill: #333" width="10" height="10"/></svg>',
      darkTheme,
    )
    expect(inlineSvgRes.colorPreserving).toBe(true)

    const concreteRes = prepareArtifactHtmlPreviewWithMeta(
      '<style>body { background: #fff; color: #111; }</style><p>Custom</p>',
      darkTheme,
    )
    expect(concreteRes.colorPreserving).toBe(true)
    expect(concreteRes.html).toBe(prepareArtifactHtmlPreview(
      '<style>body { background: #fff; color: #111; }</style><p>Custom</p>',
      darkTheme,
    ))

    const themeEligibleRes = prepareArtifactHtmlPreviewWithMeta(
      '<article><h1>Plain</h1><p>Text</p></article>',
      darkTheme,
    )
    expect(themeEligibleRes.colorPreserving).toBe(false)

    const optOutRaw = '<!DOCTYPE html><html data-masc-foundation="off"><body><p>Off</p></body></html>'
    const optOutRes = prepareArtifactHtmlPreviewWithMeta(optOutRaw, darkTheme)
    expect(optOutRes.colorPreserving).toBe(false)
    expect(optOutRes.html).toBe(optOutRaw)
  })
})

describe('parseMascChartTable & zero-JS SVG chart synthesis', () => {
  describe('the drawing for a narrow column', () => {
    const chart = (kind: string, categories: readonly string[], series: readonly string[]) => {
      const head = `<tr><th>항목</th>${series.map((name) => `<th>${name}</th>`).join('')}</tr>`
      const rows = categories.map(
        (name, row) => `<tr><td>${name}</td>${series.map((_, col) => `<td>${7 + row * 13 + col * 5}</td>`).join('')}</tr>`,
      )
      const page = `<html data-masc-foundation="on"><body><figure data-masc-chart="${kind}"><figcaption>건수</figcaption><table>${head}${rows.join('')}</table></figure></body></html>`
      const doc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(page), 'text/html')
      return ['data-masc-chart-preview', 'data-masc-chart-narrow'].map((attribute) => {
        const drawings = doc.querySelectorAll(`.masc-chart-wrap > svg[${attribute}="${kind}"]`)
        expect(drawings, `${kind} ${attribute}`).toHaveLength(1)
        return drawings[0]!
      })
    }
    const drawingWidth = (svg: Element) => Number(svg.getAttribute('viewBox')!.split(' ')[2])
    const names = ['서울', '결제와 환불', '로그인이 안 됨', '그 밖의 여러 가지 문의', 'W48']
    const many = (count: number) => Array.from({ length: count }, (_, i) => names[i % names.length]!)

    it.each([
      ['column', ['성공', '실패']],
      ['stacked', ['성공', '실패']],
      ['bar', ['성공', '실패']],
      ['line', ['성공', '실패']],
      ['area', ['건수']],
      ['pie', ['건수']],
      ['heatmap', ['9시', '12시']],
    ])('gives a %s chart the values of the wide one in less room', (kind, series) => {
      const [wide, narrow] = chart(kind, names, series)
      const marks = (svg: Element) =>
        Array.from(svg.querySelectorAll('rect > title, path > title, circle > title'), (title) => title.textContent)
      expect(marks(narrow!)).toEqual(marks(wide!))
      expect(marks(narrow!).length).toBeGreaterThanOrEqual(names.length)
      expect(drawingWidth(narrow!)).toBeLessThan(drawingWidth(wide!))
    })

    // A category name is a <text> that carries its full name in a <title>.
    it.each(['column', 'line', 'area'].flatMap((kind) => [3, 5, 12, 14, 24].map((count) => [kind, count] as const)))(
      'keeps the names under a %s chart of %i inside it and apart',
      (kind, count) => {
        for (const svg of chart(kind, many(count), ['건수'])) {
          const spans = Array.from(svg.querySelectorAll('text > title'), (title) => {
            const text = title.parentElement!
            const lines = Array.from(text.childNodes).filter((node) => node !== title)
            const half = Math.max(...lines.map((line) => estimateTextWidthPx(line.textContent!, 11))) / 2
            const x = Number(text.getAttribute('x'))
            return [x - half, x + half] as const
          })
          expect(spans.length).toBeGreaterThan(1)
          expect(spans[0]![0]).toBeGreaterThanOrEqual(-0.1)
          expect(spans.at(-1)![1]).toBeLessThanOrEqual(drawingWidth(svg) + 0.1)
          for (let i = 1; i < spans.length; i += 1) {
            expect(spans[i]![0], `${drawingWidth(svg)}px, name ${i}`).toBeGreaterThanOrEqual(spans[i - 1]![1])
          }
        }
      },
    )
  })

  it('renders grouped column charts including negative values and wraps raw table in <details>', () => {
    const raw = `<!DOCTYPE html><html><body>
      <figure data-masc-chart="column">
        <figcaption>분기별 순이익</figcaption>
        <table>
          <tr><th>항목</th><th>2025</th><th>2026</th></tr>
          <tr><td>Q1</td><td>-12</td><td>18</td></tr>
          <tr><td>Q2</td><td>24</td><td>32</td></tr>
        </table>
      </figure>
    </body></html>`

    const out = prepareArtifactHtmlPreview(raw)
    const parsed = new DOMParser().parseFromString(out, 'text/html')
    const fig = parsed.querySelector('figure[data-masc-chart="column"]')!
    const svg = fig.querySelector('svg[data-masc-chart-preview="column"]')!
    expect(svg).not.toBeNull()
    expect(svg.getAttribute('role')).toBe('img')
    expect(svg.getAttribute('aria-label')).toBe('분기별 순이익')
    expect(svg.getAttribute('viewBox')).toMatch(/^0 0 640 \d+$/)
    // 2 categories * 2 series = 4 bars + 2 legend swatches = 6 rects
    expect(svg.querySelectorAll('rect').length).toBe(6)
    expect(svg.querySelectorAll('.masc-chart-legend').length).toBe(1)

    const details = fig.querySelector('details.masc-chart-data')
    expect(details).not.toBeNull()
    expect(details?.querySelector('summary')?.textContent).toBe('원본 데이터 표')
    expect(details?.querySelector('table')).not.toBeNull()

    // Idempotent on second pass
    const twice = prepareArtifactHtmlPreview(out)
    const parsedTwice = new DOMParser().parseFromString(twice, 'text/html')
    expect(parsedTwice.querySelectorAll('svg[data-masc-chart-preview]').length).toBe(1)
  })

  it('renders horizontal bar charts with category labels and negative support', () => {
    const raw = `<figure data-masc-chart="bar">
      <figcaption>지연 변화</figcaption>
      <table>
        <thead><tr><th>항목</th><th>ms</th></tr></thead>
        <tbody>
          <tr><td>Gateway</td><td>-15</td></tr>
          <tr><td>Worker</td><td>42</td></tr>
        </tbody>
      </table>
    </figure>`

    const out = prepareArtifactHtmlPreview(raw)
    const parsed = new DOMParser().parseFromString(out, 'text/html')
    const svg = parsed.querySelector('svg[data-masc-chart-preview="bar"]')!
    expect(svg).not.toBeNull()
    expect(svg.querySelectorAll('rect').length).toBe(2)
    expect(svg.textContent).toContain('Gateway')
    expect(svg.textContent).toContain('-15')
    expect(svg.textContent).toContain('42')
  })

  it('renders line charts splitting path segments cleanly across missing (null) cells', () => {
    const raw = `<figure data-masc-chart="line">
      <figcaption>응답 시간 추이</figcaption>
      <table>
        <tr><th>항목</th><th>p50</th></tr>
        <tr><td>월</td><td>10</td></tr>
        <tr><td>화</td><td>15</td></tr>
        <tr><td>수</td><td></td></tr>
        <tr><td>목</td><td>20</td></tr>
        <tr><td>금</td><td>25</td></tr>
      </table>
    </figure>`

    const out = prepareArtifactHtmlPreview(raw)
    const parsed = new DOMParser().parseFromString(out, 'text/html')
    const svg = parsed.querySelector('svg[data-masc-chart-preview="line"]')!
    expect(svg).not.toBeNull()
    // Two disjoint segments: (월-화) and (목-금)
    expect(svg.querySelectorAll('path').length).toBe(2)
    // Four non-null data points
    expect(svg.querySelectorAll('circle').length).toBe(4)
  })

  it('renders pie charts including the single 100% full-circle edge case and rejects invalid pie data', () => {
    const singleSlice = `<figure data-masc-chart="pie">
      <figcaption>단일 비중</figcaption>
      <table>
        <tr><th>항목</th><th>비중</th></tr>
        <tr><td>핵심</td><td>100</td></tr>
      </table>
    </figure>`
    const singleOut = prepareArtifactHtmlPreview(singleSlice)
    const singleDoc = new DOMParser().parseFromString(singleOut, 'text/html')
    const singleSvg = singleDoc.querySelector('svg[data-masc-chart-preview="pie"]')!
    expect(singleSvg).not.toBeNull()
    expect(singleSvg.querySelectorAll('circle').length).toBe(1)
    expect(singleSvg.textContent).toContain('100.0%')

    const multiSlice = `<figure data-masc-chart="pie">
      <figcaption>분포</figcaption>
      <table>
        <tr><th>항목</th><th>건수</th></tr>
        <tr><td>성공</td><td>75</td></tr>
        <tr><td>실패</td><td>25</td></tr>
      </table>
    </figure>`
    const multiOut = prepareArtifactHtmlPreview(multiSlice)
    const multiDoc = new DOMParser().parseFromString(multiOut, 'text/html')
    const multiSvg = multiDoc.querySelector('svg[data-masc-chart-preview="pie"]')!
    expect(multiSvg.querySelectorAll('path').length).toBe(2)
    expect(multiSvg.textContent).toContain('75.0%')
    expect(multiSvg.textContent).toContain('25.0%')

    // Reject negative values or multi-series for pie
    const negativePie = parseTable('<table><tr><th>항목</th><th>값</th></tr><tr><td>A</td><td>-5</td></tr></table>')
    expect(parseMascChartTable(negativePie, 'pie')).toBeNull()

    const multiSeriesPie = parseTable('<table><tr><th>항목</th><th>A</th><th>B</th></tr><tr><td>X</td><td>1</td><td>2</td></tr></table>')
    expect(parseMascChartTable(multiSeriesPie, 'pie')).toBeNull()
  })

  it('bypasses figures that already contain an author <svg>, leaves malformed/merged tables untouched, and escapes caption/labels safely', () => {
    const authorSvgRaw = `<figure data-masc-chart="column">
      <figcaption>Custom</figcaption>
      <svg data-author="1" viewBox="0 0 10 10"><rect width="10" height="10"/></svg>
      <table><tr><th>항목</th><th>값</th></tr><tr><td>A</td><td>1</td></tr></table>
    </figure>`
    const authorOut = prepareArtifactHtmlPreview(authorSvgRaw)
    const authorDoc = new DOMParser().parseFromString(authorOut, 'text/html')
    expect(authorDoc.querySelector('svg[data-masc-chart-preview]')).toBeNull()
    expect(authorDoc.querySelector('svg[data-author="1"]')).not.toBeNull()

    const mergedRaw = `<figure data-masc-chart="column">
      <figcaption>Merged</figcaption>
      <table><tr><th colspan="2">항목</th></tr><tr><td>A</td><td>1</td></tr></table>
    </figure>`
    const mergedOut = prepareArtifactHtmlPreview(mergedRaw)
    const mergedDoc = new DOMParser().parseFromString(mergedOut, 'text/html')
    expect(mergedDoc.querySelector('svg[data-masc-chart-preview]')).toBeNull()
    expect(mergedDoc.querySelector('details.masc-chart-data')).toBeNull()

    const xssCaptionRaw = `<figure data-masc-chart="column">
      <figcaption>&lt;img src=x onerror=alert(1)&gt; &amp; "Q1"</figcaption>
      <table><tr><th>항목</th><th>&lt;script&gt;</th></tr><tr><td>&lt;b&gt;A&lt;/b&gt;</td><td>10</td></tr></table>
    </figure>`
    const xssOut = prepareArtifactHtmlPreview(xssCaptionRaw)
    const xssDoc = new DOMParser().parseFromString(xssOut, 'text/html')
    const xssSvg = xssDoc.querySelector('svg[data-masc-chart-preview="column"]')!
    expect(xssSvg).not.toBeNull()
    expect(xssSvg.querySelector('img')).toBeNull()
    expect(xssSvg.querySelector('script')).toBeNull()
    expect(xssSvg.getAttribute('aria-label')).toContain('<img src=x onerror=alert(1)>')
  })

  it('formats small fractional and narrow large-offset axis ticks distinctly without -0 or label clipping', () => {
    const getTickTexts = (svg: SVGElement) =>
      Array.from(svg.querySelectorAll('text[text-anchor="end"]'))
        .filter((el) => el.getAttribute('fill') === 'var(--fg-3)')
        .map((el) => el.textContent ?? '')

    // 1. Small decimals 0.001..0.004
    const smallColRaw = `<figure data-masc-chart="column">
      <figcaption>오류율</figcaption>
      <table>
        <tr><th>항목</th><th>비율</th></tr>
        <tr><td>A</td><td>0.001</td></tr>
        <tr><td>B</td><td>0.002</td></tr>
        <tr><td>C</td><td>0.003</td></tr>
        <tr><td>D</td><td>0.004</td></tr>
      </table>
    </figure>`
    const smallColDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(smallColRaw), 'text/html')
    const smallTicks = getTickTexts(smallColDoc.querySelector('svg[data-masc-chart-preview="column"]')!)
    expect(smallTicks.length).toBeGreaterThanOrEqual(4)
    expect(new Set(smallTicks).size).toBe(smallTicks.length)
    expect(smallTicks).toEqual(expect.arrayContaining(['0.001', '0.002', '0.003', '0.004']))

    // 2. Narrow large-offset line chart 12000..12040
    const offsetLineRaw = `<figure data-masc-chart="line">
      <figcaption>요청 수</figcaption>
      <table>
        <tr><th>시점</th><th>건수</th></tr>
        <tr><td>T1</td><td>12000</td></tr>
        <tr><td>T2</td><td>12020</td></tr>
        <tr><td>T3</td><td>12040</td></tr>
      </table>
    </figure>`
    const offsetLineDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(offsetLineRaw), 'text/html')
    const offsetTicks = getTickTexts(offsetLineDoc.querySelector('svg[data-masc-chart-preview="line"]')!)
    expect(offsetTicks.length).toBeGreaterThanOrEqual(4)
    expect(new Set(offsetTicks).size).toBe(offsetTicks.length)

    // 3. Very narrow high-magnitude line chart 1000050..1000200 + expanded marginLeft
    const millionLineRaw = `<figure data-masc-chart="line">
      <figcaption>누적 토큰</figcaption>
      <table>
        <tr><th>시점</th><th>토큰</th></tr>
        <tr><td>T1</td><td>1000050</td></tr>
        <tr><td>T2</td><td>1000125</td></tr>
        <tr><td>T3</td><td>1000200</td></tr>
      </table>
    </figure>`
    const millionLineDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(millionLineRaw), 'text/html')
    const millionSvg = millionLineDoc.querySelector('svg[data-masc-chart-preview="line"]')!
    const millionTickEls = Array.from(millionSvg.querySelectorAll('text[text-anchor="end"]'))
      .filter((el) => el.getAttribute('fill') === 'var(--fg-3)')
    const millionTicks = millionTickEls.map((el) => el.textContent ?? '')
    expect(millionTicks.length).toBeGreaterThanOrEqual(4)
    expect(new Set(millionTicks).size).toBe(millionTicks.length)
    expect(millionTicks.some((t) => t.includes('1,000,'))).toBe(true)
    const tickX = Number(millionTickEls[0]!.getAttribute('x'))
    // marginLeft expanded above default 56 (tick x = marginLeft - 8 > 48)
    expect(tickX).toBeGreaterThan(48)

    // 4. Bar chart small signed values -0.004 and 0.004 (no -0 anywhere)
    const signedBarRaw = `<figure data-masc-chart="bar">
      <figcaption>편차</figcaption>
      <table>
        <tr><th>항목</th><th>변화</th></tr>
        <tr><td>Down</td><td>-0.004</td></tr>
        <tr><td>Up</td><td>0.004</td></tr>
      </table>
    </figure>`
    const signedBarDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(signedBarRaw), 'text/html')
    const signedBarSvg = signedBarDoc.querySelector('svg[data-masc-chart-preview="bar"]')!
    const allTexts = Array.from(signedBarSvg.querySelectorAll('text')).map((el) => el.textContent ?? '')
    expect(allTexts).toContain('-0.004')
    expect(allTexts).toContain('0.004')
    expect(allTexts).not.toContain('-0')
  })

  it('truncates Korean bar labels by visual width, wraps multi-series Korean legends, and prevents dense column bar overlap', () => {
    // 1. A Korean bar label longer than the most room a name gets
    const koreanBarRaw = `<figure data-masc-chart="bar">
      <figcaption>지역별 처리량</figcaption>
      <table>
        <tr><th>지역</th><th>건수</th></tr>
        <tr><td>서울특별시강남구테헤란로고객센터지점야간상담접수창구</td><td>42</td></tr>
      </table>
    </figure>`
    const koreanBarDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(koreanBarRaw), 'text/html')
    const koreanBarSvg = koreanBarDoc.querySelector('svg[data-masc-chart-preview="bar"]')!
    const catLabelEl = Array.from(koreanBarSvg.querySelectorAll('text[text-anchor="end"]'))
      .find((el) => el.getAttribute('font-size') === '11.5')!
    const visibleText = Array.from(catLabelEl.childNodes)
      .filter((n) => n.nodeType === Node.TEXT_NODE)
      .map((n) => n.textContent ?? '')
      .join('')
    expect(visibleText.endsWith('…')).toBe(true)
    expect('서울특별시강남구테헤란로고객센터지점야간상담접수창구'.startsWith(visibleText.slice(0, -1))).toBe(true)
    expect(Number(catLabelEl.getAttribute('x')) - estimateTextWidthPx(visibleText, 11.5)).toBeGreaterThanOrEqual(0)

    // 2. Multi-series Korean legend wraps to multiple rows without dropping any series
    const seriesHeaders = [
      '서울게이트웨이',
      '부산워커풀',
      '대구캐시계층',
      '인천메시지큐',
      '광주스토리지',
      '대전모니터링',
      '울산인덱서',
    ]
    const legendRaw = `<figure data-masc-chart="line">
      <figcaption>리전별 추이</figcaption>
      <table>
        <tr><th>시점</th>${seriesHeaders.map((h) => `<th>${h}</th>`).join('')}</tr>
        <tr><td>T1</td>${seriesHeaders.map((_, i) => `<td>${10 + i}</td>`).join('')}</tr>
        <tr><td>T2</td>${seriesHeaders.map((_, i) => `<td>${15 + i}</td>`).join('')}</tr>
      </table>
    </figure>`
    const legendDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(legendRaw), 'text/html')
    const legendGroup = legendDoc.querySelector('g.masc-chart-legend')!
    const legendTexts = Array.from(legendGroup.querySelectorAll('text'))
    expect(legendTexts.length).toBe(seriesHeaders.length)
    const distinctLegendYs = new Set(legendTexts.map((el) => el.getAttribute('y')))
    expect(distinctLegendYs.size).toBeGreaterThan(1)

    // 3. Dense column chart (40 categories x 2 series) has zero horizontal overlap across bars
    const denseRows = Array.from({ length: 40 }, (_, i) => `<tr><td>C${i + 1}</td><td>${10 + (i % 7)}</td><td>${12 + (i % 5)}</td></tr>`).join('')
    const denseRaw = `<figure data-masc-chart="column">
      <figcaption>고밀도 비교</figcaption>
      <table>
        <tr><th>구간</th><th>S1</th><th>S2</th></tr>
        ${denseRows}
      </table>
    </figure>`
    const denseDoc = new DOMParser().parseFromString(prepareArtifactHtmlPreview(denseRaw), 'text/html')
    const denseSvg = denseDoc.querySelector('svg[data-masc-chart-preview="column"]')!
    const barRects = Array.from(denseSvg.querySelectorAll(':scope > rect')).map((rect) => {
      const x = Number(rect.getAttribute('x'))
      const width = Number(rect.getAttribute('width'))
      return { x, right: x + width }
    })
    expect(barRects.length).toBe(80)
    barRects.sort((a, b) => a.x - b.x)
    for (let i = 1; i < barRects.length; i += 1) {
      expect(barRects[i]!.x).toBeGreaterThanOrEqual(barRects[i - 1]!.right - 0.15)
    }
  })
})

describe('style nonce of a preview', () => {
  const raw = [
    '<!DOCTYPE html><html><head><style>body { color: red }</style></head><body>',
    '<style>p { margin: 0 }</style><p>Hi</p>',
    '<svg viewBox="0 0 10 10"><style>circle { fill: blue }</style><circle r="4"></circle></svg>',
    '</body></html>',
  ].join('')

  function styleNonces(html: string): Array<string | null> {
    const doc = new DOMParser().parseFromString(html, 'text/html')
    return [...doc.querySelectorAll('style')].map(styleEl => styleEl.getAttribute('nonce'))
  }

  it('puts the nonce on every sheet a preview holds: the foundation, the author, and SVG', () => {
    const nonces = styleNonces(prepareArtifactHtmlPreview(raw, undefined, 'n0nce'))
    expect(nonces).toEqual(['n0nce', 'n0nce', 'n0nce', 'n0nce'])
  })

  it('puts it on the author sheets of a document that turns the foundation off', () => {
    const off = raw.replace('<html>', '<html data-masc-foundation="off">')
    expect(styleNonces(prepareArtifactHtmlPreview(off, undefined, 'n0nce'))).toEqual(['n0nce', 'n0nce', 'n0nce'])
  })

  it('puts it on the sheets of a declarative shadow root, inside template content', () => {
    const shadow = '<div><template shadowrootmode="open"><style>p { color: red }</style><p>Card</p></template></div>'
    const out = prepareArtifactHtmlPreview(shadow, undefined, 'n0nce')
    const doc = new DOMParser().parseFromString(out, 'text/html')
    const template = doc.querySelector('template') as HTMLTemplateElement
    expect(template.content.querySelector('style')?.getAttribute('nonce')).toBe('n0nce')
  })

  it('keeps a leading blank line of <pre> and <textarea> across the parse the frame does again', () => {
    for (const foundation of ['on', 'off']) {
      const source = `<!DOCTYPE html><html data-masc-foundation="${foundation}"><body><pre>\n\nA</pre><textarea>\n\nB</textarea></body></html>`
      const once = prepareArtifactHtmlPreview(source, undefined, 'n0nce')
      const framed = new DOMParser().parseFromString(once, 'text/html')
      const authored = new DOMParser().parseFromString(source, 'text/html')
      expect(framed.querySelector('pre')?.textContent).toBe(authored.querySelector('pre')?.textContent)
      expect(framed.querySelector('textarea')?.textContent).toBe(authored.querySelector('textarea')?.textContent)
      expect(prepareArtifactHtmlPreview(once, undefined, 'n0nce')).toBe(once)
    }
  })

  it('keeps the blank line inside a template, and leaves SVG elements of those names alone', () => {
    const source = [
      '<div><template shadowrootmode="open"><pre>\n\nA</pre></template></div>',
      '<svg><textarea>\nB</textarea><template></template></svg>',
    ].join('')
    const once = prepareArtifactHtmlPreview(source, undefined, 'n0nce')
    expect(prepareArtifactHtmlPreview(once, undefined, 'n0nce')).toBe(once)
    const framed = new DOMParser().parseFromString(once, 'text/html')
    const template = framed.querySelector('div > template') as HTMLTemplateElement
    expect(template.content.querySelector('pre')?.textContent).toBe('\nA')
    expect(framed.querySelector('svg textarea')?.textContent).toBe('\nB')
  })

  it('leaves the sheets without one when no nonce is given, as for a download', () => {
    expect(styleNonces(prepareArtifactHtmlPreview(raw))).toEqual([null, null, null, null])
  })

  it('reads the nonce of the page from its csp-nonce meta, and none where the page has no meta', () => {
    const page = new DOMParser().parseFromString(
      '<!DOCTYPE html><html><head><meta property="csp-nonce" nonce="abc123"></head><body></body></html>',
      'text/html',
    )
    expect(readDashboardStyleNonce(page)).toBe('abc123')
    // A browser hides the attribute of a page under a policy and keeps the property.
    const meta = page.querySelector('meta[property="csp-nonce"]') as HTMLMetaElement
    meta.setAttribute('nonce', '')
    Object.defineProperty(meta, 'nonce', { configurable: true, value: 'hidden-attr' })
    expect(readDashboardStyleNonce(page)).toBe('hidden-attr')
    const bare = new DOMParser().parseFromString('<!DOCTYPE html><html><head></head></html>', 'text/html')
    expect(readDashboardStyleNonce(bare)).toBeUndefined()
  })
})

describe('prepareArtifactHtmlPreview code highlighting', () => {
  const parse = (out: string) => new DOMParser().parseFromString(out, 'text/html')

  it('colours a language-tagged block without changing its text, once', () => {
    const source = '(* note *)\nlet answer = 42\n'
    const once = prepareArtifactHtmlPreview(`<pre><code class="language-ocaml">${source}</code></pre>`)
    const code = parse(once).querySelector('pre > code')
    expect(code?.textContent).toBe(source)
    expect(code?.querySelector('.masc-tok-kw')?.textContent).toBe('let')
    expect(code?.querySelector('.masc-tok-cmt')?.textContent).toBe('(* note *)')
    expect(once).toContain(':where(.masc-tok-kw)')
    expect(prepareArtifactHtmlPreview(once)).toBe(once)
  })

  it('leaves blocks it cannot or should not colour', () => {
    for (const raw of [
      '<pre><code>let x = 1</code></pre>',
      '<pre><code class="language-nosuchlang">let x = 1</code></pre>',
      '<pre><code class="language-ocaml"><b>let</b> x = 1</code></pre>',
      '<pre style="background:#111"><code class="language-ocaml">let x = 1</code></pre>',
      '<style>.snippet{background:#111;color:#eee}</style><pre class="snippet"><code class="language-ocaml">let x = 1</code></pre>',
      '<html data-masc-foundation="theme"><style>pre{background:#111}</style><pre><code class="language-ocaml">let x = 1</code></pre></html>',
    ]) {
      const code = parse(prepareArtifactHtmlPreview(raw)).querySelector('pre > code')
      expect(code?.querySelector('[class^="masc-tok-"]'), raw).toBeNull()
      expect(code?.textContent, raw).toBe('let x = 1')
    }
  })
})
