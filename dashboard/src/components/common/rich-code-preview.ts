/**
 * Unified rich code-block preview engine for Markdown & Chat blocks.
 *
 * Supports:
 * - All 33 Pele / Mermaid diagram & chart types (full theme CSS variables
 *   including `--pele-accent` and `--pele-series-1..8`, click-to-zoom modal,
 *   SVG download, collapsible source, explicit syntax error card).
 * - AlphaTex / ATex musical notation (`<AlphaTexScoreView>` with dark/light
 *   palette, ResizeObserver, StaveProfile toggle, lightbox, built-in Web Audio
 *   playback via `sonivox.sf2`, and explicit parse diagnostics).
 * - Structured ```` ```chart ```` JSON blocks (`<StructuredChartView>` for
 *   line, bar, area, and pie charts).
 *
 * - Syntax-highlighted code fences across supported languages (`ocaml`, `rocq`,
 *   `bash`, `json`, `diff[:lang]`, `yaml`, `toml`, `sql`, `c_like`, `python`,
 *   `css`, `html`, `markdown`) with line numbers, Copy, and Wrap toggle.
 *
 * Exported both as a component (`<RichCodePreviewCard>`) AND as
 * `enhanceRichCode(root, options)` for HTML-rendered Markdown (`MarkdownContent`).
 */

import { formatByteSize } from '../../workspaces/keepers/tool-result-state'
import { html } from '../../lib/html'
import { useThemeRevision } from '../../lib/use-theme-revision'
import { Suspense, useEffect, useMemo, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { createIsland, type Island } from '../../lib/island'
import { IDE_MEMO_KIND_LABELS, type IdeMemo } from '../../lib/ide-memo'
import { CodeLoadError, createPreloadableLazy } from '../../lib/lazy-component'
import { ChatPreviewModal, previewTrigger } from '../primitives/chat-preview-modal'
import { wrapWithVirtualRowPin, type VirtualRowPinContextValue } from '../primitives/virtual-row-pin'
import type { AlphaTexScoreViewProps } from './alphatab-score'
import { isLightHost, resolveCssColorToRgba } from './css-color'
import { ErrorBoundary } from './error-boundary'
import { useCopyFeedback } from './use-copy-feedback'
import { parseChartFenceJson } from '../../lib/chart-block'
import { StructuredChartView } from './structured-chart'
import { codeLineContent, useCodeTokens } from './use-code-tokens'
import './rich-code-preview.css'
import diagramFenceTags from '../../lib/diagram-fence-tags.json'

const lazyAlphaTexScoreView = createPreloadableLazy<AlphaTexScoreViewProps>(
  async () => (await import('./alphatab-score')).AlphaTexScoreView,
)

export type RichCodeKind = 'diagram' | 'alphatex' | 'chart'

/**
 * Fence language tags Pele draws as a diagram. src/lib/diagram-fence-tags.json is
 * the one list: the server's chat blocks and the TUI build from the same file.
 * Generic code-fence words like `class`, `state`, `block`, `er`, `sequence`,
 * `journey`, `packet`, `requirement` and `info` stay out of it so ordinary code
 * blocks stay code blocks.
 */
export const PELE_FENCE_TAGS: ReadonlySet<string> = new Set(diagramFenceTags)

const ALPHATEX_FENCE_TAGS: ReadonlySet<string> = new Set(['alphatex', 'atex'])

export function richCodeKind(tag: string): RichCodeKind | null {
  const lower = tag.trim().toLowerCase()
  if (PELE_FENCE_TAGS.has(lower)) return 'diagram'
  if (ALPHATEX_FENCE_TAGS.has(lower)) return 'alphatex'
  if (lower === 'chart') return 'chart'
  return null
}

const DARK_PELE_SERIES: readonly string[] = [
  'oklch(0.78 0.14 75)',
  'oklch(0.74 0.15 155)',
  'oklch(0.73 0.14 235)',
  'oklch(0.75 0.16 35)',
  'oklch(0.72 0.16 310)',
  'oklch(0.76 0.13 195)',
  'oklch(0.77 0.14 115)',
  'oklch(0.72 0.16 10)',
]

const LIGHT_PELE_SERIES: readonly string[] = [
  'oklch(0.55 0.15 70)',
  'oklch(0.52 0.16 155)',
  'oklch(0.50 0.15 240)',
  'oklch(0.56 0.17 35)',
  'oklch(0.51 0.17 310)',
  'oklch(0.52 0.14 195)',
  'oklch(0.54 0.15 115)',
  'oklch(0.53 0.17 15)',
]

/**
 * Compute concrete theme CSS variables for Pele's SVG `<svg style="...">`
 * so standalone SVG data URIs (`<img>`) render with crisp contrast in both
 * dark and light themes across all 33 diagram/chart types.
 */
export function resolvePeleThemeVars(host: HTMLElement | null): Record<string, string> {
  const light = isLightHost(host)
  const cs = host && typeof getComputedStyle === 'function' ? getComputedStyle(host) : null
  const pick = (token: string, fallback: string): string => {
    const raw = cs?.getPropertyValue(token).trim()
    return resolveCssColorToRgba(raw || fallback, fallback)
  }

  const pickRaw = (token: string, fallback: string): string => {
    const raw = cs?.getPropertyValue(token).trim()
    return (raw || fallback).replace(/[;{}]/g, '').trim()
  }

  const vars: Record<string, string> = {
    '--pele-fg': pick('--fg-1', light ? '#1c1a17' : '#ebe6dd'),
    '--pele-bg': pick('--bg-1', light ? '#fdfbf7' : '#14171f'),
    '--pele-line': pick('--fg-2', light ? '#565047' : '#b7afa3'),
    '--pele-muted': pick('--fg-2', light ? '#565047' : '#b7afa3'),
    '--pele-border': pick('--line-2', light ? '#cfc8bc' : '#413d37'),
    '--pele-surface': pick('--bg-3', light ? '#ece8df' : '#252320'),
    '--pele-surface-alt': pick('--bg-1', light ? '#ffffff' : '#141311'),
    '--pele-accent': pick('--brass-1', light ? '#9a6b1b' : '#dfb160'),
    '--pele-font': pickRaw('--font-sans', 'Pretendard, system-ui, sans-serif'),
    '--pele-font-mono': pickRaw('--font-mono', 'JetBrains Mono, ui-monospace, monospace'),
    '--pele-fg-on-dark': '#f5f2eb',
    '--pele-fg-on-light': '#191714',
  }

  const fallbackSeries = light ? LIGHT_PELE_SERIES : DARK_PELE_SERIES
  for (let i = 0; i < 8; i += 1) {
    const idx = i + 1
    const token = `--pele-series-${idx}`
    const raw = cs?.getPropertyValue(token).trim() || fallbackSeries[i]!
    vars[token] = resolveCssColorToRgba(raw, raw)
  }

  return vars
}

const SVG_NS = 'http://www.w3.org/2000/svg'
const XMLNS_NS = 'http://www.w3.org/2000/xmlns/'

function parseSvgDocument(svg: string): Document | null {
  if (typeof DOMParser === 'undefined') return null
  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
  if (doc.getElementsByTagName('parsererror').length > 0) return null
  const root = doc.documentElement
  if (!root || root.localName.toLowerCase() !== 'svg') return null
  if (root.namespaceURI !== null && root.namespaceURI !== SVG_NS) return null
  return doc
}

/** Validate that renderer output is a well-formed XML document rooted at `<svg>`. */
export function isValidSvgDocument(svg: string): boolean {
  if (!svg.trim()) return false
  if (typeof DOMParser !== 'undefined') {
    return parseSvgDocument(svg) !== null
  }
  return /<svg\b/i.test(svg)
}

/**
 * Inject theme CSS custom properties into a Pele SVG string WITHOUT duplicating
 * an existing `style="..."` attribute on the root `<svg>` element (duplicate
 * XML attributes cause fatal parse failures in `<img src="data:image/svg+xml,...">`).
 * Parses the SVG as XML, validates the `<svg>` document root, normalizes a null
 * namespace across root and unqualified descendants, updates the root DOM `style`
 * attribute directly (immune to XML comments or attribute text containing
 * `style=`/`xmlns=`), and re-serializes cleanly.
 */
export function injectPeleThemeIntoSvg(svg: string, vars: Record<string, string>): string {
  const doc = parseSvgDocument(svg)
  if (doc && typeof XMLSerializer !== 'undefined') {
    const serializer = new XMLSerializer()
    let root = doc.documentElement
    let targetNode: Node = doc
    if (root.namespaceURI === null) {
      // Apply the SVG namespace to the parsed root and its unqualified descendants.
      root.removeAttributeNS(XMLNS_NS, 'xmlns')
      const normalized = serializer.serializeToString(root)
        .replace(/^<svg(?=[\s/>])/i, `<svg xmlns="${SVG_NS}"`)
      const reparsed = parseSvgDocument(normalized)
      if (!reparsed || reparsed.documentElement.namespaceURI !== SVG_NS) return svg
      root = reparsed.documentElement
      targetNode = root
    }
    const prevStyle = (root.getAttribute('style') ?? '').trim().replace(/;+$/, '')
    const declParts = Object.entries(vars).map(([k, v]) => `${k}:${v}`)
    if (vars['--pele-fg'] && !/(?:^|;)\s*color\s*:/i.test(prevStyle)) {
      declParts.push('color:var(--pele-fg)')
    }
    const mergedDecl = declParts.join(';')
    const mergedStyle = prevStyle ? (mergedDecl ? `${prevStyle};${mergedDecl}` : prevStyle) : mergedDecl
    if (mergedStyle) {
      root.setAttribute('style', mergedStyle)
    }
    return serializer.serializeToString(targetNode)
  }

  return svg
}

function triggerSvgDownload(svgText: string, filename: string): void {
  if (typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function' || typeof document === 'undefined') {
    return
  }
  const blob = new Blob([svgText], { type: 'image/svg+xml;charset=utf-8' })
  const href = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = href
  a.download = filename
  a.style.display = 'none'
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => {
    try {
      URL.revokeObjectURL(href)
    } catch {
      // ignore
    }
  }, 1500)
}

function PeleDiagramView({
  source,
  lang,
  showSourceToggle = true,
}: {
  readonly source: string
  readonly lang?: string
  readonly showSourceToggle?: boolean
}) {
  const hostRef = useRef<HTMLDivElement>(null)
  const themeRevision = useThemeRevision()
  const [rawSvg, setRawSvg] = useState<string | null>(null)
  const [diagramType, setDiagramType] = useState<string | null>(null)
  const [renderError, setRenderError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [zoomOpen, setZoomOpen] = useState(false)
  const { feedback: copyFeedback, copy: copySource } = useCopyFeedback()
  const copiedSource = copyFeedback?.ok === true

  useEffect(() => {
    let active = true
    setLoading(true)
    setRenderError(null)
    setRawSvg(null)

    void import('pele/lazy')
      .then(async (pele) => {
        if (!active) return
        const res = await pele.renderAsync(source)
        if (!active) return
        const candidate = res?.svg?.trim() ?? ''
        if (!isValidSvgDocument(candidate)) {
          setRenderError('다이어그램 SVG를 생성하지 못했습니다.')
          return
        }
        setRawSvg(candidate)
        setDiagramType(res.type ?? lang ?? 'diagram')
        setRenderError(null)
      })
      .catch((err) => {
        if (!active) return
        const msg = err instanceof Error && err.message.trim()
          ? err.message.trim()
          : '다이어그램 문법을 해석하지 못했습니다.'
        setRenderError(msg)
      })
      .finally(() => {
        if (active) setLoading(false)
      })

    return () => {
      active = false
    }
  }, [source, lang])

  const svgMarkup = useMemo(() => {
    if (!rawSvg) return null
    const themeVars = resolvePeleThemeVars(hostRef.current)
    return injectPeleThemeIntoSvg(rawSvg, themeVars)
  }, [rawSvg, themeRevision])

  const dataUri = useMemo(
    () => (svgMarkup ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgMarkup)}` : null),
    [svgMarkup],
  )

  const badgeLabel = (diagramType ?? lang ?? 'diagram').toUpperCase()

  if (loading) {
    return html`
      <div ref=${hostRef} className="rich-code-card" data-kind="diagram" data-testid="pele-diagram-card">
        <div className="rich-code-loading">다이어그램 렌더링 중…</div>
      </div>
    `
  }

  if (renderError || !dataUri || !svgMarkup) {
    return html`
      <div ref=${hostRef} className="rich-code-card is-error" data-kind="diagram" data-testid="pele-error-card">
        <div className="rich-code-toolbar">
          <span className="rich-code-badge">${badgeLabel} · 오류</span>
        </div>
        <div className="rich-code-error" role="alert">
          <strong>다이어그램 렌더링 오류:</strong> ${renderError ?? '유효하지 않은 다이어그램 문법입니다.'}
        </div>
        <pre className="rich-code-source-fallback" tabIndex=${0} role="region" aria-label=${`${badgeLabel} 다이어그램 원본 소스`}><code>${source}</code></pre>
      </div>
    `
  }

  return html`
    <div ref=${hostRef} className="rich-code-card" data-kind="diagram" data-testid="pele-diagram-card">
      <div className="rich-code-toolbar">
        <div className="rich-code-toolbar-left">
          <span className="rich-code-badge">${badgeLabel}</span>
        </div>
        <div className="rich-code-toolbar-right">
          <button
            type="button"
            className="rich-code-btn"
            onClick=${() => { void copySource('default', source) }}
            aria-label="다이어그램 코드 복사"
          >
            ${copiedSource ? '복사됨' : '코드 복사'}
          </button>
          <button
            type="button"
            className="rich-code-btn"
            onClick=${() => triggerSvgDownload(svgMarkup, `${(diagramType ?? lang ?? 'diagram').toLowerCase()}.svg`)}
            aria-label="SVG 다운로드"
          >
            SVG 다운로드
          </button>
          <button
            type="button"
            className="rich-code-btn"
            ...${previewTrigger(() => setZoomOpen(true))}
            aria-label="다이어그램 확대 보기"
          >
            확대
          </button>
        </div>
      </div>

      <button
        type="button"
        className="rich-code-diagram-btn"
        ...${previewTrigger(() => setZoomOpen(true))}
        aria-label="다이어그램 크게 보기"
      >
        <img
          src=${dataUri}
          alt=${`${badgeLabel} diagram`}
          className="rich-code-diagram-img"
        />
      </button>

      ${showSourceToggle && html`
        <details className="rich-code-source">
          <summary>원본 다이어그램 보기</summary>
          <pre><code>${source}</code></pre>
        </details>
      `}

      ${zoomOpen && html`
        <${ChatPreviewModal}
          title=${`${badgeLabel} 다이어그램`}
          actions=${html`
            <button
              type="button"
              className="btn-ghost btn-compact"
              onClick=${() => triggerSvgDownload(svgMarkup, `${(diagramType ?? lang ?? 'diagram').toLowerCase()}.svg`)}
            >
              SVG 다운로드
            </button>
          `}
          onClose=${() => setZoomOpen(false)}
        >
          <img
            src=${dataUri}
            alt=${`${badgeLabel} diagram`}
            className="rich-code-diagram-modal-img"
          />
        <//>
      `}
    </div>
  `
}

export interface RichCodePreviewCardProps {
  readonly kind: RichCodeKind
  readonly source: string
  readonly lang?: string
  readonly showSourceToggle?: boolean
}

export function RichCodePreviewCard({
  kind,
  source,
  lang,
  showSourceToggle = true,
}: RichCodePreviewCardProps) {
  const parsedChart = useMemo(() => (kind === 'chart' ? parseChartFenceJson(source) : null), [kind, source])

  if (kind === 'alphatex') {
    return html`
      <${ErrorBoundary}
        label="AlphaTex 악보"
        severity="recoverable"
        resetKey=${source}
        fallback=${(error: Error, reset: () => void) => html`
          <div className="rich-code-card is-error" data-kind="alphatex" data-testid="alphatex-load-error-card">
            <div className="rich-code-toolbar">
              <span className="rich-code-badge">ALPHATEX · 불러오기 오류</span>
              <div className="rich-code-toolbar-right">
                <button type="button" className="rich-code-btn" onClick=${reset}>다시 시도</button>
              </div>
            </div>
            <div className="rich-code-error" role="alert">
              ${error instanceof CodeLoadError
                ? '악보 뷰어 코드를 불러오지 못했습니다. 다시 시도하거나 새로고침하세요.'
                : error.message}
            </div>
            <pre className="rich-code-source-fallback" tabIndex=${0} role="region" aria-label="AlphaTex 원본"><code>${source}</code></pre>
          </div>
        `}
      >
        <${Suspense} fallback=${html`
          <div className="rich-code-card" data-kind="alphatex">
            <p className="rich-code-loading" role="status">악보 뷰어를 불러오는 중…</p>
          </div>
        `}>
          <${lazyAlphaTexScoreView.Component} source=${source} showSourceToggle=${showSourceToggle} />
        <//>
      <//>
    `
  }

  if (kind === 'chart') {
    if (!parsedChart) {
      return html`
        <div className="rich-code-card is-error" data-kind="chart" data-testid="chart-error-card">
          <div className="rich-code-toolbar">
            <span className="rich-code-badge">CHART · 형식 오류</span>
          </div>
          <div className="rich-code-error" role="alert">
            차트로 읽을 수 없는 내용입니다. <code>title</code>과 <code>series</code>가 있어야 하고, 계열마다 <code>label</code>과 빠진 값이 없는 숫자 <code>values</code>가 있어야 합니다. <code>type</code>은 line·bar·area·pie 가운데 하나입니다. 원본 코드를 표시합니다.
          </div>
          <pre className="rich-code-source-fallback" tabIndex=${0} role="region" aria-label="차트 원본 JSON"><code>${source}</code></pre>
        </div>
      `
    }
    return html`
      <div className="rich-code-card" data-kind="chart" data-testid="chart-preview-card">
        <${StructuredChartView} block=${parsedChart} />
        ${showSourceToggle && html`
          <details className="rich-code-source">
            <summary>원본 차트 JSON 보기</summary>
            <pre><code>${source}</code></pre>
          </details>
        `}
      </div>
    `
  }

  return html`<${PeleDiagramView} source=${source} lang=${lang} showSourceToggle=${showSourceToggle} />`
}

function classifyDiffLineRow(line: string, isDiff: boolean): 'add' | 'del' | 'hunk' | null {
  if (!isDiff) return null
  if (line.startsWith('@@')) return 'hunk'
  if (line.startsWith('+') && !line.startsWith('+++')) return 'add'
  if (line.startsWith('-') && !line.startsWith('---')) return 'del'
  return null
}

const CODE_FOLD_LINES = 12
const CODE_FOLD_BYTES = 1024
const DOC_CODE_FOLD_LINES = 48
const DOC_CODE_FOLD_BYTES = 4096
const codeEncoder = new TextEncoder()
const EMPTY_LINE_SET: ReadonlySet<number> = new Set()

export interface CodeLineSelection {
  readonly line: number
  readonly text: string
}

function summarizeSelectedLineLabels(labels: readonly string[]): string {
  if (labels.length <= 4) return labels.join(', ')
  return `${labels.slice(0, 4).join(', ')} 외 ${labels.length - 4}`
}

/**
 * Syntax-highlighted code with a line-number gutter, copy, wrap, and a fold
 * past {@link CODE_FOLD_LINES} lines (or {@link DOC_CODE_FOLD_LINES} in
 * document mode). `firstLine` numbers the first row (default 1); `null` leaves
 * the gutter blank for text whose place in its file is unknown.
 */
export function HighlightedCodeBlock({
  source,
  rawLang,
  scopeKey,
  firstLine = 1,
  highlightLine = null,
  fold = true,
  document = false,
  ideMemos,
  onMemoSteer,
  onLineSteer,
  onBatchLinesSteer,
  steerReadOnlyNotice = null,
}: {
  readonly source: string
  readonly rawLang: string
  /** Optional caller-defined identity (e.g. file path) so switching between
   *  byte-identical files clears transient line selection, `✓`, and memo jumps. */
  readonly scopeKey?: string
  readonly firstLine?: number | null
  /** A file line to show and mark, numbered as the gutter numbers rows. A
   *  block whose rows carry no number has no line to find. */
  readonly highlightLine?: number | null
  /** Fold a long block. A whole file opened to be read is not folded. */
  readonly fold?: boolean
  /** Use the higher fold threshold appropriate for wiki/document pages. */
  readonly document?: boolean
  /** Optional `Ide_memo` annotations keyed by 1-based file line number. */
  readonly ideMemos?: ReadonlyMap<number, IdeMemo>
  /** Optional one-click steer callback for a highlighted `Ide_memo` row. */
  readonly onMemoSteer?: (line: number, memo: IdeMemo) => void
  /** Optional `(C-1)` one-click steer callback for any numbered code line. */
  readonly onLineSteer?: (line: number, text: string) => void
  /** Optional `(C-1)` multi-line batch steer callback for selected code lines. */
  readonly onBatchLinesSteer?: (lines: readonly CodeLineSelection[]) => void
  /** Honest notice shown when steer actions are unavailable (e.g. read-only). */
  readonly steerReadOnlyNotice?: string | null
}) {
  const normalized = useMemo(() => source.replace(/\r\n/g, '\n'), [source])
  const effectiveScopeKey = scopeKey ?? normalized
  const plainLines = useMemo(() => normalized.split('\n'), [normalized])
  const bytes = useMemo(() => codeEncoder.encode(source).length, [source])
  const foldLineLimit = document ? DOC_CODE_FOLD_LINES : CODE_FOLD_LINES
  const foldByteLimit = document ? DOC_CODE_FOLD_BYTES : CODE_FOLD_BYTES
  const foldable = fold && (plainLines.length > foldLineLimit || bytes > foldByteLimit)
  const [expanded, setExpanded] = useState(false)
  const canLineSteer = firstLine !== null && (onLineSteer !== undefined || onBatchLinesSteer !== undefined)
  const [recentAddedLine, setRecentAddedLine] = useState<{
    readonly scopeKey: string
    readonly source: string
    readonly firstLine: number | null
    readonly line: number
  } | null>(null)
  const addedTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (addedTimerRef.current !== null) {
        clearTimeout(addedTimerRef.current)
        addedTimerRef.current = null
      }
    }
  }, [])
  const activeAddedLine =
    recentAddedLine !== null
    && recentAddedLine.scopeKey === effectiveScopeKey
    && recentAddedLine.source === normalized
    && recentAddedLine.firstLine === firstLine
      ? recentAddedLine.line
      : null
  const markLineAdded = (lineNumber: number) => {
    setRecentAddedLine({ scopeKey: effectiveScopeKey, source: normalized, firstLine, line: lineNumber })
    if (addedTimerRef.current !== null) clearTimeout(addedTimerRef.current)
    addedTimerRef.current = setTimeout(() => {
      addedTimerRef.current = null
      if (mountedRef.current) setRecentAddedLine(null)
    }, 1400)
  }
  const [lineSelection, setLineSelection] = useState<{
    readonly scopeKey: string
    readonly source: string
    readonly firstLine: number | null
    readonly lines: ReadonlySet<number>
    readonly anchorLine: number | null
  } | null>(null)
  const selectedLines: ReadonlySet<number> =
    lineSelection !== null
    && lineSelection.scopeKey === effectiveScopeKey
    && lineSelection.source === normalized
    && lineSelection.firstLine === firstLine
      ? lineSelection.lines
      : EMPTY_LINE_SET
  const toggleLineSelection = (lineNumber: number, shiftKey: boolean) => {
    if (firstLine === null) return
    setLineSelection((cur) => {
      const sameScope =
        cur !== null
        && cur.scopeKey === effectiveScopeKey
        && cur.source === normalized
        && cur.firstLine === firstLine
      const next = new Set<number>(sameScope ? cur.lines : [])
      const anchor = sameScope ? cur.anchorLine : null
      if (shiftKey && anchor !== null) {
        const lo = Math.max(firstLine, Math.min(anchor, lineNumber))
        const hi = Math.min(firstLine + plainLines.length - 1, Math.max(anchor, lineNumber))
        for (let ln = lo; ln <= hi; ln += 1) next.add(ln)
      } else if (next.has(lineNumber)) {
        next.delete(lineNumber)
      } else {
        next.add(lineNumber)
      }
      return { scopeKey: effectiveScopeKey, source: normalized, firstLine, lines: next, anchorLine: lineNumber }
    })
  }
  const orderedSelectedLines = useMemo<readonly CodeLineSelection[]>(() => {
    if (selectedLines.size === 0 || firstLine === null) return []
    const nums = [...selectedLines].sort((a, b) => a - b)
    const list: CodeLineSelection[] = []
    for (const ln of nums) {
      const idx = ln - firstLine
      if (idx >= 0 && idx < plainLines.length) {
        list.push({ line: ln, text: plainLines[idx]! })
      }
    }
    return list
  }, [selectedLines, firstLine, plainLines])
  const targetRow =
    highlightLine !== null && firstLine !== null
    && highlightLine >= firstLine && highlightLine - firstLine < plainLines.length
      ? highlightLine - firstLine
      : null
  // A newly marked row opens a folded block once; folding it again stays
  // the reader's choice. Adjusted while rendering, as a prop change asks.
  const [revealedRow, setRevealedRow] = useState<number | null>(null)
  if (targetRow !== revealedRow) {
    setRevealedRow(targetRow)
    if (targetRow !== null) setExpanded(true)
  }
  const [memoJump, setMemoJump] = useState<{
    readonly scopeKey: string
    readonly source: string
    readonly firstLine: number | null
    readonly row: number
    readonly seq: number
  } | null>(null)
  const activeMemoJump =
    memoJump !== null
    && memoJump.scopeKey === effectiveScopeKey
    && memoJump.source === normalized
    && memoJump.firstLine === firstLine
      ? memoJump
      : null
  const prevScopeRef = useRef({ scopeKey: effectiveScopeKey, source: normalized, firstLine })
  useEffect(() => {
    const prev = prevScopeRef.current
    if (prev.scopeKey === effectiveScopeKey && prev.source === normalized && prev.firstLine === firstLine) {
      return
    }
    prevScopeRef.current = { scopeKey: effectiveScopeKey, source: normalized, firstLine }
    if (addedTimerRef.current !== null) {
      clearTimeout(addedTimerRef.current)
      addedTimerRef.current = null
    }
    setRecentAddedLine(null)
    setLineSelection(null)
    setMemoJump(null)
  }, [effectiveScopeKey, normalized, firstLine])
  const preRef = useRef<HTMLPreElement>(null)
  // The marked row is brought into view: a DOM position, not app state.
  useEffect(() => {
    if (targetRow === null) return
    const row = preRef.current?.querySelector(`[data-row="${targetRow}"]`)
    if (row instanceof HTMLElement && typeof row.scrollIntoView === 'function') {
      row.scrollIntoView({ block: 'nearest' })
    }
  }, [targetRow, expanded])
  useEffect(() => {
    if (activeMemoJump === null) return
    const row = preRef.current?.querySelector(`[data-row="${activeMemoJump.row}"]`)
    if (row instanceof HTMLElement && typeof row.scrollIntoView === 'function') {
      row.scrollIntoView({ block: 'nearest' })
    }
  }, [activeMemoJump, expanded])
  const memoEntries = useMemo(() => {
    if (!ideMemos || ideMemos.size === 0 || firstLine === null) {
      return [] as readonly (readonly [number, IdeMemo])[]
    }
    const endLine = firstLine + plainLines.length
    const list: Array<readonly [number, IdeMemo]> = []
    for (const [line, memo] of ideMemos) {
      if (line >= firstLine && line < endLine) list.push([line, memo])
    }
    list.sort((a, b) => a[0] - b[0])
    return list
  }, [ideMemos, firstLine, plainLines.length])
  const jumpToMemoLine = (line: number) => {
    if (firstLine === null) return
    const row = line - firstLine
    if (row < 0 || row >= plainLines.length) return
    if (foldable && !expanded) setExpanded(true)
    setMemoJump((cur) => ({ scopeKey: effectiveScopeKey, source: normalized, firstLine, row, seq: (cur?.seq ?? 0) + 1 }))
  }
  const tokens = useCodeTokens(normalized, rawLang === '' ? null : rawLang)
  const [wrapped, setWrapped] = useState(false)
  const { feedback: copyFeedback, copy: copyCode } = useCopyFeedback()
  const copied = copyFeedback?.ok === true
  const isDiff = rawLang === 'diff' || rawLang === 'patch' || rawLang.startsWith('diff:')

  const badge = rawLang ? rawLang.toUpperCase() : 'CODE'

  return html`
    <div
      className=${`rich-code-card rich-code-block${wrapped ? ' is-wrapped' : ''}`}
      data-kind="code"
      data-lang=${rawLang || 'plain'}
      data-testid="rich-code-block"
      data-collapsed=${foldable ? String(!expanded) : undefined}
    >
      <div className="rich-code-toolbar">
        <div className="rich-code-toolbar-left">
          <span className="rich-code-badge">${badge}</span>
          <span className="rich-code-line-count mono">${foldable ? formatByteSize(bytes) + ' · ' : ''}${plainLines.length}줄</span>
        </div>
        <div className="rich-code-toolbar-right">
          ${foldable && html`
            <button type="button" className="rich-code-btn" aria-expanded=${expanded ? 'true' : 'false'}
              data-testid="md-code-toggle" onClick=${() => setExpanded(value => !value)}>
              ${expanded ? '접기' : '펼치기'}
            </button>
          `}
          <button
            type="button"
            className=${`rich-code-btn${wrapped ? ' is-active' : ''}`}
            aria-pressed=${wrapped ? 'true' : 'false'}
            data-testid="rich-code-wrap-btn"
            onClick=${() => setWrapped((cur) => !cur)}
          >
            줄바꿈
          </button>
          <button
            type="button"
            className="rich-code-btn"
            data-testid="rich-code-copy-btn"
            onClick=${() => { void copyCode('default', normalized) }}
          >
            ${copied ? '복사됨' : '복사'}
          </button>
        </div>
      </div>
      ${!canLineSteer && steerReadOnlyNotice && html`
        <div className="ide-steer-readonly-notice" role="status" data-testid="ide-steer-readonly-notice">
          ${steerReadOnlyNotice}
        </div>
      `}
      ${onBatchLinesSteer && orderedSelectedLines.length > 0 && html`
        <div className="ide-line-batch-bar" role="region" aria-label="선택한 코드 줄" data-testid="code-line-batch-bar">
          <span className="ide-line-batch-summary mono">
            선택 ${orderedSelectedLines.length}줄 (${summarizeSelectedLineLabels(orderedSelectedLines.map((s) => `L${s.line}`))})
          </span>
          <div className="ide-line-batch-actions">
            <button
              type="button"
              className="ide-memo-steer-btn"
              data-testid="code-line-batch-steer-btn"
              onClick=${() => {
                onBatchLinesSteer(orderedSelectedLines)
                setLineSelection(null)
              }}
            >선택한 ${orderedSelectedLines.length}줄 초안에 담기</button>
            <button
              type="button"
              className="rich-code-btn"
              data-testid="code-line-batch-clear-btn"
              onClick=${() => setLineSelection(null)}
            >선택 해제</button>
          </div>
        </div>
      `}
      ${memoEntries.length > 0 && html`
        <div className="ide-memo-bar" role="region" aria-label="코드 메모" data-testid="ide-memo-bar">
          <span className="ide-memo-bar-label">메모 ${memoEntries.length}</span>
          ${memoEntries.map(([line, memo]) => html`
            <button
              key=${line}
              type="button"
              className="ide-memo-chip"
              data-ide-memo-kind=${memo.kind}
              data-memo-line=${line}
              title=${`${line}줄 · ${IDE_MEMO_KIND_LABELS[memo.kind]} · @${memo.author}: ${memo.text}`}
              onClick=${() => jumpToMemoLine(line)}
            >L${line} · ${IDE_MEMO_KIND_LABELS[memo.kind]} · @${memo.author}</button>
          `)}
        </div>
      `}
      <pre className="rich-code-pre mono" ref=${preRef} tabIndex=${0} role="region" aria-label=${`${badge} 코드`}><code>${plainLines.map((line, idx) => {
        const diffKind = classifyDiffLineRow(line, isDiff)
        const lineNumber = firstLine === null ? null : idx + firstLine
        const memo = lineNumber !== null ? ideMemos?.get(lineNumber) : undefined
        const isLineSelected = lineNumber !== null && selectedLines.has(lineNumber)
        const base = diffKind ? `rich-code-row is-diff-${diffKind}` : 'rich-code-row'
        const isMemoJumped = activeMemoJump !== null && idx === activeMemoJump.row
        const cls = `${base}${idx === targetRow ? ' is-marked' : ''}${memo !== undefined ? ' is-ide-memo' : ''}${isMemoJumped ? ' is-memo-jumped' : ''}${canLineSteer ? ' has-line-steer' : ''}${isLineSelected ? ' is-line-selected' : ''}`
        return html`
          <span key=${idx} className=${cls} data-row=${idx} data-ide-memo-kind=${memo?.kind}>
            <span className="rich-code-gutter" aria-hidden="true">${firstLine === null ? '' : idx + firstLine}</span>
            ${canLineSteer && lineNumber !== null && html`
              <span className="ide-line-actions">
                ${onBatchLinesSteer && html`
                  <button
                    type="button"
                    className=${`ide-line-select-btn${isLineSelected ? ' is-selected' : ''}`}
                    aria-pressed=${isLineSelected ? 'true' : 'false'}
                    aria-label=${`${lineNumber}줄 일괄 선택`}
                    title=${`${lineNumber}줄 선택 (Shift+클릭 범위 선택)`}
                    data-testid="code-line-select-btn"
                    data-line=${lineNumber}
                    onClick=${(event: ReactMouseEvent) => {
                      event.stopPropagation()
                      toggleLineSelection(lineNumber, event.shiftKey)
                    }}
                  >${isLineSelected ? '✓' : '·'}</button>
                `}
                ${onLineSteer && html`
                  <button
                    type="button"
                    className=${`ide-line-steer-btn${activeAddedLine === lineNumber ? ' is-added' : ''}`}
                    data-added=${activeAddedLine === lineNumber ? 'true' : undefined}
                    aria-label=${`${lineNumber}줄 채팅 초안에 담기`}
                    title=${activeAddedLine === lineNumber ? `${lineNumber}줄을 채팅 초안에 담았습니다` : `${lineNumber}줄을 채팅 초안에 담기`}
                    data-testid="code-line-steer-btn"
                    data-line=${lineNumber}
                    onClick=${(event: ReactMouseEvent) => {
                      event.stopPropagation()
                      onLineSteer(lineNumber, line)
                      markLineAdded(lineNumber)
                    }}
                  >${activeAddedLine === lineNumber ? '✓' : '+'}</button>
                `}
              </span>
            `}
            <span className="rich-code-line">${tokens === null ? (line || ' ') : codeLineContent(tokens, idx, line)}</span>
            ${memo !== undefined && html`
              <span className="ide-memo-inline" data-testid="ide-memo-inline" data-ide-memo-kind=${memo.kind}>
                <span className="ide-memo-badge" data-ide-memo-kind=${memo.kind}>${IDE_MEMO_KIND_LABELS[memo.kind]} · @${memo.author}</span>
                ${onMemoSteer && lineNumber !== null && html`
                  <button
                    type="button"
                    className="ide-memo-steer-btn"
                    data-testid="ide-memo-steer-btn"
                    onClick=${(event: ReactMouseEvent) => {
                      event.stopPropagation()
                      onMemoSteer(lineNumber, memo)
                    }}
                  >입력창에 메모 넣기</button>
                `}
              </span>
            `}
          </span>
        `
      })}</code></pre>
      ${foldable && !expanded && html`
        <button
          type="button"
          className="rich-code-expand-bar"
          aria-expanded="false"
          data-testid="md-code-expand-bar"
          onClick=${() => setExpanded(true)}
        >
          ${`전체 코드 펼치기 (${plainLines.length}줄)`}
        </button>
      `}
    </div>
  `
}

/**
 * Scan rendered HTML inside `root` for fenced `<pre><code>` blocks and mount:
 * - Interactive Pele/Mermaid diagrams, AlphaTex scores, or Structured charts
 * - Enhanced syntax-highlighted code blocks with line numbers, Copy, and Wrap
 * Returns a cleanup callback that removes every tree it mounted.
 */
export function enhanceRichCode(
  root: HTMLElement,
  options?: { readonly document?: boolean; readonly rowPin?: VirtualRowPinContextValue | null },
): () => void {
  const isDocument = options?.document ?? false
  const rowPin = options?.rowPin ?? null
  const mounted: Array<{ readonly host: HTMLElement; readonly pre: HTMLElement; readonly island: Island }> = []

  const codes = root.querySelectorAll('pre > code')
  for (const code of codes) {
    const pre = code.parentElement
    if (!pre || pre.getAttribute('data-rich-enhanced') === '1') continue
    if (pre.closest('.rich-code-preview') || pre.closest('.rich-code-card')) continue

    const rawText = (code.textContent ?? '').replace(/\n$/, '')
    const match = /\blanguage-([a-z0-9_:-]+)\b/i.exec(code.className)
    const lang = match ? match[1]!.toLowerCase() : ''
    const kind = lang ? richCodeKind(lang) : null

    if (kind) {
      const source = rawText.trim()
      if (!source) continue
      pre.setAttribute('data-rich-enhanced', '1')
      pre.style.display = 'none'

      const host = document.createElement('div')
      host.className = 'rich-code-preview'
      host.dataset.kind = kind
      pre.insertAdjacentElement('beforebegin', host)
      const island = createIsland(host)
      island.render(
        wrapWithVirtualRowPin(
          rowPin,
          html`<${RichCodePreviewCard} kind=${kind} source=${source} lang=${lang} showSourceToggle=${true} />`,
        ),
      )
      mounted.push({ host, pre, island })
      continue
    }

    if (!rawText) continue
    pre.setAttribute('data-rich-enhanced', '1')
    pre.style.display = 'none'

    const host = document.createElement('div')
    host.className = 'rich-code-preview'
    host.dataset.kind = 'code'
    pre.insertAdjacentElement('beforebegin', host)
    const island = createIsland(host)
    island.render(
      wrapWithVirtualRowPin(
        rowPin,
        html`<${HighlightedCodeBlock} source=${rawText} rawLang=${lang} document=${isDocument} />`,
      ),
    )
    mounted.push({ host, pre, island })
  }

  return () => {
    for (const { host, pre, island } of mounted) {
      island.remove()
      host.remove()
      pre.removeAttribute('data-rich-enhanced')
      pre.style.display = ''
    }
  }
}
