import { useEffect, useRef, useState, type ReactNode } from 'react'
import { Database, FolderClosed } from 'lucide-react'
import {
  authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent, sessionEpoch,
} from '../../core/auth'
import { KEEPER_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { entityPath, keeperPath, ROUTE, sharedStoragePath } from '../../routes/paths'
import {
  accessLabel, addonWarning, identityWarning, loadSharedStorage, s3ProviderLabel,
  storageNotice, useSharedStorage, type SharedFolder, type StorageAddon,
} from '../shared-storage'
import { grantName, StorageGrantEditor, type EditTarget, type SavedGrant } from './storage-grant-editor'
import {
  registerPresetFolder, registerS3Bucket, removeSharedFolder, saveGrant, testS3Bucket,
  type GrantEdit, type PresetRegistrationInput, type Receipt, type S3RegistrationInput,
} from './storage-grants'
import { FolderPlaces } from './storage-folder-places'
import { S3BucketPlace } from './storage-s3-connect'
import { VolumeMeter } from './storage-volume-meter'
import './shared-storage.css'

const FOLDER_LIST = 'folders'
const S3_PLACE = 's3'

const example = 'masc storage set studio "/path/to/synced/Studio" --unassigned'

function CommandGuide({ expanded }: { readonly expanded: boolean }) {
  const [copyResult, setCopyResult] = useState<string | null>(null)
  return html`
    <details className="storage-guide ap-disclosure" open=${expanded}>
      <summary className="ap-disclosure-trigger"><span>위에 없는 폴더 연결 (터미널 명령)</span></summary>
      <div className="ap-disclosure-body">
      <p>이름과 경로를 바꿔 MASC 서버가 도는 컴퓨터에서 실행하고 새로고침하세요.</p>
      <div className="storage-example">
        <code>${example}</code>
        <button type="button" className="btn-ghost" onClick=${async () => {
          setCopyResult(await copyToClipboard(example) ? '예시를 복사했습니다.' : '명령을 선택해 복사하세요.')
        }}>예시 복사</button>
      </div>
      <span role="status">${copyResult}</span>
      <p>이미 있는 이름에 <code>--unassigned</code>를 쓰면 그 폴더의 권한이 모두 사라집니다.
        연결을 끊는 명령은 <code>masc storage remove studio</code>이고, 원본 파일은 그대로 남습니다.</p>
      </div>
    </details>
  `
}

interface Controls {
  readonly addons: readonly StorageAddon[]
  readonly fixed?: StorageAddon
  readonly allowed: boolean
  readonly allowRemove: boolean
  readonly blocked: boolean
  readonly target: EditTarget | null
  readonly removing: boolean
  readonly busy: boolean
  readonly select: (target: EditTarget | null) => void
  readonly requestRemove: (open: boolean) => void
  readonly confirmRemove: () => void
  readonly testS3: () => void
  readonly testingS3: boolean
  readonly save: (edit: GrantEdit) => void
}

function GrantRow({ grant, verified, controls }: {
  readonly grant: SavedGrant
  readonly verified: boolean
  readonly controls: Controls
}) {
  const addon = 'installationId' in grant
  const name = grantName(grant)
  const label = addon ? `Add-on ${name}` : name
  const warning = addon ? addonWarning(grant, controls.addons) : identityWarning(grant)
  const path = addon ? entityPath(ROUTE.lanesAddons, name) : keeperPath(name, 'files')
  return html`
    <li className="storage-grant">
      ${!controls.fixed && warning === null
        ? html`<a href=${`#${path}`}>${name}</a>`
        : html`<span>${name}</span>`}
      <span className="storage-permission">${accessLabel(grant)}</span>
      ${warning && html`<span className="storage-warning">${warning}</span>`}
      ${controls.allowed && !controls.target && !controls.removing && html`
        <span className="storage-actions">
          ${!warning && verified && html`
            <button type="button" className="btn-ghost" disabled=${controls.blocked}
              aria-label=${`${label} 권한 변경`}
              onClick=${() => controls.select({ kind: 'modify', grant })}>변경</button>
          `}
          <button type="button" className="btn-ghost" disabled=${controls.blocked}
            aria-label=${`${label} 권한 회수`}
            onClick=${() => controls.select({ kind: 'revoke', grant })}>회수</button>
        </span>
      `}
    </li>
  `
}

function FolderCard({ folder, controls }: { readonly folder: SharedFolder; readonly controls: Controls }) {
  const { fixed } = controls
  const grants = fixed ? folder.laneGrants.filter(g => g.installationId === fixed.installationId) : folder.laneGrants
  const eligible = !fixed || controls.addons.length > 0
  const isS3 = folder.backend === 'S3'
  const s3Info = folder.s3
  return html`
    <article className="storage-folder" aria-label=${folder.name}>
      <div className="storage-row">
        <h3>
          <${isS3 ? Database : FolderClosed} size=${17} aria-hidden="true" />
          ${folder.name}
          ${s3Info && html`<span className="storage-permission">${s3ProviderLabel(s3Info.provider)}</span>`}
        </h3>
        <span className="storage-actions">
          ${!folder.directoryVerified && html`<span className="storage-warning">${isS3 ? '키 확인 필요' : '경로 확인 필요'}</span>`}
          ${isS3 && controls.allowRemove && !controls.target && !controls.removing && html`
            <button type="button" className="btn-ghost" disabled=${controls.blocked}
              aria-label=${`${folder.name} 연결 확인`}
              onClick=${controls.testS3}>
              ${controls.testingS3 ? '확인 중…' : '연결 확인'}
            </button>
          `}
          ${controls.allowRemove && !controls.target && !controls.removing && html`
            <button type="button" className="btn-ghost" disabled=${controls.blocked}
              aria-label=${`${folder.name} 연결 해제`}
              onClick=${() => controls.requestRemove(true)}>연결 해제</button>
          `}
        </span>
      </div>
      <code className="storage-path" dir="auto">${folder.path}</code>
      ${s3Info && html`
        <p className="storage-note">
          ${s3Info.endpoint} · 리전 ${s3Info.region} · 키 <code>${s3Info.accessKeyHint}</code>
        </p>
      `}
      <${VolumeMeter} folder=${folder} />
      ${!folder.directoryVerified && html`
        <p className="storage-warning">
          ${isS3
            ? '저장한 키를 읽을 수 없습니다. 연결을 해제하고 다시 추가하세요.'
            : '경로와 소유권을 확인하세요. 폴더를 바꿨거나 다시 마운트했다면 연결을 해제하고 다시 연결하세요.'}
        </p>
      `}
      ${!fixed && html`
        <div className="storage-row storage-members">
          <span><strong>${folder.grants.length ? `할당된 Keeper ${folder.grants.length}명` : '할당된 Keeper 없음'}</strong> <span className="storage-note">할당하면 다음 턴부터 씁니다.</span></span>
          ${controls.allowed && folder.directoryVerified && !controls.target && !controls.removing && html`
            <button type="button" className="btn-primary" disabled=${controls.blocked}
              onClick=${() => controls.select({ kind: 'add', subject: 'Keeper' })}>Keeper 할당</button>
          `}
        </div>
        ${folder.grants.length > 0 && html`
          <ul aria-label="등록된 Keeper 권한">
            ${folder.grants.map(grant => html`
              <${GrantRow} key=${grant.keeperName} grant=${grant} verified=${folder.directoryVerified} controls=${controls} />
            `)}
          </ul>
        `}
      `}
      ${(fixed ? !grants.length : grants.length > 0 || controls.addons.length > 0) && html`<div className="storage-row storage-members">
        ${!fixed ? html`<strong>${grants.length ? `할당된 Add-on ${grants.length}개` : '할당된 Add-on 없음'}</strong>`
          : !grants.length && html`<span>연결 안 됨</span>`}
        ${controls.allowed && folder.directoryVerified && !controls.target && !controls.removing && eligible && (!fixed || !grants.length) && html`
          <button type="button" className="btn-ghost" disabled=${controls.blocked}
            aria-label=${fixed ? `${folder.name} 폴더 연결` : undefined}
            onClick=${() => controls.select({ kind: 'add', subject: 'Add-on' })}>
            ${fixed ? '폴더 연결' : 'Add-on 할당'}
          </button>
        `}
      </div>`}
      ${grants.length > 0 && html`
        <ul aria-label="등록된 Add-on 권한">
          ${grants.map(grant => html`
            <${GrantRow} key=${grant.installationId} grant=${grant} verified=${folder.directoryVerified} controls=${controls} />
          `)}
        </ul>
      `}
      ${controls.target && html`
        <${StorageGrantEditor} folder=${folder} target=${controls.target}
          addons=${controls.addons} fixed=${controls.fixed}
          busy=${controls.busy} blocked=${controls.blocked}
          onCancel=${() => controls.select(null)} onSave=${controls.save} />
      `}
      ${controls.removing && html`
        <div className="storage-editor" role="region" aria-label=${`${folder.name} 연결 해제 확인`}>
          <p>
            ${isS3
              ? html`<strong>${folder.name}</strong> 버킷 연결과 저장한 키를 지웁니다. Keeper와 Add-on도 더는 쓸 수 없습니다. 버킷과 그 안의 파일은 그대로 남습니다.`
              : html`<strong>${folder.name}</strong> 폴더 연결을 해제합니다. Keeper와 Add-on도 더는 쓸 수 없습니다. 폴더와 그 안의 파일은 그대로 남습니다.`}
          </p>
          <div className="storage-actions">
            <button type="button" className="btn-ghost" disabled=${controls.busy}
              onClick=${() => controls.requestRemove(false)}>취소</button>
            <button type="button" className="btn-danger" disabled=${controls.blocked}
              onClick=${controls.confirmRemove}>
              ${controls.busy ? '해제 확인 중…' : '해제 확인'}
            </button>
          </div>
        </div>
      `}
    </article>
  `
}

export function SharedStoragePanel({ keeper, addon, workerState }: {
  readonly keeper?: string
  readonly addon?: StorageAddon
  readonly workerState?: string
}) {
  const inventory = useSharedStorage(workerState)
  const notice = storageNotice(inventory)
  const observed = inventory.kind === 'value' ? inventory.data.sharedStorage : null
  const running = inventory.kind === 'value' ? (inventory.data.sharedStorageAddons ?? []) : []
  const presets = inventory.kind === 'value' ? (inventory.data.sharedStoragePresets ?? []) : []
  const addons = addon ? running.filter(a => a.installationId === addon.installationId
    && a.workerRevision === addon.workerRevision) : running
  const folders = keeper && observed
    ? observed.filter(folder => folder.grants.some(g => g.keeperName === keeper))
    : observed
  const verifiedNames = new Set(folders?.filter(folder => folder.directoryVerified).map(folder => folder.name))
  const failed = inventory.kind === 'failed' || inventory.kind === 'absent'
  const allowed = canManageWorkspaceContent(authSession.value)
  const epoch = sessionEpoch.value
  const [selection, setSelection] = useState<{ revision: string; target: EditTarget } | null>(null)
  const [removingTarget, setRemovingTarget] = useState<{ name: string; revision: string } | null>(null)
  const [connectingId, setConnectingId] = useState<string | null>(null)
  const [testingS3Name, setTestingS3Name] = useState<string | null>(null)
  // A result shows beside what was pressed: the folder list, or the row of the place it was pressed in.
  const [receipt, setReceipt] = useState<(Receipt & { readonly at: string }) | null>(null)
  const showReceipt = (at: string, result: Receipt | null) => setReceipt(result && { ...result, at })
  const [saving, setSaving] = useState(false)
  const pending = useRef(false)
  useEffect(() => {
    pending.current = false
    setSelection(null)
    setRemovingTarget(null)
    setConnectingId(null)
    setTestingS3Name(null)
    setReceipt(null)
    setSaving(false)
  }, [epoch])
  const blocked = saving || inventory.kind !== 'value' || inventory.stale
  const targetFor = (folder: SharedFolder): EditTarget | null => {
    if (!allowed || !selection || selection.revision !== folder.revision) return null
    const { target } = selection
    if (target.kind === 'revoke') return target
    if (!folder.directoryVerified) return null
    if (target.kind === 'add') return addon && !addons.length ? null : target
    if ('installationId' in target.grant) return addonWarning(target.grant, addons) ? null : target
    // A Keeper can be replaced without a write to the registration.
    const grant = folder.grants.find(g => g.keeperName === grantName(target.grant))
    return grant?.identity === 'CURRENT' ? { kind: 'modify', grant } : null
  }
  const save = async (edit: GrantEdit) => {
    if (!allowed || blocked || pending.current) return
    const startEpoch = currentSessionEpoch()
    pending.current = true
    setSaving(true)
    try {
      const updated = await saveGrant(edit)
      if (!isEpochCurrent(startEpoch)) return
      showReceipt(FOLDER_LIST, updated)
      setSelection(null)
      setRemovingTarget(null)
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pending.current = false
        setSaving(false)
      }
    }
  }
  const connectPreset = async (input: PresetRegistrationInput): Promise<boolean> => {
    if (!allowed || blocked || pending.current) return false
    const startEpoch = currentSessionEpoch()
    pending.current = true
    setSaving(true)
    setConnectingId(input.presetId)
    setSelection(null)
    setRemovingTarget(null)
    try {
      const updated = await registerPresetFolder(input)
      if (!isEpochCurrent(startEpoch)) return false
      showReceipt(input.presetId, updated)
      return updated?.saved === true
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pending.current = false
        setSaving(false)
        setConnectingId(null)
      }
    }
  }
  const connectS3 = async (input: S3RegistrationInput): Promise<boolean> => {
    if (!allowed || blocked || pending.current) return false
    const startEpoch = currentSessionEpoch()
    pending.current = true
    setSaving(true)
    setSelection(null)
    setRemovingTarget(null)
    try {
      const updated = await registerS3Bucket(input)
      if (!isEpochCurrent(startEpoch)) return false
      showReceipt(S3_PLACE, updated)
      return updated?.saved === true
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pending.current = false
        setSaving(false)
      }
    }
  }
  const runS3Probe = async (storage: string) => {
    if (!allowed || blocked || pending.current) return
    const startEpoch = currentSessionEpoch()
    pending.current = true
    setSaving(true)
    setTestingS3Name(storage)
    try {
      const updated = await testS3Bucket(storage)
      if (!isEpochCurrent(startEpoch)) return
      showReceipt(FOLDER_LIST, updated)
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pending.current = false
        setSaving(false)
        setTestingS3Name(null)
      }
    }
  }
  const removeFolder = async (folder: SharedFolder) => {
    if (!allowed || blocked || pending.current) return
    const startEpoch = currentSessionEpoch()
    pending.current = true
    setSaving(true)
    try {
      const updated = await removeSharedFolder({
        storage: folder.name,
        expectedRevision: folder.revision,
      })
      if (!isEpochCurrent(startEpoch)) return
      showReceipt(FOLDER_LIST, updated)
      setRemovingTarget(null)
    } finally {
      if (isEpochCurrent(startEpoch)) {
        pending.current = false
        setSaving(false)
      }
    }
  }
  const controlsFor = (folder: SharedFolder): Controls => ({
    addons,
    fixed: addon,
    allowed,
    allowRemove: allowed && !addon && !keeper,
    blocked,
    busy: saving,
    target: targetFor(folder),
    removing: allowed && !addon && !keeper
      && removingTarget?.name === folder.name && removingTarget?.revision === folder.revision,
    select: target => {
      setReceipt(null)
      setRemovingTarget(null)
      setSelection(target ? { revision: folder.revision, target } : null)
    },
    requestRemove: open => {
      setReceipt(null)
      setSelection(null)
      setRemovingTarget(open ? { name: folder.name, revision: folder.revision } : null)
    },
    confirmRemove: () => { void removeFolder(folder) },
    testS3: () => { void runS3Probe(folder.name) },
    testingS3: testingS3Name === folder.name,
    save,
  })
  const receiptAt = (at: string): ReactNode => receipt?.at === at && html`
    <p role=${receipt.saved ? 'status' : 'alert'} className=${receipt.saved ? 'storage-verified' : 'storage-warning'}>
      ${receipt.text}
    </p>
  `
  const heading = addon ? '공유 폴더' : '연결된 폴더'
  const folderCard = html`
    <section className="set-card-b set-inspector storage-panel" aria-label=${heading}>
      <div className="storage-row">
        <h2>${heading}${folders && html`<span className="tnum">${folders.length}</span>`}</h2>
        <${RefreshButton}
          reading=${inventory.kind === 'loading'}
          onRefresh=${() => {
            setReceipt(null)
            // Candidate identities and profile eligibility change independently
            // of a folder's revision. Start a new selection after refreshing.
            setSelection(null)
            setRemovingTarget(null)
            return loadSharedStorage('manual')
          }}
        />
      </div>
      ${addon && html`
        <div className="storage-row">
          <span>${addon.installationId}의 폴더 연결과 권한</span>
          <a href=${`#${sharedStoragePath()}`}>설정에서 관리</a>
        </div>
        ${observed && !addons.length && html`
          <p className="storage-warning">현재 설정으로 실행 중인 워커가 없습니다. 설치를 확인한 뒤 새로고침하세요.</p>
        `}
      `}
      ${keeper && html`
        <div className="storage-row">
          <span>${keeper}에게 할당한 폴더</span>
          <a href=${`#${sharedStoragePath()}`}>전체 폴더 보기</a>
        </div>
      `}
      ${notice && html`
        <p role=${failed ? 'alert' : 'status'} className="storage-warning">
          ${notice}
          ${inventory.kind === 'failed' && html`<span> ${inventory.error.message}</span>`}
        </p>
      `}
      ${receiptAt(FOLDER_LIST)}
      ${folders?.length === 0 && html`
        <p className="storage-empty">${keeper ? '할당한 폴더가 없습니다.' : '아직 연결한 폴더가 없습니다.'}</p>
      `}
      ${folders?.map(folder => html`
        <${FolderCard} key=${folder.name} folder=${folder} controls=${controlsFor(folder)} />
      `)}
    </section>
  `
  if (addon || keeper || !allowed) return folderCard
  return html`
    <div className="set-inspector">
      ${folderCard}
      <section className="set-card-b set-inspector storage-panel" aria-label="폴더 더 연결하기" data-testid="storage-places">
        <h2>폴더 더 연결하기</h2>
        ${/* The place a press was made in can be gone from the list by the time its answer is in. */
          receipt !== null && receipt.at !== FOLDER_LIST && receipt.at !== S3_PLACE
            && !presets.some(preset => preset.presetId === receipt.at) && receiptAt(receipt.at)}
        <ul className="storage-places">
          <${FolderPlaces}
            presets=${presets}
            listed=${inventory.kind === 'value'}
            verifiedNames=${verifiedNames}
            busy=${saving}
            blocked=${blocked}
            connectingId=${connectingId}
            onConnect=${connectPreset}
            onOpen=${() => setReceipt(null)}
            resultOf=${receiptAt}
          />
          <${S3BucketPlace}
            busy=${saving}
            blocked=${blocked}
            onConnect=${connectS3}
            result=${receiptAt(S3_PLACE)}
          />
        </ul>
        <${CommandGuide} expanded=${observed?.length === 0 && presets.length === 0} />
        <p className="storage-note">
          Keeper 한 명만 쓸 클라우드 계정은 그 <a href=${`#${ROUTE.keepers}`}>Keeper</a>의 설정 「${resolveCopy(KEEPER_SEGMENT_COPY.connections)}」에서 연결합니다.
        </p>
      </section>
    </div>
  `
}
