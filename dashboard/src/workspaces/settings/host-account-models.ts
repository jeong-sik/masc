/**
 * The models of a Codex or Claude Code account the operator just signed in
 * to, chosen before the account is added to runtime.toml. The catalog
 * suggests them; the account is asked nothing.
 */

import { html } from '../../lib/html'
import type { ReactElement } from 'react'
import type { HostAccountModel } from '../../api/host-account-add'

/** An account signed in through a client row, waiting for its models. */
export interface AccountAddition {
  readonly integrationId: string
  readonly displayName: string
  readonly loginId: string
  /** null while the catalog is read. */
  readonly models: readonly HostAccountModel[] | null
  readonly chosen: ReadonlySet<string>
  readonly saving: boolean
}

const TOKENS_PER_K = 1000

function contextLabel(tokens: number): string {
  return `${Math.round(tokens / TOKENS_PER_K).toLocaleString()}K`
}

export interface HostAccountModelsProps {
  readonly value: AccountAddition
  readonly onToggle: (modelId: string) => void
  readonly onAdd: () => void
  readonly onClose: () => void
}

export function HostAccountModels({ value, onToggle, onAdd, onClose }: HostAccountModelsProps): ReactElement {
  const count = value.chosen.size
  return html`
    <div data-testid="host-account-models" role="group" aria-label=${`${value.displayName} 계정 모델`}
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${value.displayName} 계정에 쓸 모델을 고르세요.</div>
      ${value.models === null
        ? html`<div className="dtable-absent">불러오는 중…</div>`
        : value.models.length === 0
          ? html`<div className="dtable-absent">고를 모델이 없습니다.</div>`
          : html`
              <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(min(240px, 100%), 1fr))', gap: 'var(--sp-1)' }}>
                ${value.models.map((model) => html`
                  <label key=${model.id} className="mono" style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', fontSize: 'var(--fs-12)' }}>
                    <input type="checkbox" checked=${value.chosen.has(model.id)} disabled=${value.saving}
                      onChange=${() => onToggle(model.id)} />
                    <span>${model.id}</span>
                    <span style=${{ color: 'var(--fg-3)' }}>${contextLabel(model.maxContext)}</span>
                  </label>
                `)}
              </div>
            `}
      <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
        <button type="button" className="btn-primary" data-testid="host-account-add"
          disabled=${value.saving || count === 0} onClick=${onAdd}>
          ${value.saving ? '추가하는 중…' : `추가 (${count})`}
        </button>
        <button type="button" className="btn-ghost" disabled=${value.saving} onClick=${onClose}>닫기</button>
      </div>
    </div>
  `
}
