import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { IDE_MEMO_KIND_LABELS, type DiffIdeMemo } from '../../lib/ide-memo'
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

export interface DiffLineSelection {
  readonly rowIndex: number
  readonly diffKind: UnifiedDiffLineKind
  readonly oldLine: number | null
  readonly newLine: number | null
  readonly text: string
}

const EMPTY_DIFF_ROW_SET: ReadonlySet<number> = new Set()

function isSelectableDiffRow(row: UnifiedDiffRow): boolean {
  return row.kind !== 'hunk' && (row.oldLine !== null || row.newLine !== null)
}

function diffRowShortLabel(row: UnifiedDiffRow): string {
  if (row.newLine !== null && row.oldLine === null) return `+L${row.newLine}`
  if (row.oldLine !== null && row.newLine === null) return `-L${row.oldLine}`
  if (row.newLine !== null) return `L${row.newLine}`
  if (row.oldLine !== null) return `L${row.oldLine}`
  return '?'
}

function summarizeDiffRowLabels(labels: readonly string[]): string {
  if (labels.length <= 4) return labels.join(', ')
  return `${labels.slice(0, 4).join(', ')} 외 ${labels.length - 4}`
}

export function UnifiedDiffView(props: {
  readonly diffText: string
  /** Optional caller-defined identity (e.g. path + comparison) so switching between
   *  identical diffs clears transient row selection, `✓`, and memo jumps. */
  readonly scopeKey?: string
  readonly maxLines?: number
  readonly testId?: string
  readonly padding?: string
  readonly emptyLabel?: string
  readonly inline?: boolean
  readonly language?: string
  readonly showToolbar?: boolean
  readonly allowSplit?: boolean
  readonly ideMemos?: ReadonlyMap<number, DiffIdeMemo>
  readonly onMemoSteer?: (entry: DiffIdeMemo) => void
  readonly onLineSteer?: (selection: DiffLineSelection) => void
  readonly onBatchLinesSteer?: (selections: readonly DiffLineSelection[]) => void
  readonly steerReadOnlyNotice?: string | null
}) {
  const { split, setSplit, wrapped, setWrapped } = useDiffLayout()
  const [copied, setCopied] = useState(false)
  const effectiveScopeKey = props.scopeKey ?? props.diffText
  const [memoJump, setMemoJump] = useState<{
    readonly scopeKey: string
    readonly diffText: string
    readonly rowIndex: number
    readonly seq: number
  } | null>(null)
  const [rowSelection, setRowSelection] = useState<{
    readonly scopeKey: string
    readonly diffText: string
    readonly rows: ReadonlySet<number>
    readonly anchorRow: number | null
  } | null>(null)
  const [recentAddedRow, setRecentAddedRow] = useState<{
    readonly scopeKey: string
    readonly diffText: string
    readonly rowIndex: number
  } | null>(null)
  const activeMemoJump =
    memoJump !== null && memoJump.scopeKey === effectiveScopeKey && memoJump.diffText === props.diffText
      ? memoJump
      : null
  const activeAddedRow =
    recentAddedRow !== null && recentAddedRow.scopeKey === effectiveScopeKey && recentAddedRow.diffText === props.diffText
      ? recentAddedRow.rowIndex
      : null
  const selectedRows: ReadonlySet<number> =
    rowSelection !== null && rowSelection.scopeKey === effectiveScopeKey && rowSelection.diffText === props.diffText
      ? rowSelection.rows
      : EMPTY_DIFF_ROW_SET
  const canLineSteer = !props.inline && (props.onLineSteer !== undefined || props.onBatchLinesSteer !== undefined)
  const mountedRef = useRef(true)
  const preRef = useRef<HTMLPreElement>(null)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const addedTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const prevScopeRef = useRef({ scopeKey: effectiveScopeKey, diffText: props.diffText })

  useEffect(() => {
    const prev = prevScopeRef.current
    if (prev.scopeKey === effectiveScopeKey && prev.diffText === props.diffText) {
      return
    }
    prevScopeRef.current = { scopeKey: effectiveScopeKey, diffText: props.diffText }
    if (addedTimerRef.current !== null) {
      clearTimeout(addedTimerRef.current)
      addedTimerRef.current = null
    }
    setRowSelection(null)
    setRecentAddedRow(null)
    setMemoJump(null)
  }, [effectiveScopeKey, props.diffText])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
      if (addedTimerRef.current !== null) {
        clearTimeout(addedTimerRef.current)
        addedTimerRef.current = null
      }
    }
  }, [])

  const markRowAdded = (rowIndex: number) => {
    setRecentAddedRow({ scopeKey: effectiveScopeKey, diffText: props.diffText, rowIndex })
    if (addedTimerRef.current !== null) clearTimeout(addedTimerRef.current)
    addedTimerRef.current = setTimeout(() => {
      addedTimerRef.current = null
      if (mountedRef.current) setRecentAddedRow(null)
    }, 1400)
  }

  useEffect(() => {
    if (activeMemoJump === null) return
    const row = preRef.current?.querySelector(`[data-diff-row="${activeMemoJump.rowIndex}"]`)
    if (row instanceof HTMLElement && typeof row.scrollIntoView === 'function') {
      row.scrollIntoView({ block: 'nearest' })
    }
  }, [activeMemoJump, split])

  const allRows = useMemo(() => (props.diffText ? parseUnifiedDiffRows(props.diffText) : []), [props.diffText])
  const truncated = props.maxLines !== undefined && allRows.length > props.maxLines
  const rows = useMemo(
    () => (truncated ? allRows.slice(0, props.maxLines) : allRows),
    [allRows, truncated, props.maxLines],
  )
  const memoEntries = useMemo(() => {
    if (!props.ideMemos || props.ideMemos.size === 0) return [] as readonly DiffIdeMemo[]
    const list: DiffIdeMemo[] = []
    for (const entry of props.ideMemos.values()) {
      if (entry.rowIndex >= 0 && entry.rowIndex < rows.length) list.push(entry)
    }
    list.sort((a, b) => a.rowIndex - b.rowIndex)
    return list
  }, [props.ideMemos, rows.length])

  const orderedSelectedRows = useMemo<readonly DiffLineSelection[]>(() => {
    if (selectedRows.size === 0) return []
    const indices = [...selectedRows].sort((a, b) => a - b)
    const list: DiffLineSelection[] = []
    for (const idx of indices) {
      const row = rows[idx]
      if (row && isSelectableDiffRow(row)) {
        list.push({
          rowIndex: idx,
          diffKind: row.kind,
          oldLine: row.oldLine,
          newLine: row.newLine,
          text: row.text,
        })
      }
    }
    return list
  }, [selectedRows, rows])

  const toggleRowSelection = (rowIndex: number, shiftKey: boolean) => {
    setRowSelection((cur) => {
      const sameScope = cur !== null && cur.scopeKey === effectiveScopeKey && cur.diffText === props.diffText
      const next = new Set<number>(sameScope ? cur.rows : [])
      const anchor = sameScope ? cur.anchorRow : null
      if (shiftKey && anchor !== null) {
        const lo = Math.max(0, Math.min(anchor, rowIndex))
        const hi = Math.min(rows.length - 1, Math.max(anchor, rowIndex))
        for (let idx = lo; idx <= hi; idx += 1) {
          const candidate = rows[idx]
          if (candidate && isSelectableDiffRow(candidate)) next.add(idx)
        }
      } else if (next.has(rowIndex)) {
        next.delete(rowIndex)
      } else {
        next.add(rowIndex)
      }
      return { scopeKey: effectiveScopeKey, diffText: props.diffText, rows: next, anchorRow: rowIndex }
    })
  }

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

  const renderInlineMemo = (entry: DiffIdeMemo | undefined) => {
    if (entry === undefined) return null
    return html`
      <span className="ide-memo-inline" data-testid="ide-memo-inline" data-ide-memo-kind=${entry.memo.kind}>
        <span className="ide-memo-badge" data-ide-memo-kind=${entry.memo.kind}>${IDE_MEMO_KIND_LABELS[entry.memo.kind]} · @${entry.memo.author}</span>
        ${props.onMemoSteer && html`
          <button
            type="button"
            className="ide-memo-steer-btn"
            data-testid="ide-memo-steer-btn"
            onClick=${(event: ReactMouseEvent) => {
              event.stopPropagation()
              props.onMemoSteer!(entry)
            }}
          >입력창에 메모 넣기</button>
        `}
      </span>
    `
  }

  const renderLineActions = (idx: number, row: UnifiedDiffRow) => {
    if (!canLineSteer) return null
    if (!isSelectableDiffRow(row)) return html`<span className="ide-line-actions" aria-hidden="true" />`
    const isSelected = selectedRows.has(idx)
    const label = diffRowShortLabel(row)
    const selectionPayload = (): DiffLineSelection => ({
      rowIndex: idx,
      diffKind: row.kind,
      oldLine: row.oldLine,
      newLine: row.newLine,
      text: row.text,
    })
    return html`
      <span className="ide-line-actions">
        ${props.onBatchLinesSteer && html`
          <button
            type="button"
            className=${`ide-line-select-btn${isSelected ? ' is-selected' : ''}`}
            aria-pressed=${isSelected ? 'true' : 'false'}
            aria-label=${`변경 ${label} 일괄 선택`}
            title=${`${label} 선택 (Shift+클릭 범위 선택)`}
            data-testid="diff-line-select-btn"
            data-diff-select-row=${idx}
            onClick=${(event: ReactMouseEvent) => {
              event.stopPropagation()
              toggleRowSelection(idx, event.shiftKey)
            }}
          >${isSelected ? '✓' : '·'}</button>
        `}
        ${props.onLineSteer && html`
          <button
            type="button"
            className=${`ide-line-steer-btn${activeAddedRow === idx ? ' is-added' : ''}`}
            data-added=${activeAddedRow === idx ? 'true' : undefined}
            aria-label=${`변경 ${label} 채팅 초안에 담기`}
            title=${activeAddedRow === idx ? `${label} 줄을 채팅 초안에 담았습니다` : `${label} 줄을 채팅 초안에 담기`}
            data-testid="diff-line-steer-btn"
            data-diff-steer-row=${idx}
            onClick=${(event: ReactMouseEvent) => {
              event.stopPropagation()
              props.onLineSteer!(selectionPayload())
              markRowAdded(idx)
            }}
          >${activeAddedRow === idx ? '✓' : '+'}</button>
        `}
      </span>
    `
  }

  const showToolbar = props.showToolbar ?? true
  const side = (index: number | undefined, which: 'oldLine' | 'newLine') => {
    if (index === undefined) return html`<span className="udiff-blank" />`
    const row = rows[index]!
    const entry = props.ideMemos?.get(index)
    // On mobile split view, CSS hides the second ctx cell (`newLine`), so place
    // ctx memos, line actions, and jump anchors on `oldLine` (visible on both desktop and mobile).
    const isActionSide = row.kind === 'add' ? which === 'newLine' : which === 'oldLine'
    const showMemoHere = entry !== undefined && isActionSide
    const showLineActionsHere = canLineSteer && isActionSide && isSelectableDiffRow(row)
    const isSelected = selectedRows.has(index)
    const isJumped = activeMemoJump?.rowIndex === index
    const cls = `udiff-row${entry !== undefined ? ' is-ide-memo' : ''}${isJumped ? ' is-memo-jumped' : ''}${showLineActionsHere ? ' has-line-steer' : ''}${isSelected ? ' is-line-selected' : ''}`
    return html`<span
      className=${cls}
      data-kind=${row.kind}
      data-diff-row=${showMemoHere || row.kind !== 'ctx' || which === 'oldLine' ? index : undefined}
      data-ide-memo-kind=${entry?.memo.kind}
    >
      <span className="udiff-gutter" aria-hidden="true">${row[which]}</span>
      ${showLineActionsHere && renderLineActions(index, row)}
      <span className="udiff-code">${codeLineContent(tokens, index, row.text)}</span>
      ${showMemoHere && renderInlineMemo(entry)}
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
      ${!canLineSteer && props.steerReadOnlyNotice && html`
        <div className="ide-steer-readonly-notice" role="status" data-testid="ide-steer-readonly-notice">
          ${props.steerReadOnlyNotice}
        </div>
      `}
      ${props.onBatchLinesSteer && orderedSelectedRows.length > 0 && html`
        <div className="ide-line-batch-bar" role="region" aria-label="선택한 변경 줄" data-testid="diff-line-batch-bar">
          <span className="ide-line-batch-summary mono">
            선택 ${orderedSelectedRows.length}줄 (${summarizeDiffRowLabels(orderedSelectedRows.map((s) => diffRowShortLabel(rows[s.rowIndex]!)))})
          </span>
          <div className="ide-line-batch-actions">
            <button
              type="button"
              className="ide-memo-steer-btn"
              data-testid="diff-line-batch-steer-btn"
              onClick=${() => {
                props.onBatchLinesSteer!(orderedSelectedRows)
                setRowSelection(null)
              }}
            >선택한 ${orderedSelectedRows.length}줄 초안에 담기</button>
            <button
              type="button"
              className="rich-code-btn"
              data-testid="diff-line-batch-clear-btn"
              onClick=${() => setRowSelection(null)}
            >선택 해제</button>
          </div>
        </div>
      `}
      ${memoEntries.length > 0 && html`
        <div className="ide-memo-bar" role="region" aria-label="변경 내역 메모" data-testid="ide-memo-bar">
          <span className="ide-memo-bar-label">메모 ${memoEntries.length}</span>
          ${memoEntries.map((entry) => {
            const lineLabel = entry.newLine !== null
              ? `L${entry.newLine}`
              : entry.oldLine !== null
                ? `-${entry.oldLine}`
                : `#${entry.rowIndex + 1}`
            return html`
              <button
                key=${entry.rowIndex}
                type="button"
                className="ide-memo-chip"
                data-ide-memo-kind=${entry.memo.kind}
                data-memo-row=${entry.rowIndex}
                title=${`${lineLabel} · ${IDE_MEMO_KIND_LABELS[entry.memo.kind]} · @${entry.memo.author}: ${entry.memo.text}`}
                onClick=${() => setMemoJump((cur) => ({ scopeKey: effectiveScopeKey, diffText: props.diffText, rowIndex: entry.rowIndex, seq: (cur?.seq ?? 0) + 1 }))}
              >${lineLabel} · ${IDE_MEMO_KIND_LABELS[entry.memo.kind]} · @${entry.memo.author}</button>
            `
          })}
        </div>
      `}
      <pre
        ref=${preRef}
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
          const entry = props.ideMemos?.get(idx)
          const isJumped = activeMemoJump?.rowIndex === idx
          const isSelected = selectedRows.has(idx)
          const showRowActions = canLineSteer && row.kind !== 'hunk'
          const cls = `udiff-row${entry !== undefined ? ' is-ide-memo' : ''}${isJumped ? ' is-memo-jumped' : ''}${showRowActions ? ' has-line-steer' : ''}${isSelected ? ' is-line-selected' : ''}`
          return html`
            <span
              key=${idx}
              className=${cls}
              data-kind=${row.kind}
              data-diff-row=${idx}
              data-ide-memo-kind=${entry?.memo.kind}
            >
              <span className="udiff-gutter udiff-gutter--old" aria-hidden="true">${row.oldLine ?? ''}</span>
              <span className="udiff-gutter udiff-gutter--new" aria-hidden="true">${row.newLine ?? ''}</span>
              ${showRowActions && renderLineActions(idx, row)}
              <span className="udiff-code">${codeLineContent(tokens, idx, row.text)}</span>
              ${renderInlineMemo(entry)}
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
