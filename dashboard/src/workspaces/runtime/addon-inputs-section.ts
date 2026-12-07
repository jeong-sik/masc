/**
 * Runtime → Add-ons: the inputs of the picked module's declaration file, and the form that joins the module to
 * another module's output. It is drawn inside the declaration card, which reads the file and saves the edited
 * text; this section only says what to change.
 */

import { html } from '../../lib/html'
import { useId, useState, type SyntheticEvent } from 'react'
import type { Result } from '../../lib/result'
import {
  candidateKey, candidateLabel, suggestedSourceId, type InputCandidate, type InputChange, type InputRow, type InputStanding,
} from './addon-inputs'
import type { RackInput } from './addon-rack'

export interface AddonInputsSectionProps {
  /** null when the server's loader refuses the file: there is no reading of its inputs to show. */
  readonly rows: Result<readonly InputRow[], string> | null
  /** The outputs the file's run offers; empty when the file names no run this dashboard can read. */
  readonly candidates: readonly InputCandidate[]
  /** Why nothing can be changed just now; null when it can. */
  readonly locked: string | null
  /** Makes the change, and answers whether it was saved. What was typed stays for another try when it was not. */
  readonly onChange: (change: InputChange) => Promise<boolean>
}

const STANDING_NOTE: Readonly<Record<InputStanding, string | null>> = {
  applied: null,
  file_only: 'worker 에 아직 없음',
  worker_only: '파일에서 빠짐 · worker 에 아직 남음',
}

function reads(input: RackInput): string {
  switch (input.kind) {
    case 'lane_output':
      return `← ${input.installationId}${input.outputId === null ? ' · 출력 전체' : ` / ${input.outputId}`}`
    case 'browser_document':
      return `← ${input.installationId} 의 문서`
    case 'snapshot_file':
    case 'msx_capture':
    case 'dos_capture':
    case 'fusion_run':
      return input.kind
  }
}

export function AddonInputsSection({ rows, candidates, locked, onChange }: AddonInputsSectionProps) {
  const [chosen, setChosen] = useState('')
  /**
   * What the admin typed into the id field, an emptied field included; null while they have typed nothing. The
   * field then shows an id for the chosen output that no input of the file has, worked out each time it is drawn,
   * so it steps on when the file takes that id. The field always shows the id a press would send.
   */
  const [typedId, setTypedId] = useState<string | null>(null)
  const idListId = useId()
  if (rows === null) {
    return html`
      <div className="dtable-absent" data-testid="addon-inputs-unread">
        서버가 이 선언을 읽지 못해서 입력을 여기서 고칠 수 없어요. 「열기」로 글을 고쳐 주세요.
      </div>
    `
  }
  if (!rows.ok) {
    return html`<div className="rack-reason" data-testid="addon-inputs-unread">입력을 읽지 못했어요: ${rows.error}</div>`
  }
  const inFile = rows.value.filter((row) => row.standing !== 'worker_only')
  const taken = inFile.map((row) => row.input.sourceId)
  const candidate = candidates.find((known) => candidateKey(known) === chosen) ?? null
  const shownId = typedId ?? (candidate === null ? '' : suggestedSourceId(candidate, taken))
  const sourceId = shownId.trim()
  const held = inFile.find((row) => row.input.sourceId === sourceId) ?? null
  // An id another kind of input holds is not a wire to move: replacing it would turn that input into this one.
  const heldByAnotherKind = held !== null && held.input.kind !== 'lane_output'
  const ready = candidate !== null && sourceId !== '' && !heldByAnotherKind
  const blocked = locked
    ?? (heldByAnotherKind ? '그 id 는 다른 종류의 입력이 쓰고 있어요.'
      : candidate !== null && sourceId === '' ? '입력 id 를 적어 주세요.'
      : undefined)
  const change = (asked: InputChange) => {
    void onChange(asked).then((saved) => {
      if (!saved || asked.kind === 'remove_source') return
      setChosen('')
      setTypedId(null)
    })
  }
  return html`
    <div className="rack-inputs" role="group" aria-label="입력" data-testid="addon-inputs">
      <span className="rack-inputs-title">입력</span>
      ${rows.value.length === 0 && html`<span className="rack-inputs-none">파일에 적힌 입력이 없어요.</span>`}
      <ul>
        ${rows.value.map((row) => html`
          <li key=${`${row.standing}:${row.input.sourceId}`} data-standing=${row.standing} data-source-id=${row.input.sourceId}>
            <span className="mono">${row.input.sourceId}</span>
            <span>${reads(row.input)}</span>
            ${STANDING_NOTE[row.standing] !== null && html`<span className="rack-inputs-note">${STANDING_NOTE[row.standing]}</span>`}
            ${row.standing !== 'worker_only' && row.input.kind === 'lane_output' && html`
              <button type="button" className="btn-ghost" data-testid="addon-input-remove" aria-label=${`${row.input.sourceId} 빼기`}
                disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => change({ kind: 'remove_source', sourceId: row.input.sourceId, shown: row.entry })}>빼기</button>
            `}
          </li>
        `)}
      </ul>
      ${candidates.length === 0
        ? html`<span className="rack-inputs-none" data-testid="addon-inputs-no-candidates">이 묶음에는 지금 돌고 있는 다른 모듈이 없어서 이을 출력이 없어요.</span>`
        : html`
          <span className="rack-inputs-join">
            <select aria-label="이을 출력" value=${chosen} disabled=${locked !== null}
              onChange=${(event: SyntheticEvent) => {
                setChosen((event.currentTarget as HTMLSelectElement).value)
                // Another choice fills the id in again where the field was left empty. Nothing else does: a button
                // that is off does not turn on by itself.
                if (typedId !== null && typedId.trim() === '') setTypedId(null)
              }}>
              <option value="">이을 출력 고르기</option>
              ${candidates.map((known) => html`<option key=${candidateKey(known)} value=${candidateKey(known)}>${candidateLabel(known)}</option>`)}
            </select>
            <input type="text" list=${idListId} value=${shownId} placeholder="입력 id" aria-label="입력 id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => setTypedId((event.currentTarget as HTMLInputElement).value)} />
            <datalist id=${idListId}>
              ${inFile.filter((row) => row.input.kind === 'lane_output').map((row) => html`<option key=${row.input.sourceId} value=${row.input.sourceId}></option>`)}
            </datalist>
            <button type="button" className="btn-ghost" data-testid="addon-input-join" disabled=${locked !== null || !ready} title=${blocked}
              onClick=${() => {
                if (candidate === null) return
                change(held === null
                  ? { kind: 'add_source', sourceId, to: candidate }
                  : { kind: 'replace_source', sourceId, to: candidate, shown: held.entry })
              }}>${held === null ? '잇기' : '선 옮기기'}</button>
          </span>
        `}
    </div>
  `
}
