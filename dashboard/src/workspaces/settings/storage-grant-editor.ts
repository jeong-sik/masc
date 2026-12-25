import { useId, useState, type ChangeEvent, type FormEvent } from 'react'
import { html } from '../../lib/html'
import { useKeeperRead } from '../keepers/keeper-read'
import type { AddonGrant, SharedFolder, StorageAddon, StorageGrant } from '../shared-storage'
import { fetchCandidates, type GrantEdit } from './storage-grants'

export type SavedGrant = StorageGrant | AddonGrant
export type EditTarget =
  | { readonly kind: 'add'; readonly subject: 'Keeper' | 'Add-on' }
  | { readonly kind: 'modify' | 'revoke'; readonly grant: SavedGrant }

export function grantName(grant: SavedGrant) {
  return 'installationId' in grant ? grant.installationId : grant.keeperName
}

interface EditorProps {
  readonly folder: SharedFolder
  readonly target: EditTarget
  readonly addons: readonly StorageAddon[]
  readonly fixed?: StorageAddon
  readonly busy: boolean
  readonly blocked: boolean
  readonly onCancel: () => void
  readonly onSave: (edit: GrantEdit) => void
}

export function StorageGrantEditor({ folder, target, addons, fixed, busy, blocked, onCancel, onSave }: EditorProps) {
  const group = useId()
  const revoke = target.kind === 'revoke'
  const existing = target.kind === 'add' ? null : target.grant
  const subject = target.kind === 'add' ? target.subject : 'installationId' in target.grant ? 'Add-on' : 'Keeper'
  const isAddon = subject === 'Add-on'
  const [selected, setSelected] = useState(fixed?.workerRevision ?? '')
  const [write, setWrite] = useState(existing?.access === 'READ_WRITE')
  const read = useKeeperRead(fetchCandidates, false, !isAddon && !revoke)
  const choices = isAddon
    ? addons.map(item => ({ name: item.installationId, revision: item.workerRevision }))
    : (read.received ? read.data ?? [] : []).map(item => ({ name: item.keeperName, revision: item.keeperRevision }))
  const assigned = isAddon ? folder.laneGrants : folder.grants
  const available = choices.filter(choice =>
    existing ? choice.name === grantName(existing)
      && (!('workerRevision' in existing) || existing.workerRevision === choice.revision)
      : !assigned.some(grant => grantName(grant) === choice.name))
  const candidate = existing ? available[0] : available.find(item => item.revision === selected)
  const changed = !existing || write !== (existing.access === 'READ_WRITE')
  const canSave = !busy && !blocked && (revoke || (folder.directoryVerified && !!candidate && changed))

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!canSave) return
    const current = { storage: folder.name, expectedRevision: folder.revision }
    if (target.kind === 'revoke') {
      onSave('installationId' in target.grant
        ? { ...current, installationId: target.grant.installationId, action: 'REVOKE' }
        : { ...current, keeperName: target.grant.keeperName, action: 'REVOKE' })
    } else if (candidate) {
      const action = write ? 'ALLOW_READ_WRITE' : 'ALLOW_READ'
      onSave(isAddon
        ? { ...current, action, installationId: candidate.name, workerRevision: candidate.revision }
        : { ...current, action, keeperName: candidate.name, keeperRevision: candidate.revision })
    }
  }

  return html`
    <form className="storage-editor" onSubmit=${submit} aria-label=${`${folder.name} 공유 권한`}>
      ${revoke && existing ? html`
        <p><strong>${isAddon ? 'Add-on ' : ''}${grantName(existing)}</strong>의 <strong>${folder.name}</strong> 권한을 회수합니다.
          다음 요청부터 적용되며 원본 폴더와 이미 복사한 파일은 그대로 남습니다.</p>
      ` : html`
        <div className="storage-row">
          <strong>${existing ? `${grantName(existing)} 권한 변경`
            : fixed ? `${folder.name} → ${fixed.installationId}` : `${subject} 할당`}</strong>
          ${!existing && !fixed && html`
            <select className="ap-input" aria-label=${`할당할 ${subject}`}
              disabled=${busy || !available.length}
              value=${selected} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setSelected(e.currentTarget.value)}>
              <option value="">${subject} 선택</option>
              ${available.map(item => html`
                <option key=${item.revision} value=${item.revision}>${item.name}</option>
              `)}
            </select>
          `}
        </div>
        ${!isAddon && read.error ? html`
          <div className="storage-row" role="alert">
            <span>Keeper 목록을 읽지 못했습니다. ${read.error}</span>
            <button type="button" className="btn-ghost" onClick=${() => void read.refresh()}>다시 불러오기</button>
          </div>
        ` : !isAddon && !read.received ? html`<p role="status">할당 가능한 Keeper 확인 중…</p>`
          : existing && !candidate ? html`<p role="alert">이 ${subject}의 현재 설정으로는 권한을 변경할 수 없습니다. 기존 권한은 회수할 수 있습니다.</p>`
          : !available.length ? html`<p role="status">할당할 수 있는 ${subject}${isAddon ? '이' : '가'} 더 없습니다.</p>`
          : html`
            <fieldset disabled=${busy}>
              <legend>공유 권한</legend>
              <label>
                <input type="radio" name=${group} checked=${!write} onChange=${() => setWrite(false)} />
                <span><strong>읽기</strong><small>목록 보기와 파일 가져오기</small></span>
              </label>
              <label>
                <input type="radio" name=${group} checked=${write} onChange=${() => setWrite(true)} />
                <span><strong>읽기 · 추가</strong><small>읽기와 새 파일 올리기</small></span>
              </label>
            </fieldset>
          `}
        <p className="storage-note">${isAddon
          ? '공유 폴더를 사용하는 운영자 전용 설치만 선택할 수 있습니다. 설치 설정이 바뀌면 권한을 다시 할당하세요.'
          : '한 번 이상 기동했고 프로필에서 파일 전송 도구를 허용한 운영 Keeper만 선택할 수 있습니다.'}</p>
      `}
      <div className="storage-actions">
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${onCancel}>취소</button>
        <button type="submit" className=${revoke ? 'btn-danger' : 'btn-primary'} disabled=${!canSave}>
          ${busy ? '반영 확인 중…' : revoke ? '회수 확인' : existing ? '변경 저장' : '할당 저장'}
        </button>
      </div>
    </form>
  `
}
