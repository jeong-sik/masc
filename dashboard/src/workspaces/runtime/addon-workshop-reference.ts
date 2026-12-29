import { useEffect, useRef, useState } from 'react'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import type { Library } from './addon-library'
import { callOperator, currentAdmin } from './addon-operator'
import type { QuestionTarget } from './addon-workshop-request'
import { isServingWorker } from './types'

export const referenceSchema = 'masc.lane.workshop.reference.v1'
type Target = Pick<QuestionTarget, 'epoch' | 'instance'>
type Select = ((key: string) => void) | null
interface Props {
  target: Target
  library: Library
  entry: string
  select?: Select
  close: () => void
}
interface Document {
  body: string
  revised: string | null
  requires: string[]
  usedBy: string[]
}

export function mayRead(target: Target, library: Library) {
  return library.reader && sessionEpoch.value === target.epoch && canManageWorkspaceContent(authSession.value)
    && currentAdmin(target.epoch) && isServingWorker(target.instance)
}
function links(raw: unknown, library: Library): string[] {
  if (!Array.isArray(raw)) return []
  const names = new Map(library.items.map(i => [i.key, i.title]))
  return raw.flatMap(item => isRecord(item) && typeof item.key === 'string' && names.has(item.key)
    ? [names.get(item.key)!] : [])
}
async function loadReference({ target: { instance, epoch }, library, entry }: Props, signal: AbortSignal): Promise<Document | null> {
  const item = library.items.find(i => i.key === entry)
  if (!item?.href) return null
  const response = await callOperator(epoch, signal, { instance_id: instance.instance_id, expected_incarnation: instance.incarnation },
    { mode: 'invoke', arguments: { tool: 'workshop_reference_v1', arguments: { operation: 'read', origin: library.origin, key: entry } } })
  const r = response?.result
  if (response?.status !== 'confirmed' || !isRecord(r) || r.schema !== referenceSchema || r.key !== entry
    || r.origin !== library.origin || r.title !== item.title || typeof r.text !== 'string' || !r.text.trim()) return null
  return { body: r.text, revised: typeof r.revised === 'string' ? r.revised : null,
    requires: links(r.requires, library), usedBy: links(r.used_by, library) }
}

/** No embedded remote HTML or link targets. Only this public key is looked up. */
export function WorkshopReference(props: Props) {
  const { target: { epoch, instance }, entry, library } = props
  const item = library.items.find(i => i.key === entry)
  if (!item?.href || !mayRead(props.target, library)) return null
  const id = JSON.stringify([epoch, instance.instance_id, instance.incarnation, instance.run_id, library.origin, entry, item.title])
  return html`<${Article} key=${id} source=${props} title=${item.title} />`
}

function Article({ source, title }: { source: Props; title: string }) {
  const [result, set] = useState<Document | null | undefined>()
  const [reads, retry] = useState(0)
  const { target, entry, library, select, close } = source
  const heading = useRef<HTMLHeadingElement>(null)
  useEffect(() => {
    heading.current?.focus()
    const controller = new AbortController()
    const accept = (page: Document | null) => {
      if (!controller.signal.aborted && currentAdmin(target.epoch)) set(page)
    }
    void loadReference(source, controller.signal).then(accept, () => accept(null))
    return () => controller.abort()
  }, [reads])
  return html`<section className="lw-reference" aria-label=${title + ' 공개 문서'}>
    <div className="lw-row">
      <h3 ref=${heading} tabIndex=${-1}>${title}</h3>
      <button type="button" className="lw-link" onClick=${close}>본문 닫기</button>
    </div>
    ${result === undefined ? html`<p role="status">공개 문서를 읽고 있습니다…</p>`
      : result === null ? html`<div><span role="alert">본문을 확인하지 못했습니다. 문서가 바뀌었거나 서버에 연결할 수 없습니다.</span>
        <button type="button" className="lw-link" onClick=${() => { set(undefined); retry(n => n + 1) }}>다시 읽기</button></div>`
      : html`
        <small>${library.hostname} · 글만 보기${result.revised && ' · ' + result.revised}</small>
        <div className="lw-article" tabIndex=${0} aria-label="공개 문서 본문" role="region">${result.body}</div>
        ${result.requires.length > 0 && html`<p>먼저 알면 좋은 내용 · ${result.requires.join(' · ')}</p>`}
        ${result.usedBy.length > 0 && html`<p>이어서 볼 내용 · ${result.usedBy.join(' · ')}</p>`}
        ${select && html`<button className="btn-ghost" type="button" onClick=${() => select(entry)}>이 작품을 기준으로 질문 쓰기</button>`}
      `}
  </section>`
}
