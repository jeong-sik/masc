import { useRef, useState } from 'react'
import { FolderClosed } from 'lucide-react'
import { authSession, canManageWorkspaceContent } from '../../core/auth'
import { html } from '../../lib/html'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { keeperPath, sharedStoragePath } from '../../routes/paths'
import {
  accessLabel, identityWarning, loadSharedStorage, storageNotice, useSharedStorage,
  type SharedFolder, type StorageGrant,
} from '../shared-storage'
import { StorageGrantEditor, type EditTarget } from './storage-grant-editor'
import { saveGrant, type GrantEdit, type Receipt } from './storage-grants'
import './shared-storage.css'

const example = 'masc storage set studio "/path/to/synced/Studio" --unassigned'

function RegistrationGuide({ expanded }: { readonly expanded: boolean }) {
  const [copyResult, setCopyResult] = useState<string | null>(null)
  return html`
    <details className="storage-guide" open=${expanded}>
      <summary>서버에서 폴더 등록·해제하기</summary>
      <p>서버에서 Dropbox, Google Drive, iCloud Drive 또는 일반 로컬 폴더의 전용 하위 폴더를 고르세요.
        새 이름과 실제 경로를 넣은 뒤 MASC 서버 계정으로 해당 워크스페이스에서 실행하세요.</p>
      <div className="storage-example">
        <code>${example}</code>
        <button type="button" className="btn-ghost" onClick=${async () => {
          setCopyResult(await copyToClipboard(example) ? '예시를 복사했습니다.' : '명령을 선택해 복사하세요.')
        }}>예시 복사</button>
      </div>
      <span role="status">${copyResult}</span>
      <p>새로고침 후 <strong>Keeper 할당</strong>에서 권한을 선택하세요.
        이미 등록한 이름에 <code>--unassigned</code>를 사용하면 기존 권한을 모두 회수합니다.</p>
      <p><code>masc storage list</code>로 등록을 확인하세요.</p>
      <p><code>masc storage remove studio</code>로 등록을 해제해도 원본 파일은 유지됩니다.
        변경 후 이 화면을 새로고침하세요.</p>
    </details>
  `
}

interface Controls {
  readonly allowed: boolean
  readonly blocked: boolean
  readonly target: EditTarget | null
  readonly busy: boolean
  readonly select: (target: EditTarget | null) => void
  readonly save: (edit: GrantEdit) => void
}

function GrantRow({ grant, verified, controls }: {
  readonly grant: StorageGrant
  readonly verified: boolean
  readonly controls: Controls
}) {
  const warning = identityWarning(grant)
  return html`
    <li className="storage-grant">
      ${warning === null
        ? html`<a href=${`#${keeperPath(grant.keeperName, 'files')}`}>${grant.keeperName}</a>`
        : html`<span>${grant.keeperName}</span>`}
      <span className="storage-permission">${accessLabel(grant)}</span>
      ${warning && html`<span className="storage-warning">${warning}</span>`}
      ${controls.allowed && !controls.target && html`
        <span className="storage-actions">
          ${!warning && verified && html`
            <button type="button" className="btn-ghost" disabled=${controls.blocked}
              aria-label=${`${grant.keeperName} 권한 변경`}
              onClick=${() => controls.select({ kind: 'modify', grant })}>변경</button>
          `}
          <button type="button" className="btn-ghost" disabled=${controls.blocked}
            aria-label=${`${grant.keeperName} 권한 회수`}
            onClick=${() => controls.select({ kind: 'revoke', grant })}>회수</button>
        </span>
      `}
    </li>
  `
}

function FolderCard({ folder, controls }: { readonly folder: SharedFolder; readonly controls: Controls }) {
  return html`
    <article className="storage-folder" aria-label=${folder.name}>
      <div className="storage-row">
        <h3><${FolderClosed} size=${17} aria-hidden="true" />${folder.name}</h3>
        ${folder.directoryVerified
          ? html`<span className="storage-verified">경로 확인됨</span>`
          : html`<span className="storage-warning">경로 확인 필요</span>`}
      </div>
      <code className="storage-path" dir="auto">${folder.path}</code>
      ${!folder.directoryVerified && html`
        <p className="storage-warning">경로와 소유권을 확인하세요. 폴더를 교체하거나 다시 마운트했다면 재등록이 필요합니다.</p>
      `}
      <div className="storage-row storage-members">
        <strong>${folder.grants.length ? `할당된 Keeper ${folder.grants.length}명` : '할당된 Keeper 없음'}</strong>
        ${controls.allowed && folder.directoryVerified && !controls.target && html`
          <button type="button" className="btn-primary" disabled=${controls.blocked}
            onClick=${() => controls.select({ kind: 'add' })}>Keeper 할당</button>
        `}
      </div>
      ${folder.grants.length > 0 && html`
        <ul aria-label="등록된 Keeper 권한">
          ${folder.grants.map(grant => html`
            <${GrantRow} key=${grant.keeperName} grant=${grant} verified=${folder.directoryVerified} controls=${controls} />
          `)}
        </ul>
      `}
      ${controls.target && html`
        <${StorageGrantEditor} folder=${folder} target=${controls.target}
          busy=${controls.busy} blocked=${controls.blocked}
          onCancel=${() => controls.select(null)} onSave=${controls.save} />
      `}
    </article>
  `
}

export function SharedStoragePanel({ keeper }: { readonly keeper?: string }) {
  const inventory = useSharedStorage()
  const notice = storageNotice(inventory)
  const observed = inventory.kind === 'value' ? inventory.data : null
  const folders = keeper && observed
    ? observed.filter(folder => folder.grants.some(g => g.keeperName === keeper))
    : observed
  const failed = inventory.kind === 'failed' || inventory.kind === 'absent'
  const allowed = canManageWorkspaceContent(authSession.value)
  const [selection, setSelection] = useState<{ revision: string; target: EditTarget } | null>(null)
  const [receipt, setReceipt] = useState<Receipt | null>(null)
  const [saving, setSaving] = useState(false)
  const pending = useRef(false)
  const blocked = saving || inventory.kind !== 'value' || inventory.stale
  const targetFor = (folder: SharedFolder): EditTarget | null => {
    if (!allowed || !selection || selection.revision !== folder.revision) return null
    const { target } = selection
    if (target.kind === 'revoke') return target
    if (!folder.directoryVerified) return null
    if (target.kind === 'add') return target
    // A Keeper can be replaced without a write to the registration.
    const grant = folder.grants.find(g => g.keeperName === target.grant.keeperName)
    return grant?.identity === 'CURRENT' ? { kind: 'modify', grant } : null
  }
  const save = async (edit: GrantEdit) => {
    if (!allowed || blocked || pending.current) return
    pending.current = true
    setSaving(true)
    try {
      const updated = await saveGrant(edit)
      setReceipt(updated)
      setSelection(null)
    } finally {
      pending.current = false
      setSaving(false)
    }
  }
  const controlsFor = (folder: SharedFolder): Controls => ({
    allowed,
    blocked,
    busy: saving,
    target: targetFor(folder),
    select: target => {
      setReceipt(null)
      setSelection(target ? { revision: folder.revision, target } : null)
    },
    save,
  })
  return html`
    <section className="set-card-b set-inspector storage-panel" aria-label="공유 폴더와 권한">
      <div className="storage-row">
        <h2>등록된 폴더${folders && html`<span className="tnum">${folders.length}</span>`}</h2>
        <${RefreshButton}
          reading=${inventory.kind === 'loading'}
          onRefresh=${() => {
            setReceipt(null)
            // Candidate identities and profile eligibility change independently
            // of a folder's revision. Start a new selection after refreshing.
            setSelection(null)
            return loadSharedStorage('manual')
          }}
        />
      </div>
      ${keeper && html`
        <div className="storage-row">
          <span>${keeper} 이름으로 등록된 폴더</span>
          <a href=${`#${sharedStoragePath()}`}>전체 폴더 보기</a>
        </div>
      `}
      ${notice && html`
        <p role=${failed ? 'alert' : 'status'} className="storage-warning">
          ${notice}
          ${inventory.kind === 'failed' && html`<span> ${inventory.error.message}</span>`}
        </p>
      `}
      ${receipt && html`
        <p role=${receipt.saved ? 'status' : 'alert'} className=${receipt.saved ? 'storage-verified' : 'storage-warning'}>
          ${receipt.text}
        </p>
      `}
      ${folders?.length === 0 && html`
        <p className="storage-empty">${keeper ? '이 이름으로 등록된 공유 폴더가 없습니다.' : '아직 등록된 공유 폴더가 없습니다.'}</p>
      `}
      ${folders?.map(folder => html`
        <${FolderCard} key=${folder.name} folder=${folder} controls=${controlsFor(folder)} />
      `)}
      <p className="storage-note">경로 상태는 서버의 로컬 폴더를 기준으로 합니다. 클라우드 동기화 상태는 각 앱에서 확인하세요.</p>
      <${RegistrationGuide} expanded=${observed?.length === 0} />
    </section>
  `
}
