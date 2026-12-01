import { html } from 'htm/preact'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { CodeToken } from './code-highlighter'
import { copyToClipboard } from './copyable-code'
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

const HUNK_HEADER_RE = /^@@\s+-(\d+)(?:,\d+)?\s+\+(\d+)(?:,\d+)?\s+@@/

/**
 * Parses unified diff text into rows with old/new line-number gutters derived
 * from `@@ -a,b +c,d @@` hunk headers.
 */
export function parseUnifiedDiffRows(diffText: string): readonly UnifiedDiffRow[] {
  const lines = diffText.replace(/\r\n/g, '\n').split('\n')
  const rows: UnifiedDiffRow[] = []
  let oldNum: number | null = null
  let newNum: number | null = null

  for (const line of lines) {
    const kind = classifyUnifiedDiffLine(line)
    if (kind === 'hunk') {
      const m = HUNK_HEADER_RE.exec(line)
      if (m) {
        oldNum = Number.parseInt(m[1]!, 10)
        newNum = Number.parseInt(m[2]!, 10)
      }
      rows.push({ kind, oldLine: null, newLine: null, text: line })
      continue
    }
    if (line.startsWith('+++') || line.startsWith('---')) {
      rows.push({ kind: 'ctx', oldLine: null, newLine: null, text: line })
      continue
    }
    if (kind === 'add') {
      rows.push({ kind, oldLine: null, newLine: newNum, text: line })
      if (newNum !== null) newNum += 1
      continue
    }
    if (kind === 'del') {
      rows.push({ kind, oldLine: oldNum, newLine: null, text: line })
      if (oldNum !== null) oldNum += 1
      continue
    }
    rows.push({ kind: 'ctx', oldLine: oldNum, newLine: newNum, text: line })
    if (oldNum !== null) oldNum += 1
    if (newNum !== null) newNum += 1
  }

  return rows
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
}) {
  const [wrapped, setWrapped] = useState(false)
  const [copied, setCopied] = useState(false)
  const [tokenRows, setTokenRows] = useState<readonly (readonly CodeToken[])[] | null>(null)
  const [tokenClasses, setTokenClasses] = useState<((kind: CodeToken['kind']) => string | null) | null>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  useEffect(() => {
    return () => {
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

  useEffect(() => {
    if (props.inline || !props.language || !props.diffText) {
      setTokenRows(null)
      return undefined
    }
    let active = true
    void import('./code-highlighter').then((mod) => {
      if (!active) return
      const parsed = mod.parseCodeLanguageTag(`diff:${props.language}`)
      if (!parsed) return
      const sliceText = rows.map((r) => r.text).join('\n')
      setTokenRows(mod.tokenizeCodeLines(sliceText, parsed))
      setTokenClasses(() => mod.tokenClassName)
    })
    return () => {
      active = false
    }
  }, [props.diffText, props.inline, props.language, rows])

  if (!props.diffText) {
    return props.inline
      ? html`<span class="kp-diff-line">${props.emptyLabel ?? '(변경 사항 없음)'}</span>`
      : html`<pre class="udiff-empty mono" data-testid=${props.testId}>${props.emptyLabel ?? '(변경 사항 없음)'}</pre>`
  }

  if (props.inline) {
    return html`${rows.map((row, i) =>
      html`<span key=${i} class="kp-diff-line" data-kind=${row.kind}>${row.text}</span>`,
    )}`
  }

  const showToolbar = props.showToolbar ?? true
  const addCount = allRows.filter((r) => r.kind === 'add').length
  const delCount = allRows.filter((r) => r.kind === 'del').length

  return html`
    <div class=${`udiff-shell${wrapped ? ' is-wrapped' : ''}`}>
      ${showToolbar && html`
        <div class="udiff-toolbar">
          <div class="udiff-stats mono">
            <span class="udiff-stat-badge">DIFF${props.language ? ` · ${props.language.toUpperCase()}` : ''}</span>
            <span class="udiff-stat-add">+${addCount}</span>
            <span class="udiff-stat-del">−${delCount}</span>
          </div>
          <div class="udiff-actions">
            <button
              type="button"
              class=${`rich-code-btn${wrapped ? ' is-active' : ''}`}
              aria-pressed=${wrapped ? 'true' : 'false'}
              data-testid="udiff-wrap-btn"
              onClick=${() => setWrapped((cur) => !cur)}
            >
              줄바꿈
            </button>
            <button
              type="button"
              class="rich-code-btn"
              data-testid="udiff-copy-btn"
              onClick=${async () => {
                if (await copyToClipboard(props.diffText)) {
                  setCopied(true)
                  if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
                  copyTimerRef.current = setTimeout(() => {
                    copyTimerRef.current = null
                    setCopied(false)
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
        class="udiff-pre mono"
        data-testid=${props.testId}
      >
        ${rows.map((row, idx) => {
          const tokens = tokenRows?.[idx]
          return html`
            <span key=${idx} class="udiff-row" data-kind=${row.kind}>
              <span class="udiff-gutter udiff-gutter--old" aria-hidden="true">${row.oldLine ?? ''}</span>
              <span class="udiff-gutter udiff-gutter--new" aria-hidden="true">${row.newLine ?? ''}</span>
              <span class="udiff-code">
                ${tokens && tokenClasses
                  ? tokens.map((tok, ti) => {
                      const cls = tokenClasses(tok.kind)
                      return cls ? html`<span key=${ti} class=${cls}>${tok.text}</span>` : tok.text
                    })
                  : row.text}
              </span>
            </span>
          `
        })}
        ${truncated && html`
          <span class="udiff-truncated">
            … (${allRows.length - (props.maxLines ?? 0)}줄 생략 · [⤢] 전체 보기 클릭)
          </span>
        `}
      </pre>
    </div>
  `
}
