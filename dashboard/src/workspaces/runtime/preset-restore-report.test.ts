import { describe, expect, it } from 'vitest'
import { restoreSummary } from './preset-restore-report'
import { decodePresetRestored, type RestoreReport } from './presets-wire'
import { committedRuntime, restored } from './presets-wire.test-fixture'

// The fixture's report skips one keeper; these start from a report with
// nothing skipped and change one thing at a time.
function report(runtime: unknown): RestoreReport {
  const base = restored('default', runtime)
  return decodePresetRestored('default', {
    ...base,
    report: {
      ...base.report,
      instructions: { ...base.report.instructions, skipped: [] },
    },
  }).report
}

const commitFields = committedRuntime.commit
const settledCommit = {
  ...committedRuntime,
  commit: { ...commitFields, durability: 'durable', durability_detail: null, warnings: [] },
  exact_output_registry: { status: 'applied', requires_restart: false },
}

describe('restoreSummary', () => {
  it('says the restore is done when nothing was skipped and runtime.toml did not change', () => {
    expect(restoreSummary(report({ effect: 'runtime_commit', status: 'unchanged' })).tone).toBe('success')
  })

  it('says the restore is done when the runtime commit is confirmed and the exact-output lanes were applied', () => {
    expect(restoreSummary(report(settledCommit)).tone).toBe('success')
  })

  it('asks the operator to check when the runtime commit is unconfirmed', () => {
    const summary = restoreSummary(report(committedRuntime))
    expect(summary.tone).toBe('warning')
    expect(summary.text).toBe('복원 결과를 확인해 주세요')
  })

  it('asks the operator to check when comments went with what was rewritten', () => {
    expect(restoreSummary(report({ ...settledCommit, comments_lost: true })).text).toBe('복원 결과를 확인해 주세요')
  })

  it('asks the operator to check when the internal jobs do not run, not when the file has none', () => {
    const unpublished = (reason: string | null) => restoreSummary(report({
      ...settledCommit, exact_output_registry: { status: 'unpublished', requires_restart: false, reason },
    }))
    expect(unpublished('verifier_exact has no usable slot').text).toBe('복원 결과를 확인해 주세요')
    expect(unpublished(null).tone).toBe('success')
  })
})
