/**
 * What a preset restore did, surface by surface (`Prompt_preset.report_to_json`).
 *
 * Prompt overrides take effect at once; keeper instructions at each keeper's
 * next up; runtime.toml when the commit lands. The first two list what was
 * applied and what was skipped with the server's reason, so a partial restore
 * reads as partial. runtime.toml changes as a whole, and a restore it refuses
 * has no report: nothing was changed.
 */

import { html } from '../../lib/html'
import { Chip } from './prompt-chip'
import type { DefaultPrompts, PartResult, RestoreReport, RuntimeOutcome } from './presets-wire'
import { noteStyle } from './prompt-styles'
import { idleJobsNotice } from './runtime-info-format'


function Skipped({ rows }: { rows: readonly { readonly key: string; readonly reason: string }[] }) {
  if (rows.length === 0) return null
  return html`
    <ul style=${{ margin: 0, paddingLeft: 'var(--sp-4)', fontSize: 'var(--fs-12)', color: 'var(--warn-fg)' }}>
      ${rows.map(r => html`<li key=${r.key}><span className="mono">${r.key}</span>: ${r.reason}</li>`)}
    </ul>
  `
}

function Part({ title, when, part }: { title: string; when: string; part: PartResult }) {
  return html`
    <div data-testid="restore-part" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
      <div style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
        <strong style=${{ fontSize: 'var(--fs-13)' }}>${title}</strong>
        <${Chip} tone="ok">적용 ${part.applied.length}</${Chip}>
        ${part.skipped.length > 0 && html`<${Chip} tone="warn">건너뜀 ${part.skipped.length}</${Chip}>`}
        <span style=${noteStyle}>${when}</span>
      </div>
      ${part.applied.length > 0 && html`<div className="mono" style=${{ ...noteStyle, overflowWrap: 'anywhere' }}>${part.applied.join(', ')}</div>`}
      <${Skipped} rows=${part.skipped} />
    </div>
  `
}

function RuntimeLine({ runtime }: { runtime: RuntimeOutcome }) {
  switch (runtime.status) {
    case 'unchanged':
      return html`<div style=${noteStyle}>runtime.toml 은 그대로입니다.</div>`
    case 'committed': {
      const { commit, exact_output_registry: registry } = runtime
      const idleJobs = idleJobsNotice(registry)
      return html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
          <div style=${noteStyle}>runtime.toml 의 배정과 내부 작업을 바꿨습니다.</div>
          ${runtime.comments_lost && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>다시 쓴 설정 안에 있던 주석은 파일에서 사라졌습니다. 되돌려도 돌아오지 않습니다.</div>`}
          ${commit.durability === 'unconfirmed' && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>디스크에 남았는지 확인하지 못했습니다: ${commit.durability_detail}</div>`}
          ${commit.warnings.map(w => html`<div key=${w.code} style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>${w.code}: ${w.detail}</div>`)}
          ${idleJobs !== null && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>${idleJobs}</div>`}
          ${registry.status === 'kept' && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>내부 작업은 이전 설정으로 돕니다: ${registry.reason}</div>`}
        </div>
      `
    }
  }
}

export function DefaultPromptsLine({ defaults }: { defaults: DefaultPrompts }) {
  switch (defaults.status) {
    case 'unknown':
      return html`<${Chip} tone="neutral" title="이 프리셋은 저장할 때 기본 텍스트의 해시를 남기지 않았습니다">기본 텍스트 기록 없음</${Chip}>`
    case 'matches':
      return html`<${Chip} tone="ok" title="저장한 뒤 기본 프롬프트 텍스트가 바뀌지 않았습니다">기본 텍스트 그대로</${Chip}>`
    case 'differs':
      return html`<${Chip} tone="warn" title=${defaults.changes.map(c => c.key).join(', ')}>기본 텍스트 ${defaults.changes.length}개 바뀜</${Chip}>`
  }
}

export function restoreSummary(report: RestoreReport) {
  const skipped = report.prompt_overrides.skipped.length + report.instructions.skipped.length
  const runtime = report.runtime
  if (skipped > 0) {
    return { tone: 'warning', border: 'var(--warn-border)', text: '일부만 복원했습니다' } as const
  }
  if (runtime.status === 'committed' && (runtime.commit.durability === 'unconfirmed' || runtime.comments_lost
    || runtime.commit.warnings.length > 0 || runtime.exact_output_registry.status === 'kept'
    || idleJobsNotice(runtime.exact_output_registry) !== null)) {
    return { tone: 'warning', border: 'var(--warn-border)', text: '복원 결과를 확인해 주세요' } as const
  }
  return { tone: 'success', border: 'var(--ok-border)', text: '복원했습니다' } as const
}

export function RestoreReportView({ report, onDismiss }: { report: RestoreReport; onDismiss: () => void }) {
  const summary = restoreSummary(report)
  return html`
    <div className="wka-card" role="status" data-testid="preset-restore-report" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', borderColor: summary.border, flexShrink: 0, maxHeight: '40vh', overflowY: 'auto' }}>
      <div className="wka-h">
        <h3><span className="mono">${report.restored}</span> · ${summary.text}</h3>
        <button type="button" className="btn-ghost btn-compact" onClick=${onDismiss}>닫기</button>
      </div>
      <div style=${noteStyle}>
        복원 전 상태는 <span className="mono">${report.autosave}</span> 프리셋에 있습니다. 그 프리셋을 복원하면 프롬프트 override, Runtime 배정, 내부 작업은 되돌아갑니다.
        Keeper instructions 는 그 프리셋에 있는 것만 다시 씁니다.
      </div>
      <${Part} title="프롬프트 override" when="바로 적용됩니다." part=${report.prompt_overrides} />
      <${Part} title="Keeper instructions" when="각 Keeper 를 다시 올릴 때 적용됩니다." part=${report.instructions} />
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
        <strong style=${{ fontSize: 'var(--fs-13)' }}>Runtime 배정 · 내부 작업</strong>
        <${RuntimeLine} runtime=${report.runtime} />
      </div>
      <div><${DefaultPromptsLine} defaults=${report.default_prompts} /></div>
    </div>
  `
}
