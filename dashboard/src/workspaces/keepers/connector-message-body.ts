import { useId, useMemo, useState } from 'react'
import { ArrowUpRight, ChartNoAxesCombined, Image as ImageIcon, Table2 } from 'lucide-react'
import { html } from '../../lib/html'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import { StructuredChartView } from '../../components/common/structured-chart'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { Clamped } from './connector-clamp'
import { ConnectorCode } from './connector-prose'
import type { ReceiptBlock, ReceiptTable } from './connector-message-data'
import type { ChatMessage } from './external-activity'
import type { ChatChartBlock } from '../../types/core'
import './connector-message-body.css'

type Row = { readonly index: number }
interface Column extends DataTableColumn<Row> {
  readonly accessor: (row: Row) => string | number | undefined
}

// Both declared numbers and a reader-selected text column use this grammar.
// Display and search always use the original spelling.
function numberKey(value: string): number | undefined {
  const parts = /^([+-]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?(?:[eE][+-]?\d+)?)(%?)$/.exec(value.trim())
  if (!parts) return undefined
  const n = Number(parts[1]!.replaceAll(',', ''))
  if (!Number.isFinite(n) || Math.abs(n) > Number.MAX_SAFE_INTEGER) return undefined
  return parts[2] ? n / 100 : n
}

function numericColumn(table: ReceiptTable, index: number): boolean {
  let filled = false
  for (const row of table.rows) {
    const cell = row[index]
    if (!cell?.value.trim()) continue
    if (!cell.numeric || numberKey(cell.value) === undefined) return false
    filled = true
  }
  return filled
}

function numericOrder(accessor: Column['accessor']) {
  return {
    numeric: true, sortUndefined: 'last' as const,
    sortValue: (row: Row) => {
      const value = accessor(row)
      return typeof value === 'string' ? numberKey(value) : value
    },
  }
}

function column(
  id: number, header: string, numeric: boolean, accessor: Column['accessor'],
  muted?: (row: Row) => boolean | undefined, headerMuted = false,
): Column {
  return {
    id: String(id), header, headerMuted, sortable: true, numeric, accessor,
    cell: row => html`<bdi className=${muted?.(row) ? 'ct-cell-muted' : undefined}>${accessor(row)}</bdi>`,
    ...(numeric && numericOrder(accessor)),
  }
}

// A short series stays short. Only the table's visible rows need cells.
function tableData(block: ChatChartBlock | ReceiptTable) {
  const count = block.t === 'table' ? block.rows.length
    : block.series.reduce((n, series) => Math.max(n, series.values.length), 0)
  const rows = Array.from({ length: count }, (_, index) => ({ index }))
  const columns = block.t === 'table'
    ? block.head.map((header, i) => column(i, header.value, numericColumn(block, i),
        row => block.rows[row.index]?.[i]?.value, row => block.rows[row.index]?.[i]?.muted, header.muted))
    : [
        column(0, block.xLabel || '항목', false, row => block.labels?.[row.index] ?? `#${row.index + 1}`),
        ...block.series.map((s, i) => column(i + 1, s.label, true, row => s.values[row.index])),
      ]
  return { rows, columns }
}

function Table({ block, title }: { block: ReceiptTable | ChatChartBlock; title: string }) {
  const [query, setQuery] = useState('')
  const [choice, setChoice] = useState<Pick<Column, 'id' | 'header'>>()
  const hint = useId()
  const { rows, columns } = useMemo(() => tableData(block), [block])
  const textColumns = block.t === 'table' ? columns.filter(col => !col.numeric) : []
  const chosen = textColumns.find(col => col.id === choice?.id && col.header === choice.header)
  const ordered = useMemo(() => chosen
    ? columns.map(col => col === chosen ? { ...col, ...numericOrder(col.accessor) } : col)
    : columns, [columns, chosen])
  const visible = useMemo(() => {
    const needle = query.trim().toLowerCase()
    return needle ? rows.filter(row => columns.some(col => String(col.accessor(row) ?? '').toLowerCase().includes(needle))) : rows
  }, [rows, columns, query])
  return html`<section className="ct-data" aria-label=${title}>
    <div className="ct-data-tools">
      <span aria-live="polite">${query.trim() && visible.length + ' / '}${rows.length}행 · ${columns.length}열</span>
      <input type="search" aria-label=${title + '에서 찾기'} placeholder="표에서 찾기" value=${query}
        onInput=${(e: { currentTarget: HTMLInputElement }) => setQuery(e.currentTarget.value)} />
      ${textColumns.length > 0 && html`<label className="ct-number-order">
        숫자 정렬
        <select className="ap-select" aria-label=${title + ' 숫자 정렬 열'} aria-describedby=${hint}
          value=${chosen?.id ?? ''} onChange=${(e: { currentTarget: HTMLSelectElement }) => {
            const next = textColumns.find(col => col.id === e.currentTarget.value)
            setChoice(next && { id: next.id, header: next.header })
          }}>
          <option value="">원래 형식</option>
          ${textColumns.map(col => html`<option key=${col.id} value=${col.id}>${Number(col.id) + 1}열 · ${col.header}</option>`)}
        </select>
      </label>`}
      ${textColumns.length > 0 && html`<small id=${hint} className="ct-number-rule" hidden=${!chosen}>
        천 단위는 쉼표, 소수점은 마침표로 씁니다. 1,200.5와 15%(0.15), 2e3(2,000)을 지원합니다.
        빈칸과 숫자로 읽을 수 없는 값은 끝에 표시합니다.
      </small>`}
    </div>
    <${DataTable} key=${chosen?.id ?? 'original'} initialSort=${chosen && { id: chosen.id }}
      data=${visible} columns=${ordered} caption=${title}
      className="connector-grid" maxHeight="min(45dvh, 25rem)" emptyLabel="일치하는 행이 없습니다" />
  </section>`
}

function Plot({ block }: { block: ChatChartBlock }) {
  const [table, setTable] = useState(false)
  const title = block.title || '차트'
  return html`<figure className="ct-plot" aria-label=${title}>
    <div className="ct-plot-tools" role="group" aria-label=${title + ' 표시'}>
      <button type="button" aria-pressed=${!table} onClick=${() => setTable(false)}>
        <${ChartNoAxesCombined} size=${14} aria-hidden="true" /> 그래프
      </button>
      <button type="button" aria-pressed=${table} onClick=${() => setTable(true)}>
        <${Table2} size=${14} aria-hidden="true" /> 원본 값
      </button>
    </div>
    ${table ? html`<figcaption>${title}</figcaption><${Table} block=${block} title=${title + ' 원본 값'} />`
      : html`<${StructuredChartView} block=${block} />`}
  </figure>`
}

function Picture({ url, label }: { url: string; label: string }) {
  const [visible, setVisible] = useState(false)
  const [failed, setFailed] = useState(false)
  const target = useId()
  const host = new URL(url).hostname
  return html`<div className="ct-picture">
    <button type="button" onClick=${() => setVisible(v => !v)} aria-expanded=${visible} aria-controls=${target}>
      <${ImageIcon} size=${14} aria-hidden="true" />
      ${visible ? '이미지 접기' : '외부 이미지 보기'} · <bdi>${host}</bdi>
    </button>
    <div id=${target}>
      ${visible && !failed && html`<img referrerPolicy="no-referrer" loading="lazy" src=${url} alt=${label}
        onError=${() => setFailed(true)} />`}
      ${visible && failed && html`<span role="status">이미지를 불러오지 못했습니다.</span>`}
    </div>
    <a href=${url} target="_blank" rel="noreferrer noopener"><bdi>${label}</bdi> ↗</a>
  </div>`
}

const calloutLabels = { info: '참고', warn: '주의', bad: '경고' } as const

function Display({ block }: { block: ReceiptBlock }) {
  switch (block.t) {
    case 'chart': return html`<${Plot} block=${block} />`
    case 'table': return html`<${Table} block=${block} title="메시지 표" />`
    case 'link': return html`<a className="ct-source" href=${block.url} target="_blank" rel="noopener noreferrer">
      <bdi>${block.label}</bdi> <${ArrowUpRight} size=${14} aria-hidden="true" /></a>`
    // Viewing a remote picture applies only to this exact URL.
    case 'image': return html`<${Picture} key=${block.url} url=${block.url} label=${block.label} />`
    case 'ul': return html`<ul className="ct-bullets">
      ${block.items.map((item, i) => html`<li key=${i} dir="auto">${item}</li>`)}
    </ul>`
    case 'callout': return html`<div className="ct-callout" role="note" data-tone=${block.severity ?? undefined}>
      ${block.severity && html`<strong>${calloutLabels[block.severity]}</strong>`}
      <p dir="auto">${block.text}</p>
    </div>`
    case 'h4': return html`<h4 dir="auto">${block.text}</h4>`
    case 'p': return html`<p dir="auto">${block.text}</p>`
    case 'code': return html`<${ConnectorCode} source=${block.text} language=${block.label} />`
  }
}

type Shown = Extract<ChatMessage, { status: 'shown' }>

export function MessageBody({ message, author, compact, open, toggle }: {
  message: Shown; author: string | null; compact: boolean; open: boolean; toggle: () => void
}) {
  const target = useId()
  const visible = !compact || open
  const preview = html`<bdi>${message.text}${message.truncated && '…'}</bdi>`
  const hasFiles = message.media?.length || message.unavailableMedia?.length
  const counts = [message.blocks?.some(b => b.t === 'chart') && '차트',
    message.blocks?.some(b => b.t === 'table') && '표', hasFiles && '첨부']
    .filter(Boolean).join(' · ')
  return html`<div className="ct-document">
    <div className="ct-document-head">
      ${author && html`<strong title=${message.authorId ?? undefined}><bdi>${author}</bdi></strong>`}
      ${compact && html`<button type="button" aria-expanded=${open} aria-controls=${target} onClick=${toggle}>
        ${counts || '메시지'} ${open ? '접기' : '보기'}
      </button>`}
    </div>
    ${message.text && (!visible
      ? html`<${Clamped} as="p" className="ct-message">${preview}<//>`
      : message.blocks?.length
        ? html`<details><summary>메시지 미리보기</summary><p>${preview}</p></details>`
        : html`<p>${preview}</p>`)}
    ${!!message.unavailableMedia?.length && html`
      <ul className="ct-files" aria-label="열 수 없는 첨부 파일">
        ${message.unavailableMedia.map((file, index) => html`
          <li key=${index} className="ct-file">
            <bdi>${file.name || '이름 없는 파일'}</bdi>
            <small>${file.status === 'read_failed' ? '지금 읽을 수 없음' : '파일을 열 수 없음'}</small>
          </li>`)}
      </ul>`}
    <div id=${target} hidden=${!visible}>
      ${visible && message.blocks?.map((b, index) =>
        html`<${Display} key=${index} block=${b} />`)}
      ${visible && !!message.media?.length &&
        html`<${AttachmentGallery} compact attachments=${message.media} />`}
    </div>
  </div>`
}
