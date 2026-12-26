import { useCallback, useState } from 'react'
import { RefreshButton } from '../../components/primitives'
import { apiGet } from '../../core'
import { html } from '../../lib/html'
import { useKeeperRead } from '../keepers/keeper-read'
import { decodePackagePreview, previewUrl, type PackagePreview } from './addon-attach'
import { matchesPackagePreview, type CatalogPackage, type DeclarationPackageRef } from './addon-catalog'
import { ImpactChanges } from './addon-impact-view'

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
