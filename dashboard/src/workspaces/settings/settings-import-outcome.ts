/** What became of one thing an import was asked to write. */

import { html } from '../../lib/html'
import type { Outcome } from '../../api/settings-transfer'

const OUTCOME_LABEL: Readonly<Record<Outcome['kind'], string>> = {
  written: '저장함',
  unchanged: '이미 같음',
  refused: '저장하지 않음',
  conflict: '그 사이 여기서 바뀌어 저장하지 않음',
  unconfirmed: '저장됐는지 확인하지 못함',
}

export function OutcomeLine({ outcome }: { readonly outcome: Outcome }) {
  const bad = outcome.kind !== 'written' && outcome.kind !== 'unchanged'
  return html`
    <div className=${bad ? 'ap-error' : 'set-import-change'} data-outcome=${outcome.kind}>
      ${OUTCOME_LABEL[outcome.kind]}${'reason' in outcome ? `: ${outcome.reason}` : ''}
    </div>
  `
}
