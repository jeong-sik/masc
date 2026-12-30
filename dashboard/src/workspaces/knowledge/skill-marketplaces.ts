import { useCallback, useEffect, useRef, useState } from 'react'
import { CheckCircle2, CircleAlert } from 'lucide-react'
import { html } from '../../lib/html'
import { authSession, isEpochCurrent } from '../../core'
import { canManageWorkspaceContent } from '../../core/auth'
import { listMarkets, saveMarket, type Change, type Inventory, type Location, type Receipt } from './skill-marketplace-api'
import { MarketEditor } from './skill-marketplace-editor'
import { MarketDialog } from './skill-marketplace-dialog'
import { identity, MarketSources, SourceForm, type Source } from './skill-marketplace-sources'
import './skill-marketplaces.css'

export type MarketplaceActivity = 'idle' | 'dirty' | 'saving'
export interface MarketplaceProps {
  readonly epoch: number
  readonly refreshSkills: () => void
  readonly activity: (state: MarketplaceActivity) => void
  readonly leaveRequested: boolean
  readonly onLeave: (discard: boolean) => void
}

type Reload = { readonly focus?: string }
type Move = { kind: 'refresh' } | { kind: 'source'; source: Source | null }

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

export function SkillMarketplaces({ epoch, refreshSkills, activity, leaveRequested, onLeave }: MarketplaceProps) {
  const [inventory, setInventory] = useState<Inventory | null>(null)
  const [source, setSource] = useState<Source | null>(null)
  const [initial, setInitial] = useState<Location>()
  const [request, setRequest] = useState<Reload>({})
  const [dirty, setDirty] = useState(false)
  const [move, setMove] = useState<Move | null>(null)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState<ReturnType<typeof receiptNote> | null>(null)
  const [busy, setBusy] = useState(false)
  const alive = useRef(true)
  const pending = useRef(false)
  const current = useCallback(() =>
    isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek()), [epoch])

  useEffect(() => {
    alive.current = true
    return () => { alive.current = false }
  }, [])
  useEffect(() => {
    activity(busy ? 'saving' : dirty ? 'dirty' : 'idle')
  }, [busy, dirty, activity])
  useEffect(() => {
    const visit = new AbortController()
    setInventory(null)
    setDirty(false)
    setError('')
    void listMarkets(visit.signal).then(result => {
      if (visit.signal.aborted || !current()) return
      if (!result.ok) return setError(result.error.message)
      const { registered, discovered } = result.value
      const items = [...registered, ...discovered]
      setSource(items.find(item => identity(item) === request.focus) ?? items[0] ?? null)
      setInventory(result.value)
    })
    return () => visit.abort()
  }, [current, request])

  function navigate(next: Move) {
    setError('')
    setNotice(null)
    setMove(null)
    setDirty(false)
    setInitial(undefined)
    if (next.kind === 'refresh') setRequest({ focus: source ? identity(source) : undefined })
    else setSource(next.source)
  }

  function requestMove(next: Move) {
    if (busy || (next.kind === 'source' && source && next.source && identity(next.source) === identity(source))) return
    if (dirty) setMove(next)
    else navigate(next)
  }

  async function save(change: Change) {
    if (pending.current || !inventory || !current()) return
    pending.current = true
    setBusy(true)
    setNotice(null)
    setError('')
    const result = await saveMarket(inventory.revision, change)
    pending.current = false
    if (!current()) return
    if (result.ok) refreshSkills()
    if (!alive.current) return
    setBusy(false)
    if (!result.ok) {
      setError(result.error.kind === 'conflict_cas'
        ? '설정이 변경되었습니다. 다시 불러온 뒤 선택을 확인하세요.' : result.error.message)
      return
    }
    setNotice(receiptNote(change, result.value))
    setRequest({ focus: source ? identity(source) : undefined })
  }

  function cancelMove() {
    setMove(null)
    onLeave(false)
  }

  return html`
    <section className="skill-marketplace" aria-label="스킬 마켓플레이스">
      ${notice && html`<div className=${notice.warn ? 'sm-issue' : 'sm-note'} role="status">
        <${notice.warn ? CircleAlert : CheckCircle2} size=${17} aria-hidden="true" />${notice.text}
      </div>`}
      ${error && html`<div className="sm-error" role="alert">${error}
        <button type="button" className="btn-ghost" onClick=${() => requestMove({ kind: 'refresh' })}>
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
                busy=${busy} save=${save} dirty=${setDirty} editPath=${() => {
                  setInitial(source)
                  setSource(null)
                }} />`
            : html`<${SourceForm} initial=${initial} inspect=${(location: Location) =>
                navigate({ kind: 'source', source: inventory.registered.find(m =>
                  identity(m) === identity(location)) ?? location })} />`}
        </div>
      </div>`}
      ${(leaveRequested || move) && html`
        <${MarketDialog} title="저장하지 않은 변경이 있습니다" close=${cancelMove}>
          <p>계속하면 이 출처에서 변경한 선택과 출처 ID를 버립니다.</p>
          <div className="sm-dialog-actions">
            <button type="button" className="btn-ghost" onClick=${cancelMove}>계속 편집</button>
            <button type="button" className="btn-ghost sm-remove" onClick=${() => {
              if (leaveRequested) onLeave(true)
              else if (move) navigate(move)
            }}>변경 버리기</button>
          </div>
        <//>
      `}
    </section>
  `
}
