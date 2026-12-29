import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState } from 'react'
import { copyToClipboard } from './copyable-code'
import { codeLineContent, useCodeTokens } from './use-code-tokens'
import './rich-code-preview.css'

export type UnifiedDiffLineKind = 'add' | 'del' | 'hunk' | 'ctx'

export function classifyUnifiedDiffLine(line: string): UnifiedDiffLineKind {
  if (line.startsWith('+') && !line.startsWith('+++')) return 'add'
  if (line.startsWith('-') && !line.startsWith('---')) return 'del'
  if (line.startsWith('@@')) return 'hunk'
  return 'ctx'
}

export interface UnifiedDiffRow {
  readonly kind: UnifiedDiffLineKind
  readonly oldLine: number | null
  readonly newLine: number | null
  readonly text: string
}

const HUNK_HEADER_RE = /^@@\s+-(\d+)(?:,(\d+))?\s+\+(\d+)(?:,(\d+))?\s+@@/

// File markers and changed code can both begin with +++ or ---. Only
// lines inside the hunk's two declared ranges consume line numbers.
function scanUnifiedDiff(diffText: string, rows?: UnifiedDiffRow[]) {
  const lines = diffText.replace(/\r\n/g, '\n').split('\n')
  if (lines.at(-1) === '') lines.pop()
  let valid = true
  let added = 0
  let deleted = 0
  let range: { old: number; next: number; removed: number; added: number } | undefined
  for (const line of lines) {
    if (line.startsWith('@@')) {
      if (range?.removed || range?.added) valid = false
      const m = HUNK_HEADER_RE.exec(line)
      range = m && m.slice(1).every(n => n === undefined || Number.isSafeInteger(Number(n))) ? {
        old: Number(m[1]), next: Number(m[3]), removed: Number(m[2] ?? 1), added: Number(m[4] ?? 1),
      } : undefined
      if (!range) valid = false
      rows?.push({ kind: 'hunk', oldLine: null, newLine: null, text: line })
      continue
    }
    if (line.startsWith('\\ ')) {
      rows?.push({ kind: 'ctx', oldLine: null, newLine: null, text: line })
      continue
    }
    if (range && (range.added || range.removed)) {
      const add = line.startsWith('+')
      const del = line.startsWith('-')
      // Git diff.suppressBlankEmpty omits the prefix on blank context.
      const context = line === '' || line.startsWith(' ')
      if ((add || del || context) && (add || range.removed > 0) && (del || range.added > 0)) {
        if (add) added++
        if (del) deleted++
        rows?.push({ kind: add ? 'add' : del ? 'del' : 'ctx', text: line,
          oldLine: add ? null : range.old, newLine: del ? null : range.next })
        if (!add) {
          range.old++
          range.removed--
        }
        if (!del) {
          range.next++
          range.added--
        }
        continue
      }
      valid = false
    }
    range = undefined
    const kind = classifyUnifiedDiffLine(line)
    if (kind === 'add' || kind === 'del') valid = false
    rows?.push({ kind, oldLine: null, newLine: null, text: line })
  }
  return valid && !range?.removed && !range?.added ? { added, deleted } : null
}

export function parseUnifiedDiffRows(diffText: string): readonly UnifiedDiffRow[] {
  const rows: UnifiedDiffRow[] = []
  scanUnifiedDiff(diffText, rows)
  return rows
}

// Require complete declared ranges for connector cards. Other diff previews
// can still show an excerpt, without allocating every row for each file here.
export function unifiedDiffStats(diffText: string) {
  return scanUnifiedDiff(diffText)
}

// Pair each adjacent run of removals and insertions in source order.
// A hunk or metadata note always starts a fresh row across both columns.
function splitRows(rows: readonly UnifiedDiffRow[]) {
  const pairs: Array<{ before?: number; after?: number; both?: number }> = []
  for (let i = 0; i < rows.length;) {
    const row = rows[i]!
    if (row.kind === 'del' || row.kind === 'add') {
      const start = i
      while (rows[i]?.kind === 'del') i++
      const middle = i
      while (rows[i]?.kind === 'add') i++
      for (let line = 0; line < Math.max(middle - start, i - middle); line++) {
        pairs.push({
          before: start + line < middle ? start + line : undefined,
          after: middle + line < i ? middle + line : undefined,
        })
      }
    } else {
      pairs.push(row.oldLine === null && row.newLine === null ? { both: i } : { before: i, after: i })
      i++
    }
  }
  return pairs
}

export function useDiffLayout() {
  const [split, setSplit] = useState(false)
  const [wrapChoice, setWrapped] = useState<boolean>()
  // Both sides should be visible immediately, including inside a narrow
  // comment. Preserve a reader's explicit preference across mode changes.
  const wrapped = wrapChoice ?? split
  return { split, setSplit, wrapped, setWrapped }
}

export function UnifiedDiffView(props: {
  readonly diffText: string
  readonly maxLines?: number
  readonly testId?: string
  readonly padding?: string
  readonly emptyLabel?: string
  readonly inline?: boolean
  readonly language?: string
  readonly showToolbar?: boolean
  readonly allowSplit?: boolean
}) {
  const { split, setSplit, wrapped, setWrapped } = useDiffLayout()
  const [copied, setCopied] = useState(false)
  const mountedRef = useRef(true)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  const allRows = useMemo(() => (props.diffText ? parseUnifiedDiffRows(props.diffText) : []), [props.diffText])
  const truncated = props.maxLines !== undefined && allRows.length > props.maxLines
  const rows = useMemo(
    () => (truncated ? allRows.slice(0, props.maxLines) : allRows),
    [allRows, truncated, props.maxLines],
  )

  const shownText = useMemo(() => rows.map((r) => r.text).join('\n'), [rows])
  const tokens = useCodeTokens(
    shownText,
    props.inline || !props.language || !props.diffText ? null : `diff:${props.language}`,
  )

  if (!props.diffText) {
    return props.inline
      ? html`<span className="kp-diff-line">${props.emptyLabel ?? '(변경 사항 없음)'}</span>`
      : html`<pre className="udiff-empty mono" data-testid=${props.testId}>${props.emptyLabel ?? '(변경 사항 없음)'}</pre>`
  }

  if (props.inline) {
    return html`${rows.map((row, i) =>
      html`<span key=${i} className="kp-diff-line" data-kind=${row.kind}>${row.text}</span>`,
    )}`
  }

  const showToolbar = props.showToolbar ?? true
  const side = (index: number | undefined, which: 'oldLine' | 'newLine') => {
    if (index === undefined) return html`<span className="udiff-blank" />`
    const row = rows[index]!
    return html`<span className="udiff-row" data-kind=${row.kind}>
      <span className="udiff-gutter" aria-hidden="true">${row[which]}</span>
      <span className="udiff-code">${codeLineContent(tokens, index, row.text)}</span>
    </span>`
  }
  const addCount = allRows.filter((r) => r.kind === 'add').length
  const delCount = allRows.filter((r) => r.kind === 'del').length

  return html`
    <div className=${`udiff-shell${wrapped ? ' is-wrapped' : ''}`}>
      ${showToolbar && html`
        <div className="udiff-toolbar">
          <div className="udiff-stats mono">
            <span className="udiff-label">DIFF${props.language ? ` · ${props.language.toUpperCase()}` : ''}</span>
            <span className="udiff-stat-add">+${addCount}</span>
            <span className="udiff-stat-del">−${delCount}</span>
          </div>
          <div className="udiff-actions">
          ${props.allowSplit && html`<button type="button" className="rich-code-btn"
            aria-pressed=${split} onClick=${() => setSplit(!split)}>나란히 보기</button>`}
            <button
              type="button"
              className=${`rich-code-btn${wrapped ? ' is-active' : ''}`}
              aria-pressed=${wrapped ? 'true' : 'false'}
              data-testid="udiff-wrap-btn"
              onClick=${() => setWrapped(!wrapped)}
            >
              줄바꿈
            </button>
            <button
              type="button"
              className="rich-code-btn"
              data-testid="udiff-copy-btn"
              onClick=${async () => {
                if (await copyToClipboard(props.diffText)) {
                  if (!mountedRef.current) return
                  setCopied(true)
                  if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
                  copyTimerRef.current = setTimeout(() => {
                    copyTimerRef.current = null
                    if (mountedRef.current) setCopied(false)
                  }, 1500)
                }
              }}
            >
              ${copied ? '복사됨' : 'Diff 복사'}
            </button>
          </div>
        </div>
      `}
      <pre
        className="udiff-pre mono"
        data-testid=${props.testId}
        tabIndex=${0}
        role="region"
        aria-label="변경 내역"
      >
        ${props.allowSplit && split ? html`<span className="udiff-pairing">
          <span className="udiff-pair udiff-pair-label"><span>변경 전</span><span>변경 후</span></span>
          ${splitRows(rows).map(({ before, after, both }, i) => both !== undefined
            ? html`<span key=${i} className="udiff-shared" data-kind=${rows[both]!.kind}>${rows[both]!.text}</span>`
            : html`<span key=${i} className="udiff-pair">${side(before, 'oldLine')}${side(after, 'newLine')}</span>`)}
        </span>` : rows.map((row, idx) => {
          return html`
            <span key=${idx} className="udiff-row" data-kind=${row.kind}>
              <span className="udiff-gutter udiff-gutter--old" aria-hidden="true">${row.oldLine ?? ''}</span>
              <span className="udiff-gutter udiff-gutter--new" aria-hidden="true">${row.newLine ?? ''}</span>
              <span className="udiff-code">${codeLineContent(tokens, idx, row.text)}</span>
            </span>
          `
        })}
        ${truncated && html`
          <span className="udiff-truncated">
            … (${allRows.length - (props.maxLines ?? 0)}줄 생략 · [⤢] 전체 보기 클릭)
          </span>
        `}
      </pre>
    </div>
  `
}
