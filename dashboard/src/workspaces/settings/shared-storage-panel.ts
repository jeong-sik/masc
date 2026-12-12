import { useState } from 'react'
import { FolderClosed } from 'lucide-react'
import { html } from '../../lib/html'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { keeperPath, sharedStoragePath } from '../../routes/paths'
import {
  accessLabel, identityWarning, loadSharedStorage, storageNotice, useSharedStorage,
  type SharedFolder, type StorageGrant,
} from '../shared-storage'
import './shared-storage.css'

const example = 'masc storage set studio "/path/to/synced/Studio" --write composer --read reviewer'

function RegistrationGuide({ expanded }: { readonly expanded: boolean }) {
  const [copyResult, setCopyResult] = useState<string | null>(null)
  return html`
    <details className="storage-guide" open=${expanded}>
      <summary>서버에서 등록·변경·해제하는 방법</summary>
      <p>서버에서 Dropbox, Google Drive, iCloud Drive 또는 일반 로컬 폴더의 전용 하위 폴더를 고르세요.
        아래 예시에서 이름과 실제 경로, Keeper를 바꾼 뒤 MASC 서버 계정으로 해당 워크스페이스에서 실행하세요.</p>
      <div className="storage-example">
        <code>${example}</code>
        <button type="button" className="btn-ghost" onClick=${async () => {
          setCopyResult(await copyToClipboard(example) ? '예시를 복사했습니다.' : '명령을 선택해 복사하세요.')
        }}>예시 복사</button>
      </div>
      <span role="status">${copyResult}</span>
      <p><code>--read</code>는 목록 조회와 가져오기를, <code>--write</code>는 새 파일 추가까지 허용합니다.
        같은 이름으로 다시 등록하면 경로와 권한 목록 전체가 바뀝니다.</p>
      <p><code>masc storage list</code>로 등록을 확인하세요.</p>
      <p><code>masc storage remove studio</code>로 등록을 해제해도 원본 파일은 유지됩니다.
        변경 후 이 화면을 새로고침하세요.</p>
    </details>
  `
}

function GrantRow({ grant }: { readonly grant: StorageGrant }) {
  const warning = identityWarning(grant)
  return html`
    <li className="storage-grant">
      ${warning === null
        ? html`<a href=${`#${keeperPath(grant.keeperName, 'files')}`}>${grant.keeperName}</a>`
        : html`<span>${grant.keeperName}</span>`}
      <span className="storage-permission">${accessLabel(grant)}</span>
      ${warning && html`<span className="storage-warning">${warning}</span>`}
    </li>
  `
}

function FolderCard({ folder }: { readonly folder: SharedFolder }) {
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
      <ul aria-label="등록된 Keeper 권한">
        ${folder.grants.map(grant => html`<${GrantRow} key=${grant.keeperName} grant=${grant} />`)}
      </ul>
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
  return html`
    <section className="set-card-b set-inspector storage-panel" aria-label="공유 폴더와 권한">
      <div className="storage-row">
        <h2>등록된 폴더${folders && html`<span className="tnum">${folders.length}</span>`}</h2>
        <${RefreshButton}
          reading=${inventory.kind === 'loading'}
          onRefresh=${() => loadSharedStorage('manual')}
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
      ${folders?.length === 0 && html`
        <p className="storage-empty">${keeper ? '이 이름으로 등록된 공유 폴더가 없습니다.' : '아직 등록된 공유 폴더가 없습니다.'}</p>
      `}
      ${folders?.map(folder => html`<${FolderCard} key=${folder.name} folder=${folder} />`)}
      <p className="storage-note">경로 상태는 서버의 로컬 폴더를 기준으로 합니다. 클라우드 동기화 상태는 각 앱에서 확인하세요.</p>
      <${RegistrationGuide} expanded=${observed?.length === 0} />
    </section>
  `
}
