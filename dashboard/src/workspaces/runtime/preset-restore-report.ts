/**
 * What a preset restore did, surface by surface (`Prompt_preset.report_to_json`).
 *
 * Prompt overrides take effect at once; keeper instructions at each keeper's
 * next up; runtime.toml routing when the commit lands. Each surface lists what
 * it applied and what it skipped with the server's reason, so a partial
 * restore reads as partial.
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
    case 'failed':
      return html`<div role="alert" className="ap-error">runtime.toml 을 바꾸지 못했습니다: ${runtime.error}</div>`
    case 'committed': {
      const { commit, exact_output_registry: registry } = runtime
      const idleJobs = idleJobsNotice(registry)
      return html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
          <div style=${noteStyle}>runtime.toml 의 배정과 lane 을 변경했습니다.</div>
          ${commit.durability === 'unconfirmed' && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>디스크에 남았는지 확인하지 못했습니다: ${commit.durability_detail}</div>`}
          ${commit.warnings.map(w => html`<div key=${w.code} style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>${w.code}: ${w.detail}</div>`)}
          ${idleJobs !== null && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>${idleJobs}</div>`}
          ${registry.status === 'kept' && html`<div style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>exact-output lane 은 이전 선언으로 실행됩니다: ${registry.reason}</div>`}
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
  if (report.runtime.status === 'failed') {
    return { tone: 'error', border: 'var(--err-border)', text: 'Runtime 반영에 실패했습니다' } as const
  }
  const skipped = report.prompt_overrides.skipped.length + report.instructions.skipped.length
    + report.skipped_assignments.length + report.skipped_lanes.length
  const runtime = report.runtime
  if (skipped > 0) {
    return { tone: 'warning', border: 'var(--warn-border)', text: '일부만 복원했습니다' } as const
  }
  if (runtime.status === 'committed' && (runtime.commit.durability === 'unconfirmed'
    || runtime.commit.warnings.length > 0 || runtime.exact_output_registry.status === 'kept'
    || idleJobsNotice(runtime.exact_output_registry) !== null)) {
    return { tone: 'warning', border: 'var(--warn-border)', text: '복원 결과를 확인해 주세요' } as const
  }
  return { tone: 'success', border: 'var(--ok-border)', text: '복원했습니다' } as const
}

export function RestoreReportView({ report, onDismiss }: { report: RestoreReport; onDismiss: () => void }) {
  const summary = restoreSummary(report)
  const lanes = [
    ...report.skipped_assignments.map(r => ({ key: `배정 ${r.keeper}`, reason: r.reason })),
    ...report.skipped_lanes.map(r => ({ key: `lane ${r.lane}`, reason: r.reason })),
  ]
  return html`
    <div className="wka-card" role="status" data-testid="preset-restore-report" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', borderColor: summary.border, flexShrink: 0, maxHeight: '40vh', overflowY: 'auto' }}>
      <div className="wka-h">
        <h3><span className="mono">${report.restored}</span> · ${summary.text}</h3>
        <button type="button" className="btn-ghost btn-compact" onClick=${onDismiss}>닫기</button>
      </div>
      <div style=${noteStyle}>
        복원 전 상태는 <span className="mono">${report.autosave}</span> 프리셋에 있습니다. 그 프리셋을 복원하면 프롬프트 override 와 Runtime 배정은 되돌아갑니다.
        Keeper instructions 와 lane 은 그 프리셋에 있는 것만 다시 씁니다.
      </div>
      <${Part} title="프롬프트 override" when="바로 적용됩니다." part=${report.prompt_overrides} />
      <${Part} title="Keeper instructions" when="각 Keeper 를 다시 올릴 때 적용됩니다." part=${report.instructions} />
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
        <strong style=${{ fontSize: 'var(--fs-13)' }}>Runtime 배정 · lane</strong>
        <${RuntimeLine} runtime=${report.runtime} />
        <${Skipped} rows=${lanes} />
        ${report.preserved_lane_settings.length > 0 && html`
          <div style=${noteStyle}>프리셋이 기록하지 않아 지금 값을 둔 설정: ${report.preserved_lane_settings.map(s => `${s.lane}.${s.setting}`).join(', ')}</div>
        `}
      </div>
      <div><${DefaultPromptsLine} defaults=${report.default_prompts} /></div>
    </div>
  `
}
