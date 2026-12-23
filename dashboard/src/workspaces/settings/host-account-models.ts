/**
 * The models of a Codex or Claude Code account the operator just signed in
 * to, chosen before the account is added to runtime.toml. The catalog
 * suggests them; the account is asked nothing.
 */

import { html } from '../../lib/html'
import type { ReactElement } from 'react'
import type { HostAccountModel } from '../../api/host-account-add'

/** The catalog read for the account: a failed read keeps the signed-in
 *  login, so the operator can read it again instead of signing in anew. */
export type AccountModels =
  | { readonly kind: 'reading' }
  | { readonly kind: 'read'; readonly models: readonly HostAccountModel[] }
  | { readonly kind: 'failed'; readonly message: string }

/** The models offered for an account and the ones the operator ticked. */
export interface ModelChoice {
  readonly displayName: string
  readonly models: AccountModels
  readonly chosen: ReadonlySet<string>
  readonly saving: boolean
}

/** An account signed in through a client row, waiting for its models. */
export interface AccountAddition extends ModelChoice {
  readonly integrationId: string
  readonly loginId: string
}

/** What an addition whose answer did not come back tells the operator. */
export const ADDITION_OUTCOME_UNCERTAIN =
  '계정이 추가됐는지 확인하지 못했습니다. 다시 추가하기 전에 목록을 확인하세요.'

/** The chosen models with [id] ticked or unticked. */
export function toggled(set: ReadonlySet<string>, id: string): ReadonlySet<string> {
  const next = new Set(set)
  if (next.has(id)) next.delete(id)
  else next.add(id)
  return next
}

const TOKENS_PER_K = 1000

function contextLabel(tokens: number): string {
  return `${Math.round(tokens / TOKENS_PER_K).toLocaleString()}K`
}

export interface HostAccountModelsProps {
  readonly value: ModelChoice
  readonly onToggle: (modelId: string) => void
  readonly onAdd: () => void
  readonly onRetry: () => void
  readonly onClose: () => void
}

function modelList(value: ModelChoice, onToggle: (modelId: string) => void, onRetry: () => void): ReactElement {
  const models = value.models
  switch (models.kind) {
    case 'reading':
      return html`<div className="dtable-absent">불러오는 중…</div>`
    case 'failed':
      return html`
        <div role="alert" style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
          <span className="ap-error">모델 목록을 읽지 못했습니다: ${models.message}</span>
          <button type="button" className="btn-ghost" data-testid="host-account-models-retry" onClick=${onRetry}>다시 읽기</button>
        </div>
      `
    case 'read':
      return models.models.length === 0
        ? html`<div className="dtable-absent">고를 모델이 없습니다.</div>`
        : html`
            <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(min(240px, 100%), 1fr))', gap: 'var(--sp-1)' }}>
              ${models.models.map((model) => html`
                <label key=${model.id} className="mono" style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', fontSize: 'var(--fs-12)' }}>
                  <input type="checkbox" checked=${value.chosen.has(model.id)} disabled=${value.saving}
                    onChange=${() => onToggle(model.id)} />
                  <span>${model.id}</span>
                  <span style=${{ color: 'var(--fg-3)' }}>${contextLabel(model.maxContext)}</span>
                </label>
              `)}
            </div>
          `
  }
}

export function HostAccountModels({ value, onToggle, onAdd, onRetry, onClose }: HostAccountModelsProps): ReactElement {
  const count = value.chosen.size
  return html`
    <div data-testid="host-account-models" role="group" aria-label=${`${value.displayName} 계정 모델`}
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${value.displayName} 계정에 쓸 모델을 고르세요.</div>
      ${modelList(value, onToggle, onRetry)}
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
