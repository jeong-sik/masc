import { useId, useState, type ChangeEvent, type FormEvent } from 'react'
import { html } from '../../lib/html'
import { useKeeperRead } from '../keepers/keeper-read'
import type { SharedFolder, StorageGrant } from '../shared-storage'
import { fetchCandidates, type GrantEdit } from './storage-grants'

export type EditTarget =
  | { readonly kind: 'add' }
  | { readonly kind: 'modify' | 'revoke'; readonly grant: StorageGrant }

interface EditorProps {
  readonly folder: SharedFolder
  readonly target: EditTarget
  readonly busy: boolean
  readonly blocked: boolean
  readonly onCancel: () => void
  readonly onSave: (edit: GrantEdit) => void
}

export function StorageGrantEditor({ folder, target, busy, blocked, onCancel, onSave }: EditorProps) {
  const group = useId()
  const revoke = target.kind === 'revoke'
  const existing = target.kind === 'add' ? null : target.grant
  const [selected, setSelected] = useState('')
  const [write, setWrite] = useState(existing?.access === 'READ_WRITE')
  const read = useKeeperRead(fetchCandidates, false, !revoke)
  const options = read.received ? read.data ?? [] : []
  const available = existing ? options : options.filter(candidate =>
    !folder.grants.some(grant => grant.keeperName === candidate.keeperName))
  const candidate = existing
    ? available.find(item => item.keeperName === existing.keeperName)
    : available.find(item => item.keeperRevision === selected)
  const changed = !existing || write !== (existing.access === 'READ_WRITE')
  const canSave = !busy && !blocked && (revoke || (folder.directoryVerified && !!candidate && changed))

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!canSave) return
    const current = { storage: folder.name, expectedRevision: folder.revision }
    if (target.kind === 'revoke') {
      onSave({ ...current, keeperName: target.grant.keeperName, action: 'REVOKE' })
    } else if (candidate) {
      onSave({
        ...current,
        keeperName: candidate.keeperName,
        keeperRevision: candidate.keeperRevision,
        action: write ? 'ALLOW_READ_WRITE' : 'ALLOW_READ',
      })
    }
  }

  return html`
    <form className="storage-editor" onSubmit=${submit} aria-label=${`${folder.name} 공유 권한`}>
      ${revoke && existing ? html`
        <p><strong>${existing.keeperName}</strong>의 <strong>${folder.name}</strong> 권한을 회수합니다.
          다음 요청부터 적용되며 원본 폴더와 이미 복사한 파일은 그대로 남습니다.</p>
      ` : html`
        <div className="storage-row">
          <strong>${existing ? `${existing.keeperName} 권한 변경` : 'Keeper 할당'}</strong>
          ${!existing && html`
            <select className="ap-input" aria-label="할당할 Keeper"
              disabled=${busy || !read.received || !available.length}
              value=${selected} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setSelected(e.currentTarget.value)}>
              <option value="">Keeper 선택</option>
              ${available.map(item => html`
                <option key=${item.keeperRevision} value=${item.keeperRevision}>${item.keeperName}</option>
              `)}
            </select>
          `}
        </div>
        ${read.error ? html`
          <div className="storage-row" role="alert">
            <span>Keeper 목록을 읽지 못했습니다. ${read.error}</span>
            <button type="button" className="btn-ghost" onClick=${() => void read.refresh()}>다시 읽기</button>
          </div>
        ` : !read.received ? html`<p role="status">할당 가능한 Keeper 확인 중…</p>`
          : existing && !candidate ? html`<p role="alert">이 Keeper의 현재 설정으로는 권한을 변경할 수 없습니다. 기존 권한은 회수할 수 있습니다.</p>`
          : !available.length ? html`<p role="status">추가로 할당할 수 있는 Keeper가 없습니다.</p>`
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
        <p className="storage-note">한 번 이상 기동했고 프로필에서 파일 전송 도구를 허용한 운영자 Keeper만 선택할 수 있습니다.</p>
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
