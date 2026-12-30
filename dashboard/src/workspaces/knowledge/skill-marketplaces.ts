import { useCallback, useEffect, useRef, useState } from 'react'
import { CheckCircle2, CircleAlert } from 'lucide-react'
import { html } from '../../lib/html'
import { authSession, isEpochCurrent } from '../../core'
import { canManageWorkspaceContent } from '../../core/auth'
import { listMarkets, saveMarket, type Change, type Inventory, type Location, type Receipt } from './skill-marketplace-api'
import { marketWork, type MarketDraft } from './skill-marketplace-session'
import { MarketEditor } from './skill-marketplace-editor'
import { MarketDialog } from './skill-marketplace-dialog'
import { identity, MarketSources, SourceForm, type Source } from './skill-marketplace-sources'
import './skill-marketplaces.css'

export interface MarketplaceProps {
  readonly epoch: number
  readonly refreshSkills: () => void
}

type Reload = { readonly focus?: string }
type Move = { kind: 'refresh' } | { kind: 'source'; source: Source | null } | { kind: 'path'; source: Source }

function receiptNote(change: Change, receipt: Receipt) {
  const counts = receipt.published
  const action = change.action === 'remove' ? '등록을 해제했습니다.' : '설정을 저장했습니다.'
  const detail = !counts || change.action === 'remove' || !change.plugins.length ? [] : [
    `스킬 ${counts.active}개 사용 가능`,
    counts.shadowed ? `기존 이름과 중복 ${counts.shadowed}개` : '',
    counts.rejected ? `문서 오류 ${counts.rejected}개` : '',
    counts.unavailable ? `읽지 못한 경로 ${counts.unavailable}개` : '',
  ].filter(Boolean)
  return {
    text: [action, detail.join(' · '), ...receipt.warnings].filter(Boolean).join(' '),
    warn: !!(receipt.warnings.length || counts?.rejected || counts?.unavailable || counts?.shadowed),
  }
}

export function SkillMarketplaces({ epoch, refreshSkills }: MarketplaceProps) {
  const section = useRef<HTMLElement>(null)
  const [inventory, setInventory] = useState<Inventory | null>(null)
  const [source, setSource] = useState<Source | null>(null)
  const [initial, setInitial] = useState<Location>()
  const [request, setRequest] = useState<Reload>({})
  const [move, setMove] = useState<Move | null>(null)
  const [readError, setReadError] = useState('')
  const [notice, setNotice] = useState<ReturnType<typeof receiptNote> | null>(null)
  const current = useCallback(() =>
    isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek()), [epoch])

  const work = marketWork.value
  const draft = 'draft' in work ? work.draft : null
  const busy = work.kind === 'saving'
  const completed = work.kind === 'saved' ? work : null
  const stale = draft && inventory && draft.revision !== inventory.revision
  const error = readError || (work.kind === 'failed' ? work.message
    : stale ? '편집 중에 설정이 바뀌었습니다. 다시 불러온 뒤 선택을 확인하세요.' : '')

  // Keep focus before disabling the editor or removing the retry button.
  // After a slow request, respect any move outside the marketplace.
  const holdFocus = useCallback(() => {
    if (section.current?.contains(document.activeElement)) section.current.focus({ preventScroll: true })
  }, [])

  useEffect(() => {
    // A save may finish while another workspace is open. Consume its receipt
    // exactly once, including when returning before the response arrives.
    if (completed) {
      if (marketWork.peek() !== completed || !current()) return
      holdFocus()
      setInventory(null)
      setNotice(receiptNote(completed.change, completed.receipt))
      setRequest({ focus: identity(completed.source) })
      marketWork.value = { kind: 'idle' }
      return
    }
    const visit = new AbortController()
    holdFocus()
    setInventory(null)
    setReadError('')
    void listMarkets(visit.signal).then(result => {
      if (visit.signal.aborted || !current()) return
      if (!result.ok) return setReadError(result.error.message)
      const { registered, discovered } = result.value
      const items = [...registered, ...discovered]
      const held = marketWork.peek()
      const resume = held.kind === 'editing' ? held.draft.source : 'source' in held ? held.source : null
      setSource(resume ?? items.find(item => identity(item) === request.focus) ?? items[0] ?? null)
      setInventory(result.value)
    })
    return () => visit.abort()
  }, [completed, current, holdFocus, request])

  function navigate(next: Move) {
    if (next.kind === 'refresh') holdFocus()
    marketWork.value = { kind: 'idle' }
    setNotice(null)
    setMove(null)
    setInitial(next.kind === 'path' ? next.source : undefined)
    if (next.kind === 'refresh') setRequest({ focus: source ? identity(source) : undefined })
    else setSource(next.kind === 'path' ? null : next.source)
  }

  function requestMove(next: Move) {
    if (busy || (next.kind === 'source' && source && next.source && identity(next.source) === identity(source))) return
    if (draft) setMove(next)
    else navigate(next)
  }

  function edit(next: Pick<MarketDraft, 'id' | 'chosen'> | null) {
    if (!current() || !source || !inventory || marketWork.peek().kind === 'saving') return
    setNotice(null)
    marketWork.value = next
      ? { kind: 'editing', draft: { source, revision: draft?.revision ?? inventory.revision, ...next } }
      : { kind: 'idle' }
    if (!next && stale) setRequest({ focus: identity(source) })
  }

  async function save(change: Change) {
    if (!source || !inventory || !current() || marketWork.peek().kind === 'saving') return
    holdFocus()
    const pending = { kind: 'saving', source, draft } as const
    marketWork.value = pending
    setNotice(null)
    const result = await saveMarket(draft?.revision ?? inventory.revision, change)
    if (marketWork.peek() !== pending) return
    if (!current()) {
      marketWork.value = { kind: 'idle' }
      return
    }
    if (!result.ok) {
      const message = result.error.kind === 'conflict_cas'
        ? '설정이 변경되었습니다. 다시 불러온 뒤 선택을 확인하세요.' : result.error.message
      marketWork.value = { kind: 'failed', source, draft, message }
      return
    }
    marketWork.value = { kind: 'saved', source, change, receipt: result.value }
    refreshSkills()
  }

  return html`
    <section ref=${section} className="skill-marketplace" tabIndex=${-1} aria-label="스킬 마켓플레이스">
      ${notice && html`<div className=${notice.warn ? 'sm-issue' : 'sm-note'} role="status">
        <${notice.warn ? CircleAlert : CheckCircle2} size=${17} aria-hidden="true" />${notice.text}
      </div>`}
      ${error && html`<div className="sm-error" role="alert">${error}
        <button type="button" className="btn-ghost" disabled=${busy}
          onClick=${() => readError ? setRequest({}) : requestMove({ kind: 'refresh' })}>
          다시 불러오기
        </button>
      </div>`}
      ${inventory?.warnings.map(w => html`<div key=${w} className="sm-issue" role="alert">${w}</div>`)}
      ${!inventory && !error && html`<p role="status">서버의 출처를 확인하고 있습니다.</p>`}
      ${inventory && html`<div className="sm-layout">
        <${MarketSources} inventory=${inventory} active=${source} busy=${busy}
          pick=${(next: Source | null) => requestMove({ kind: 'source', source: next })}
          refresh=${() => requestMove({ kind: 'refresh' })} />
        <div className="sm-detail">
          ${source
            ? html`<${MarketEditor} key=${identity(source)} source=${source} current=${current}
                busy=${busy} save=${save} draft=${draft} edit=${edit}
                editPath=${() => requestMove({ kind: 'path', source })} />`
            : html`<${SourceForm} initial=${initial} inspect=${(location: Location) =>
                navigate({ kind: 'source', source: inventory.registered.find(m =>
                  identity(m) === identity(location)) ?? location })} />`}
        </div>
      </div>`}
      ${move && html`
        <${MarketDialog} title="저장하지 않은 변경이 있습니다" close=${() => setMove(null)}
          returnTo=${move.kind === 'refresh' ? section : undefined}>
          <p>계속하면 이 출처에서 변경한 선택과 출처 ID를 버립니다.</p>
          <div className="sm-dialog-actions">
            <button type="button" className="btn-ghost" onClick=${() => setMove(null)}>계속 편집</button>
            <button type="button" className="btn-ghost sm-remove" onClick=${() => navigate(move)}>변경 버리기</button>
          </div>
        <//>
      `}
    </section>
  `
}
