/**
 * The form an Admin uses to rotate an existing HTTP provider key, connect a
 * new catalog HTTP provider (API key + selected catalog models), or append
 * additional catalog models to an already-declared HTTP provider.
 */

import { html } from '../../lib/html'
import type { ReactElement, SyntheticEvent } from 'react'
import type { SetupIntegration } from '../runtime/types'
import { catalogProviderLabel } from './host-account-addition'
import type { AccountModels } from './host-account-models'

export type HostKeyFormMode = 'rotate_key' | 'connect_new' | 'add_models'

export interface HostKeyFormValue {
  readonly providerId: string
  readonly mode: HostKeyFormMode
  readonly secret: string
  readonly models: AccountModels
  readonly declaredModels: ReadonlySet<string>
  readonly chosen: ReadonlySet<string>
}

export interface HostKeyFormProps {
  readonly value: HostKeyFormValue
  readonly writableRows: readonly SetupIntegration[]
  readonly newHttpRows: readonly SetupIntegration[]
  readonly canAddModelsToSelected: boolean
  readonly saving: boolean
  readonly onProvider: (providerId: string) => void
  readonly onMode: (mode: 'rotate_key' | 'add_models') => void
  readonly onSecret: (secret: string) => void
  readonly onToggleModel: (modelId: string) => void
  readonly onSelectAllModels: () => void
  readonly onClearModels: () => void
  readonly onRetryModels: () => void
  readonly onClose: () => void
  readonly onSubmit: (ev: SyntheticEvent<HTMLFormElement>) => void
}

const INPUT_STYLE = {
  minWidth: 0,
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
}

const LABEL_STYLE = { display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }
const TOKENS_PER_K = 1000

function contextLabel(tokens: number): string {
  return `${Math.round(tokens / TOKENS_PER_K).toLocaleString()}K`
}

function formTitle(mode: HostKeyFormMode): string {
  switch (mode) {
    case 'connect_new':
      return '새 HTTP 제공자 연결 (호스트 · API 키 + 모델 선택)'
    case 'add_models':
      return '카탈로그 모델 추가 (호스트)'
    case 'rotate_key':
      return '제공자 API 키 교체 (호스트)'
  }
}

function submitLabel(mode: HostKeyFormMode, saving: boolean, count: number): string {
  switch (mode) {
    case 'connect_new':
      return saving ? '연결 중…' : `연결 및 모델 추가 (${count})`
    case 'add_models':
      return saving ? '추가 중…' : `모델 추가 (${count})`
    case 'rotate_key':
      return saving ? '저장 중…' : '저장'
  }
}

function renderModelPicker(props: HostKeyFormProps): ReactElement {
  const { value, saving } = props
  const { models, declaredModels, chosen } = value
  switch (models.kind) {
    case 'reading':
      return html`<div className="dtable-absent">카탈로그 모델 목록을 불러오는 중…</div>`
    case 'failed':
      return html`
        <div role="alert" style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
          <span className="ap-error">모델 목록을 읽지 못했습니다: ${models.message}</span>
          <button type="button" className="btn-ghost" data-testid="host-http-models-retry" disabled=${saving} onClick=${props.onRetryModels}>
            다시 읽기
          </button>
        </div>
      `
    case 'read': {
      const selectableCount = models.models.filter((model) => !declaredModels.has(model.id)).length
      if (models.models.length === 0) {
        return html`<div className="dtable-absent">이 제공자에서 선택할 수 있는 도구 지원 카탈로그 모델이 없습니다.</div>`
      }
      return html`
        <div className="set-http-model-picker" data-testid="host-http-model-picker">
          <div className="set-http-model-head">
            <span>쓸 모델을 고르세요 (${chosen.size}/${selectableCount})</span>
            ${selectableCount > 0 && html`
              <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-ghost" disabled=${saving} onClick=${props.onSelectAllModels}>전체 선택</button>
                <button type="button" className="btn-ghost" disabled=${saving || chosen.size === 0} onClick=${props.onClearModels}>선택 해제</button>
              </div>
            `}
          </div>
          <div className="set-http-model-grid">
            ${models.models.map((model) => {
              const alreadyDeclared = declaredModels.has(model.id)
              return html`
                <label key=${model.id} className="mono set-http-model-row">
                  <input
                    type="checkbox"
                    checked=${alreadyDeclared || chosen.has(model.id)}
                    disabled=${saving || alreadyDeclared}
                    onChange=${() => props.onToggleModel(model.id)}
                  />
                  <span>${model.id}</span>
                  <span style=${{ color: 'var(--fg-3)' }}>${contextLabel(model.maxContext)}</span>
                  ${alreadyDeclared && html`<span className="set-http-model-declared">선언됨</span>`}
                </label>
              `
            })}
          </div>
        </div>
      `
    }
  }
}

export function HostKeyForm(props: HostKeyFormProps): ReactElement {
  const { value, writableRows, newHttpRows } = props
  const needsSecret = value.mode !== 'add_models'
  const needsModels = value.mode !== 'rotate_key'
  const modelReady = !needsModels || (value.models.kind === 'read' && value.chosen.size > 0)
  const submitDisabled = props.saving || value.providerId === '' || !modelReady
  return html`
    <form
      tabIndex=${-1}
      aria-busy=${props.saving}
      aria-label="호스트 제공자 API 키"
      className="wka-card"
      data-testid="host-key-form"
      onSubmit=${props.onSubmit}
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', borderColor: 'var(--line-2)' }}
    >
      <div className="wka-h">
        <h3>${formTitle(value.mode)}</h3>
        <button type="button" className="btn-ghost" disabled=${props.saving} onClick=${props.onClose}>닫기</button>
      </div>
      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 220px), 1fr))', gap: 'var(--sp-2)' }}>
        <label style=${LABEL_STYLE}>
          <span>제공자</span>
          <select
            className="ap-select"
            aria-label="HTTP 제공자"
            autoFocus
            value=${value.providerId}
            onChange=${(e: SyntheticEvent) => props.onProvider((e.target as HTMLSelectElement).value)}
            style=${INPUT_STYLE}
            disabled=${props.saving}
            required
          >
            ${writableRows.length > 0 && html`
              <optgroup label="선언된 HTTP 제공자 (API 키 교체)">
                ${writableRows.map((row) => html`
                  <option key=${row.id} value=${row.id}>${catalogProviderLabel(row)} (${row.id})</option>
                `)}
              </optgroup>
            `}
            ${newHttpRows.length > 0 && html`
              <optgroup label="새 HTTP 제공자 연결 (키 저장 + 모델 선택)">
                ${newHttpRows.map((row) => html`
                  <option key=${row.id} value=${row.id}>${catalogProviderLabel(row)} (${row.id})</option>
                `)}
              </optgroup>
            `}
          </select>
        </label>
        ${needsSecret && html`
          <label style=${LABEL_STYLE}>
            <span>API 키 / 시크릿</span>
            <input
              type="password"
              autoComplete="off"
              placeholder="sk-..."
              value=${value.secret}
              onInput=${(e: SyntheticEvent) => props.onSecret((e.target as HTMLInputElement).value)}
              style=${INPUT_STYLE}
              disabled=${props.saving}
              required
            />
          </label>
        `}
      </div>
      ${needsModels && renderModelPicker(props)}
      <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        저장하면 runtime.toml 에 호스트 런타임으로 반영됩니다. 크레딧 잔액(지원 제공자)·한도는 Quotas 에서, OpenAI 등 일반 API 키의 토큰·추정 비용은 Efficiency 에서 확인합니다.
      </p>
      <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
        <button type="submit" className="btn-primary" disabled=${submitDisabled}>
          ${submitLabel(value.mode, props.saving, value.chosen.size)}
        </button>
        ${value.mode === 'rotate_key' && props.canAddModelsToSelected && html`
          <button
            type="button"
            className="btn-ghost"
            disabled=${props.saving}
            onClick=${() => props.onMode('add_models')}
          >
            + 카탈로그 모델 추가
          </button>
        `}
        ${value.mode === 'add_models' && html`
          <button
            type="button"
            className="btn-ghost"
            disabled=${props.saving}
            onClick=${() => props.onMode('rotate_key')}
          >
            API 키 교체로 전환
          </button>
        `}
      </div>
    </form>
  `
}
