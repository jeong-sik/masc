import { html } from '../../lib/html'
import { folderVolume, formatVolumeBytes, type SharedFolder } from '../shared-storage'

const exactBytes = new Intl.NumberFormat('ko-KR')

/** The disk holding one shared folder, read like the host storage card. */
export function VolumeMeter({ folder }: { readonly folder: SharedFolder }) {
  const volume = folderVolume(folder)
  switch (volume.kind) {
    case 'not-measured': return null
    case 'unread': return html`<p className="storage-volume-note">${volume.reason}</p>`
    case 'measured': {
      const used = volume.usedPercent.toFixed(1)
      return html`
        <div className="storage-volume"
          title=${`${exactBytes.format(volume.availableBytes)} 바이트 사용 가능 · ${exactBytes.format(volume.totalBytes)} 바이트 전체`}>
          <div className="storage-volume-top">
            <span className="tnum"><strong>${formatVolumeBytes(volume.availableBytes)} 사용 가능</strong>
              <span className="storage-volume-total"> / ${formatVolumeBytes(volume.totalBytes)} 전체</span></span>
            <span className="storage-volume-pct tnum" data-tone=${volume.tone}>사용률 ${used}%</span>
          </div>
          <div className="storage-volume-track" role="meter" aria-label=${`${folder.name} 디스크 사용률`}
            aria-valuemin=${0} aria-valuemax=${100} aria-valuenow=${volume.usedPercent} aria-valuetext=${`${used}%`}>
            <div className="storage-volume-fill" data-tone=${volume.tone} style=${{ width: `${volume.usedPercent}%` }} />
          </div>
          ${volume.sharesWorkspaceDisk && html`
            <p className="storage-volume-note">MASC 작업 공간과 같은 디스크입니다. 이 폴더가 커지면 Keeper가 쓸 공간도 줄어듭니다.</p>
          `}
        </div>
      `
    }
  }
}
