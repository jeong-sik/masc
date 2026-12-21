import { useId, useMemo, useState } from 'react'
import { ArrowUpRight, ChartNoAxesCombined, Image as ImageIcon, Table2 } from 'lucide-react'
import { html } from '../../lib/html'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import { StructuredChartView } from '../../components/common/structured-chart'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { ConnectorCode } from './connector-prose'
import type { ReceiptBlock, ReceiptCell, ReceiptTable } from './connector-message-data'
import type { ChatMessage } from './external-activity'
import type { ChatChartBlock } from '../../types/core'
import './connector-message-body.css'

type Cells = readonly ReceiptCell[]

function Table({ block, title }: { block: ReceiptTable; title: string }) {
  const [query, setQuery] = useState('')
  const cols = useMemo(() => block.head.map((header, i): DataTableColumn<Cells> => {
    const numeric = block.rows.length > 0 && block.rows.every(row => row[i]?.numeric)
    return {
      id: String(i), header, sortable: true, numeric, accessor: row => row[i]?.value,
      cell: row => html`<bdi>${row[i]?.value}</bdi>`,
      ...(numeric && { sortValue: (row: Cells) => {
        const n = Number(row[i]?.value)
        return Number.isFinite(n) ? n : undefined
      } }),
    }
  }), [block])
  const visible = useMemo(() => {
    const needle = query.trim().toLowerCase()
    return needle ? block.rows.filter(row => row.some(cell => cell.value.toLowerCase().includes(needle))) : block.rows
  }, [block.rows, query])
  return html`<section className="ct-data" aria-label=${title}>
    <div className="ct-data-tools">
      <span aria-live="polite">${query.trim() && visible.length + ' / '}${block.rows.length}행 · ${block.head.length}열</span>
      <input type="search" aria-label=${title + '에서 찾기'} placeholder="표에서 찾기" value=${query}
        onInput=${(e: { currentTarget: HTMLInputElement }) => setQuery(e.currentTarget.value)} />
    </div>
    <${DataTable} data=${visible} columns=${cols} caption=${title}
      className="connector-grid" maxHeight="min(45dvh, 25rem)" emptyLabel="일치하는 행이 없습니다" />
  </section>`
}

function valuesOf(block: ChatChartBlock): ReceiptTable {
  const columns = [block.xLabel || '항목', ...block.series.map(series => series.label)]
  const n = block.series.reduce((count, s) => Math.max(count, s.values.length), 0)
  return { t: 'table', head: columns, rows: Array.from({ length: n }, (_, i) => [
    { value: block.labels?.[i] ?? `#${i + 1}`, numeric: false },
    ...block.series.map(s => ({
      value: s.values[i] === undefined ? '' : String(s.values[i]), numeric: s.values[i] !== undefined,
    })),
  ]) }
}

function Plot({ block }: { block: ChatChartBlock }) {
  const [table, setTable] = useState(false)
  const data = useMemo(() => valuesOf(block), [block])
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
    ${table ? html`<figcaption>${title}</figcaption><${Table} block=${data} title=${title + ' 원본 값'} />`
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

function Display({ block }: { block: ReceiptBlock }) {
  switch (block.t) {
    case 'chart': return html`<${Plot} block=${block} />`
    case 'table': return html`<${Table} block=${block} title="메시지 표" />`
    case 'link': return html`<a className="ct-source" href=${block.url} target="_blank" rel="noopener noreferrer">
      <bdi>${block.label}</bdi> <${ArrowUpRight} size=${14} aria-hidden="true" /></a>`
    case 'image': return html`<${Picture} url=${block.url} label=${block.label} />`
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
  const counts = [message.blocks?.some(b => b.t === 'chart') && '차트',
    message.blocks?.some(b => b.t === 'table') && '표', message.media?.length && '첨부']
    .filter(Boolean).join(' · ')
  return html`<div className="ct-document">
    <div className="ct-document-head">
      ${author && html`<strong title=${message.authorId ?? undefined}><bdi>${author}</bdi></strong>`}
      ${compact && html`<button type="button" aria-expanded=${open} aria-controls=${target} onClick=${toggle}>
        ${counts || '메시지'} ${open ? '접기' : '보기'}
      </button>`}
    </div>
    ${!message.blocks?.length && message.text && html`<p dir="auto">${message.text}${message.truncated && '…'}</p>`}
    <div id=${target} hidden=${!visible}>
      ${visible && message.blocks?.map((b, index) =>
        html`<${Display} key=${index} block=${b} />`)}
      ${visible && !!message.media?.length &&
        html`<${AttachmentGallery} compact attachments=${message.media} />`}
    </div>
  </div>`
}
