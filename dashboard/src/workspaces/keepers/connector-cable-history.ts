import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { defaultPatchbayTransport } from '../../patchbay/patchbay-relay'
import { CablePassageLog } from '../../components/patchbay/patchbay-cable-passages'
import type { TimelinePatch } from './connector-timeline-model'
import './connector-cable-history.css'

// Mount only after opening the selected row. Use the rack's reader and
// pagination so passages never enter the searchable timeline snapshot.
export function ConnectorCableHistory({ row }: { readonly row: TimelinePatch }) {
  useNowSecondsTicker()
  const { cablePassages, passageEvidence } = defaultPatchbayTransport
  return html`<div className="ct-content ct-cable-history">
    ${cablePassages ? html`
      <${CablePassageLog} embedded patchId=${row.patchId} cableId=${row.cableId}
        savedRevision=${row.savedRevision}
        fromJack=${row.from} toJack=${row.to} read=${cablePassages} evidence=${passageEvidence}
        recordOldestAt=${row.retainedFrom} unreadableLines=${row.unreadableLines}
        nowSec=${nowSecondsSignal.value} />
    ` : html`<span role="alert">케이블 통과 기록을 조회할 수 없습니다.</span>`}
  </div>`
}
