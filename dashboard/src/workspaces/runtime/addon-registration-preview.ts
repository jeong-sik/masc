import { useCallback, useState, type ChangeEvent } from 'react'
import { RefreshButton } from '../../components/primitives'
import { apiGet } from '../../core'
import { html } from '../../lib/html'
import { useKeeperRead } from '../keepers/keeper-read'
import { decodePackagePreview, previewUrl, type PackagePreview } from './addon-attach'
import { matchesPackagePreview, type CatalogPackage, type DeclarationPackageRef, type InitialSnapshot } from './addon-catalog'
import { ImpactChanges } from './addon-impact-view'

/** The host reads the file only when enabled. A new snapshot binding is
 * reviewed as part of its declaration before it can start a worker. */
export function SnapshotRegistration({ value, change, disabled }: {
  readonly value: InitialSnapshot | undefined
  readonly change: (next: InitialSnapshot | undefined) => void
  readonly disabled: boolean
}) {
  return html`
    <div className="la-new-snapshot">
      <label>
        <input type="checkbox" checked=${!!value} disabled=${disabled}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => change(e.currentTarget.checked ? { sourceId: '', path: '' } : undefined)} />
        스냅샷 파일 연결
      </label>
      ${value && html`
        <p className="la-instructions">
          스냅샷 입력을 받는 패키지에만 연결하세요. 꺼진 상태로 등록됩니다.
          켜면 서버가 이 파일을 보관하고 내용을 패키지에 전달합니다.
        </p>
        <div className="la-creation">
          <label>스냅샷 소스 ID
            <input type="text" disabled=${disabled} value=${value.sourceId} placeholder="파일의 source_id"
              autoCapitalize="off" spellCheck=${false} onChange=${(e: ChangeEvent<HTMLInputElement>) =>
                change({ ...value, sourceId: e.currentTarget.value })} />
          </label>
          <label>서버의 스냅샷 경로
            <input type="text" disabled=${disabled} value=${value.path} placeholder="/path/to/snapshot.json"
              autoCapitalize="off" spellCheck=${false} onChange=${(e: ChangeEvent<HTMLInputElement>) =>
                change({ ...value, path: e.currentTarget.value })} />
          </label>
        </div>
      `}
    </div>
  `
}

interface RegistrationProps {
  readonly source: DeclarationPackageRef
  readonly entry?: CatalogPackage
  readonly preview: PackagePreview | null
  readonly epoch: number
}

export function RegistrationPreview({ source, entry, preview, epoch }: RegistrationProps) {
  const path = source.kind === 'manifest_path' ? source.manifestPath.trim() : entry?.manifest_path
  if (!path) return null
  if (entry && preview && matchesPackagePreview(entry, preview)) {
    return html`<${ImpactChanges} mode="preview" impact=${preview.impact} />`
  }
  return html`<${ReadPreview} key=${JSON.stringify([epoch, path, entry?.id, entry?.revision])}
    path=${path} entry=${entry} />`
}

function ReadPreview({ path, entry }: { readonly path: string; readonly entry?: CatalogPackage }) {
  // Looking up each character of a path typed by hand would inspect an unrelated file on the way.
  const [requested, setRequested] = useState(entry !== undefined)
  const fetcher = useCallback((signal: AbortSignal) =>
    apiGet<PackagePreview>(previewUrl(path), { signal, decode: decodePackagePreview }), [path])
  const read = useKeeperRead(fetcher, false, requested, { retainOnError: false })
  if (!requested) return html`<div className="la-toolbar">
    <button type="button" className="btn-ghost" onClick=${() => setRequested(true)}>이 파일의 기능 확인</button>
  </div>`
  const issue = entry && read.data && !matchesPackagePreview(entry, read.data)
    ? '목록과 다른 패키지를 받았습니다. 패키지 목록을 다시 여세요.' : read.error
  return html`
    <section className="la-impact" data-testid="addon-registration-preview">
      <div className="la-topline">
        <h3>등록 전 미리보기</h3>
        <${RefreshButton} targetLabel="등록 전 미리보기" onRefresh=${read.refresh} reading=${read.loading} />
      </div>
      ${issue !== null
        ? html`<p className="la-notice" role="status">기능을 확인하지 못했습니다. ${issue}</p>`
        : read.data && html`
            <p>${read.data.package.title} · ${read.data.package.revision}</p>
            ${!entry && html`<bdi className="mono">${read.data.manifest_path}</bdi>`}
            ${read.data.execution.imageIssue && html`<p className="la-notice" role="status">
              실행 이미지를 확인할 수 없습니다. ${read.data.execution.imageIssue}
            </p>`}
            <${ImpactChanges} mode="preview" impact=${read.data.impact} />
        `}
    </section>
  `
}
