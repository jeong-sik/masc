/**
 * Runtime → Add-ons: the inputs of the picked module's declaration file, and the form that joins the module to
 * another module's output. It is drawn inside the declaration card, which reads the file and saves the edited
 * text; this section only says what to change.
 */

import { html } from 'htm/preact'
import { useId, useState } from 'preact/hooks'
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
  readonly onChange: (change: InputChange) => void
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
  const [typedId, setTypedId] = useState('')
  const idListId = useId()
  if (rows === null) {
    return html`
      <div class="dtable-absent" data-testid="addon-inputs-unread">
        서버가 이 선언을 읽지 못해서 입력을 여기서 고칠 수 없어요. 「열기」로 글을 고쳐 주세요.
      </div>
    `
  }
  if (!rows.ok) {
    return html`<div class="rack-reason" data-testid="addon-inputs-unread">입력을 읽지 못했어요: ${rows.error}</div>`
  }
  const inFile = rows.value.filter((row) => row.standing !== 'worker_only').map((row) => row.input)
  const candidate = candidates.find((known) => candidateKey(known) === chosen) ?? null
  const suggested = candidate === null ? '' : suggestedSourceId(candidate, inFile.map((input) => input.sourceId))
  const sourceId = typedId.trim() === '' ? suggested : typedId.trim()
  const held = inFile.find((input) => input.sourceId === sourceId) ?? null
  // An id another kind of input holds is not a wire to move: replacing it would turn that input into this one.
  const heldByAnotherKind = held !== null && held.kind !== 'lane_output'
  const ready = candidate !== null && sourceId !== '' && !heldByAnotherKind
  const blocked = locked ?? (heldByAnotherKind ? '그 id 는 다른 종류의 입력이 쓰고 있어요.' : undefined)
  return html`
    <div class="rack-inputs" data-testid="addon-inputs">
      <span class="rack-inputs-title">입력</span>
      ${rows.value.length === 0 && html`<span class="rack-inputs-none">파일에 적힌 입력이 없어요.</span>`}
      <ul>
        ${rows.value.map((row) => html`
          <li key=${`${row.standing}:${row.input.sourceId}`} data-standing=${row.standing} data-source-id=${row.input.sourceId}>
            <span class="mono">${row.input.sourceId}</span>
            <span>${reads(row.input)}</span>
            ${STANDING_NOTE[row.standing] !== null && html`<span class="rack-inputs-note">${STANDING_NOTE[row.standing]}</span>`}
            ${row.standing !== 'worker_only' && row.input.kind === 'lane_output' && html`
              <button type="button" class="btn-ghost" data-testid="addon-input-remove" disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => onChange({ kind: 'remove_source', sourceId: row.input.sourceId })}>빼기</button>
            `}
          </li>
        `)}
      </ul>
      ${candidates.length === 0
        ? html`<span class="rack-inputs-none" data-testid="addon-inputs-no-candidates">이 묶음에는 출력을 이을 수 있는 다른 모듈이 없어요.</span>`
        : html`
          <span class="rack-inputs-join">
            <select aria-label="이을 출력" value=${chosen} disabled=${locked !== null}
              onChange=${(event: Event) => setChosen((event.currentTarget as HTMLSelectElement).value)}>
              <option value="">이을 출력 고르기</option>
              ${candidates.map((known) => html`<option key=${candidateKey(known)} value=${candidateKey(known)}>${candidateLabel(known)}</option>`)}
            </select>
            <input type="text" list=${idListId} value=${typedId} placeholder=${suggested === '' ? '입력 id' : suggested} aria-label="입력 id"
              disabled=${locked !== null} onInput=${(event: Event) => setTypedId((event.currentTarget as HTMLInputElement).value)} />
            <datalist id=${idListId}>
              ${inFile.filter((input) => input.kind === 'lane_output').map((input) => html`<option key=${input.sourceId} value=${input.sourceId}></option>`)}
            </datalist>
            <button type="button" class="btn-ghost" data-testid="addon-input-join" disabled=${locked !== null || !ready} title=${blocked}
              onClick=${() => {
                if (candidate === null) return
                onChange({ kind: held === null ? 'add_source' : 'replace_source', sourceId, to: candidate })
                setTypedId('')
              }}>${held === null ? '잇기' : '옮기기'}</button>
          </span>
        `}
    </div>
  `
}
