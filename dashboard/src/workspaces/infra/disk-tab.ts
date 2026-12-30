/**
 * Infra > Disk: how much room the server's computer has left, what MASC stores there, and what the cleanups last freed.
 * The warning in the top bar leads here.
 */

import { RefreshButton, StructuredPayloadView } from '../../components/primitives'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { SettingsLink } from '../settings/settings-link'
import { HostStorageCard } from './host-storage-card'
import { KeeperCleanupSection } from './keeper-cleanup-section'
import { Ago } from './repos-sections'
import { FleetReadState, READ_DISK, useSandboxFleet } from './sandbox-fleet-read'
import type { SandboxFleet } from './sandboxes-model'
import { WordText } from './sandboxes-tables'
import { leftVolumesWord, volumeGcWord } from './sandboxes-words'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from './types'
import './sandboxes.css'

const VOLUMES_TITLE = 'MicroVM 볼륨'

/** The last count in a line with how long ago it ran. The server only counts. `masc_sandbox_volume_gc` deletes what it calls
 *  removable, and `masc_sandbox_old_volumes` the volumes that Keepers left, so each tool stands after its own count. */
function MicroVmVolumes({ fleet, onInspect }: {
  readonly fleet: SandboxFleet
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
}) {
  const { volumeGc: report, volumeGcRaw: raw } = fleet
  const left = leftVolumesWord(report)
  const canDelete = (report?.counts?.reclaimCandidates ?? 0) > 0
  return html`
    <section className="wka-card sbx-gc-row" data-testid="sandbox-volume-gc">
      <div className="sbx-inline sbx-gc-line">
        <h2>${VOLUMES_TITLE}</h2>
        <span className="sbx-gc-summary">
          <${WordText} word=${volumeGcWord(report)} />
          ${report !== null && report.observedAt !== null && html`<${Ago} atSec=${report.observedAt} />`}
        </span>
        ${canDelete && html`<span className="sbx-gc-how">지우는 도구 <code>masc_sandbox_volume_gc</code></span>`}
        ${left !== null && html`
          <span className="sbx-gc-summary" data-testid="sandbox-left-volumes">
            <${WordText} word=${left} />
            <span className="sbx-gc-how">목록과 지우는 도구 <code>masc_sandbox_old_volumes</code></span>
          </span>
        `}
      </div>
      ${raw !== null && html`
        <button
          type="button"
          className="btn-ghost sbx-gc-raw-btn"
          data-testid="sandbox-volume-gc-raw"
          onClick=${() => onInspect({
            title: VOLUMES_TITLE,
            kind: 'volume_gc',
            data: raw,
            render: () => html`
              <${StructuredPayloadView} value=${raw} defaultCollapsed=${false} emptyText="없음" testId="sandbox-volume-gc-inspect" />
            `,
          })}
        >
          원본 보기
        </button>
      `}
    </section>
  `
}

export function DiskTab({ onInspect }: WorkspaceViewProps) {
  const reading = useSandboxFleet()
  const { fleet } = reading
  return html`
    <div className="ov" data-testid="infra-disk-tab">
      <header className="ov-head">
        <h1>${resolveCopy(NAV_L2_SEGMENT_COPY.disk)}</h1>
        ${reading.mayRead && html`
          <div className="sbx-head-actions">
            <${SettingsLink} page="sandbox" section="cleanup" className="btn-ghost" />
            <${RefreshButton} label=${READ_DISK} onRefresh=${reading.again} />
          </div>
        `}
      </header>
      <${FleetReadState} reading=${reading} measureLabel=${READ_DISK} />
      ${fleet !== null && html`
        <div className="sbx-body">
          <${HostStorageCard} hostStorage=${fleet.hostStorage} onInspect=${onInspect} />
          ${(fleet.volumeGc !== null || fleet.guests.length > 0) && html`<${MicroVmVolumes} fleet=${fleet} onInspect=${onInspect} />`}
          <${KeeperCleanupSection} cleanup=${fleet.cleanup} />
        </div>
      `}
    </div>
  `
}
