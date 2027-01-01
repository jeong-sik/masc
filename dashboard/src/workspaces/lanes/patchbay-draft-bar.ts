/** A patch-wide summary stays in reach when the header and the selected
 * connection scroll away. The rack still owns every write and permission. */
import { useLayoutEffect, useMemo, useRef, type ReactNode, type Ref } from 'react'
import { html } from '../../lib/html'
import {
  memberKey, receiverLabel, wakeModeText, type PatchbayCable, type PatchbayPatch, type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { currentPatchEdit } from './patchbay-edit-rights'
import { SaveButton, type SaveButtonProps } from './patchbay-header-buttons'
import { changedSettings, connectionEdits, type CableEdit } from './patchbay-revisions'
import './patchbay-draft-bar.css'

interface Props {
  readonly draft: PatchbayPatch
  readonly stored: PatchbayPatch | null
  readonly isNew: boolean
  readonly refreshCount: number
  readonly save: SaveButtonProps
  readonly review: ReactNode
  readonly groups: ReadonlyMap<string, string>
  readonly utilities: ReadonlyMap<string, PatchbayUtility>
  readonly undo: { readonly cable: PatchbayCable; readonly button: Ref<HTMLButtonElement>; readonly restore: () => void } | null
  readonly feedback: ReactNode
  readonly recovery: ReactNode
}

// The persistent surface names the options, never a raw filter or a Slack recipient list.
function changedOptions({ before, after }: CableEdit): string {
  const labels = []
  if (before.wake !== after.wake) labels.push(`${wakeModeText(before.wake)} → ${wakeModeText(after.wake)}`)
  if (before.whenFilter !== after.whenFilter) labels.push('필터')
  if (before.gate !== after.gate) labels.push('통과 조건')
  if (before.excludeActor !== after.excludeActor) labels.push('작성자 본인 제외')
  if (memberKey(before) !== memberKey(after)) labels.push('받을 구성원')
  if ((before.review ?? null) !== (after.review ?? null)) labels.push('검토자')
  if ((before.judge ?? null) !== (after.judge ?? null)) labels.push('심판')
  return labels.join(' · ')
}

function draftSummary(draft: PatchbayPatch, stored: PatchbayPatch | null, isNew: boolean) {
  if (isNew) return { connections: draft.cables, counts: draft.cables.length ? `연결 ${draft.cables.length}개 추가` : '연결 없음' }
  if (!stored || !currentPatchEdit(draft, false, stored)) return { counts: '원본 버전 확인 필요' }
  const { added, modified, removed } = connectionEdits(stored, draft)
  const settings = changedSettings(stored, draft)
  const counts = []
  if (added.length) counts.push(`추가 ${added.length}`)
  if (modified.length) counts.push(`수정 ${modified.length}`)
  if (removed.length) counts.push(`제거 ${removed.length}`)
  const only = modified.length === 1 && !added.length && !removed.length ? modified[0] : undefined
  if (!counts.length) {
    if (stored.cables.some((c, i) => c.id !== draft.cables[i]?.id)) settings.push('연결 순서')
    return { counts: settings.length ? settings.join(' · ') + ' 변경' : '패치 변경' }
  }
  return {
    connections: [...modified.map(item => item.after), ...added, ...removed],
    counts: `연결 ${counts.join(' · ')}`,
    detail: [only && changedOptions(only), ...settings].filter(Boolean).join(' · '),
  }
}

export function DraftBar({ draft, stored, isNew, refreshCount, save, review, groups, utilities, undo, feedback, recovery }: Props) {
  const bar = useRef<HTMLElement>(null)
  const { counts, detail, connections } = useMemo(() => draftSummary(draft, stored, isNew), [draft, stored, isNew])
  const removed = undo && receiverLabel(undo.cable, groups, utilities)
  const targets = useMemo(() => [...new Set(connections?.map(c => receiverLabel(c, groups, utilities)))],
    [connections, groups, utilities])
  useLayoutEffect(() => {
    const node = bar.current
    const rack = node?.parentElement
    if (!node || !rack) return
    const measure = () => rack.style.setProperty('--pb-draft-height', `${node.offsetHeight}px`)
    measure()
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(measure)
    observer?.observe(node)
    return () => {
      observer?.disconnect()
      rack.style.removeProperty('--pb-draft-height')
    }
  }, [])
  if (recovery) return html`
    <section className="pb-draft-bar" aria-label="저장본 변경" ref=${bar} data-testid="pb-draft-bar">
      ${recovery}
    </section>
  `
  const title = draft.name && draft.name !== draft.id ? `${draft.name} · ${draft.id}` : draft.id
  return html`
    <section className="pb-draft-bar" aria-label="패치 변경 사항" ref=${bar} data-testid="pb-draft-bar">
      ${feedback}
      ${undo && html`
        <div className="pb-draft-unplug">
          <span title=${removed}>${removed} 연결 해제</span>
          <button type="button" className="pb-btn pb-btn--sm" data-testid="pb-undo-unplug" ref=${undo.button}
            onClick=${undo.restore}>해제 취소</button>
        </div>
      `}
      <div className="pb-draft-layout">
        <div className="pb-draft-title">
          <span className="pb-draft-state">${save.saving ? '저장 중' : isNew ? '새 패치' : '저장 전'}</span>
          <strong title=${title}>${title}</strong>
          <span className="pb-draft-power" data-enabled=${draft.enabled}>
            ${draft.enabled ? '저장 시 켜짐' : '저장 시 꺼짐'}
          </span>
        </div>
        <div className="pb-draft-summary" role="status" aria-atomic="true">
          ${refreshCount > 0 && html`<span data-testid="pb-draft-refreshed">목록 갱신 ${refreshCount}회 · 편집 유지</span>`}
          <span className="pb-draft-counts">${counts}</span>
          ${targets.length > 0 && html`<strong className="pb-draft-receivers" title=${targets.join(', ')}
            data-testid="pb-draft-receivers">${targets.join(', ')}</strong>`}
          ${detail && html`<span className="pb-draft-detail" title=${detail}>${detail}</span>`}
        </div>
        <div className="pb-draft-actions">
          ${review}
          <${SaveButton} ...${save} />
        </div>
      </div>
    </section>
  `
}
