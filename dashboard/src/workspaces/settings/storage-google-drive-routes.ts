import type { ReactNode } from 'react'
import { html } from '../../lib/html'
import { GOOGLE_WORKSPACE_SERVICES } from '../../lib/google-workspace'
import type { StoragePreset } from '../shared-storage'

// Google's download page for Drive for desktop (macOS and Windows only).
const GOOGLE_DRIVE_DESKTOP_URL = 'https://www.google.com/drive/download/'
// Where Drive for desktop puts the folder the server's scan looks for
// (keeper_storage.ml discover_cloud_candidates). Interpolated, because the
// <메일> placeholder would read as a tag inside the template.
const DRIVE_FOLDER_SHOWN = '~/Library/CloudStorage/GoogleDrive-<메일>/내 드라이브'

/**
 * What the server's folder scan found for Google Drive for desktop.
 * null until the shared-storage presets are read.
 */
export type GoogleDriveFolder =
  | { readonly kind: 'connected'; readonly names: readonly string[] }
  | { readonly kind: 'needs_check'; readonly names: readonly string[] }
  | { readonly kind: 'found'; readonly oneTouch: boolean }
  | { readonly kind: 'missing' }
  | null

/**
 * Reads the server's folder scan the way the one-touch cards above read it:
 * a registered folder counts as connected only when its directory exists and
 * the folder list verified it. Every Google Drive account the scan found counts.
 */
export function driveFolderState(
  loaded: boolean,
  presets: readonly StoragePreset[],
  verifiedNames: ReadonlySet<string>,
): GoogleDriveFolder {
  if (!loaded) return null
  const drives = presets.filter(preset => preset.provider === 'GOOGLE_DRIVE')
  const registered = drives.flatMap(preset => preset.registeredName
    ? [{ name: preset.registeredName, ok: preset.directoryExists && verifiedNames.has(preset.registeredName) }]
    : [])
  const ok = registered.filter(folder => folder.ok).map(folder => folder.name)
  if (ok.length > 0) return { kind: 'connected', names: ok }
  if (registered.length > 0) return { kind: 'needs_check', names: registered.map(folder => folder.name) }
  if (drives.length > 0) return { kind: 'found', oneTouch: drives.some(preset => !preset.defaultNameTaken) }
  return { kind: 'missing' }
}

// The one-touch card the folder route ends on, drawn so the operator knows
// what to look for above.
function OneTouchShot() {
  return html`
    <div className="ap-oauth-shot ap-oauth-shot-inline">
      <strong>Google Drive</strong>
      <span className="ap-oauth-shot-button ap-oauth-shot-primary">바로 연결</span>
    </div>
  `
}

function FolderRouteBody({ folder }: { readonly folder: GoogleDriveFolder }) {
  if (folder === null) return null
  switch (folder.kind) {
    case 'connected':
      return html`
        <p className="storage-verified">공유 폴더 <code>${folder.names.join(', ')}</code>로 연결했습니다. 위 목록에서 Keeper 권한을 정하세요.</p>
      `
    case 'needs_check':
      return html`
        <p className="storage-warning">공유 폴더 <code>${folder.names.join(', ')}</code>의 경로를 확인해야 합니다. 위 「원터치 폴더 연결」의 Google Drive 카드를 보세요.</p>
      `
    case 'found':
      return html`
        <ol className="ap-oauth-guide" aria-label="폴더로 연결하는 순서">
          ${folder.oneTouch
            ? html`
              <li>
                <span className="ap-oauth-say">이 서버에서 Google Drive 폴더를 찾았습니다. 위 「원터치 폴더 연결」에서 Google Drive 카드의 바로 연결을 누르세요.</span>
                <${OneTouchShot} />
              </li>`
            : html`
              <li>
                <span className="ap-oauth-say">이 서버에서 Google Drive 폴더를 찾았습니다. 기본 이름이 이미 쓰이고 있으니, 위 「원터치 폴더 연결」의 Google Drive 카드에서 다른 이름으로 연결하세요.</span>
              </li>`}
          <li><span className="ap-oauth-say">연결되면 위 공유 폴더 목록에서 Keeper 권한을 정하세요.</span></li>
        </ol>
      `
    case 'missing':
      return html`
        <ol className="ap-oauth-guide" aria-label="폴더로 연결하는 순서">
          <li>
            <span className="ap-oauth-say">
              masc 서버가 도는 Mac에 Google Drive 데스크톱 앱을 설치하고 로그인하세요.
              ${' '}<a href=${GOOGLE_DRIVE_DESKTOP_URL} target="_blank" rel="noopener noreferrer">내려받기 페이지 열기 ↗</a>
            </span>
          </li>
          <li>
            <span className="ap-oauth-say">Finder에 이 폴더가 생기면 준비가 끝난 것입니다. 영어 macOS에서는 마지막 폴더 이름이 My Drive입니다.</span>
            <div className="ap-oauth-shot">
              <span className="ap-oauth-shot-input">${DRIVE_FOLDER_SHOWN}</span>
            </div>
          </li>
          <li>
            <span className="ap-oauth-say">이 화면을 새로 고치고 위 「원터치 폴더 연결」에서 Google Drive 카드의 바로 연결을 누르세요.</span>
            <${OneTouchShot} />
          </li>
        </ol>
        <p className="storage-note">Linux 서버에는 Google Drive 데스크톱 앱이 없습니다. 길 2를 쓰세요.</p>
      `
  }
}

/**
 * The two ways a Keeper gets at Google Drive, side by side, so the lighter one
 * is not missed. `actions` are the card's OAuth buttons, shown under route 2.
 */
export function GoogleDriveRoutes({ folder, actions }: { readonly folder: GoogleDriveFolder; readonly actions: ReactNode }) {
  return html`
    <div className="storage-drive-routes">
      <section className="storage-drive-route" aria-label="길 1 · 폴더로 연결" data-drive-folder=${folder?.kind ?? 'unknown'}>
        <strong>길 1 · 폴더로 연결 <span className="storage-permission">앱 등록 없음</span></strong>
        <p className="storage-note">Keeper와 파일을 주고받습니다. 내 드라이브의 MASC 폴더 하나를 공유 폴더로 씁니다.</p>
        <${FolderRouteBody} folder=${folder} />
      </section>
      <section className="storage-drive-route" aria-label="길 2 · Google MCP 도구">
        <strong>길 2 · Google MCP 도구 <span className="storage-permission">처음 한 번 앱 등록</span></strong>
        <p className="storage-note">
          Keeper가 Google Drive MCP 도구로 드라이브 파일을 찾고 읽습니다. 공유하지 않은 내 파일은 만들고 고칠 수도 있습니다.
          한 번 만든 앱을 Gmail·Calendar·Tasks 등 Google 서비스 ${GOOGLE_WORKSPACE_SERVICES.length}개가 같이 씁니다. 로그인은 서비스마다 따로 합니다.
        </p>
        <ol className="ap-oauth-guide" aria-label="Google MCP 도구로 연결하는 순서">
          <li><span className="ap-oauth-say">OAuth 앱 설정을 누르고 안내대로 내 Google Cloud에 앱을 만드세요. 처음 한 번만 합니다.</span></li>
          <li><span className="ap-oauth-say">웹 앱 JSON을 불러오거나 Client ID와 Client Secret을 붙여 넣고 저장하세요.</span></li>
          <li><span className="ap-oauth-say">대상 Keeper를 고르고 OAuth로 바로 연결을 누르세요.</span></li>
        </ol>
        ${actions}
      </section>
    </div>
  `
}
