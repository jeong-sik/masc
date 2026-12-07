import { describe, expect, it } from 'vitest'
import { KEEPER_RUNTIME_BLOCKER_CLASSES } from '../types'
import type { Keeper, KeeperRuntimeBlockerClass } from '../types'
import {
  keeperDisplayRuntime,
  keeperDisplayStatus,
  keeperRuntimeBlockerHint,
  keeperRuntimeBlockerLabel,
  keeperWorkPreview,
} from './keeper-runtime-display'

/** Minimal Keeper stub with only the fields relevant to status classification. */
function makeKeeper(overrides: Partial<Keeper> = {}): Keeper {
  return {
    name: 'test-keeper',
    status: 'offline',
    ...overrides,
  } as Keeper
}

describe('keeperDisplayStatus', () => {
  it('returns paused when keeper.paused is true', () => {
    expect(keeperDisplayStatus(makeKeeper({ paused: true }))).toBe('paused')
  })

  it('returns paused over an idle status', () => {
    expect(keeperDisplayStatus(makeKeeper({ status: 'idle', paused: true }), 'idle')).toBe('paused')
  })

  it('returns paused when phase or pipeline carries pause truth', () => {
    expect(keeperDisplayStatus(makeKeeper({ status: 'offline', phase: 'Paused' }))).toBe('paused')
    expect(keeperDisplayStatus(makeKeeper({ status: 'offline', pipeline_stage: 'paused' }))).toBe('paused')
  })

  it('returns unknown for null keeper', () => {
    expect(keeperDisplayStatus(null)).toBe('unknown')
  })

  it('returns unknown for undefined keeper', () => {
    expect(keeperDisplayStatus(undefined)).toBe('unknown')
  })

  it('normalizes non-offline statuses onto the token union', () => {
    // `active` is a wire synonym of `running` (KEEPER_STATUS_ALIASES), so it
    // folds; `idle` is its own token, so it stays. The old behaviour passed
    // the raw string through, which is how `idle` reached the roster as
    // `확인 필요` — it was not a member of KeeperPhaseToken.
    expect(keeperDisplayStatus(makeKeeper({ status: 'active' }))).toBe('running')
    expect(keeperDisplayStatus(makeKeeper({ status: 'idle' }))).toBe('idle')
  })

  it('collapses a status outside the union to unknown rather than leaking it', () => {
    expect(keeperDisplayStatus(makeKeeper({ status: 'banana' }))).toBe('unknown')
  })

  describe('offline refinement into unbooted/stopped', () => {
    it('classifies offline keeper with no activity as unbooted', () => {
      const keeper = makeKeeper({
        status: 'offline',
        turn_count: 0,
      })
      expect(keeperDisplayStatus(keeper)).toBe('unbooted')
    })

    it('classifies inactive keeper with no activity as unbooted', () => {
      const keeper = makeKeeper({
        status: 'inactive',
        turn_count: 0,
      })
      expect(keeperDisplayStatus(keeper)).toBe('unbooted')
    })

    it('classifies offline keeper with turn_count > 0 as stopped', () => {
      const keeper = makeKeeper({
        status: 'offline',
        turn_count: 5,
      })
      expect(keeperDisplayStatus(keeper)).toBe('stopped')
    })

    it('classifies offline keeper with all activity signals as stopped', () => {
      const keeper = makeKeeper({
        status: 'offline',
        turn_count: 10,
      })
      expect(keeperDisplayStatus(keeper)).toBe('stopped')
    })

    it('uses lifecycle_phase over a phase that says Running when status is offline', () => {
      const keeper = makeKeeper({
        status: 'offline',
        phase: 'Running',
        lifecycle_phase: 'Stopped',
      })
      expect(keeperDisplayStatus(keeper)).toBe('stopped')
    })

    it('reads exact Offline lifecycle as unbooted', () => {
      const keeper = makeKeeper({
        status: 'offline',
        lifecycle_phase: 'Offline',
      })
      expect(keeperDisplayStatus(keeper)).toBe('unbooted')
    })

    it('shows the registry phase when status says offline but the phase is Running', () => {
      const keeper = makeKeeper({
        status: 'offline',
        phase: 'Running',
        turn_count: 12,
      })
      expect(keeperDisplayStatus(keeper)).toBe('running')
    })

    it.each([
      ['Crashed', 'crashed'],
      ['Restarting', 'restarting'],
    ] as const)('shows phase %s when status says offline', (phase, expected) => {
      const keeper = makeKeeper({
        status: 'offline',
        phase,
        turn_count: 3,
      })
      expect(keeperDisplayStatus(keeper)).toBe(expected)
    })

    it('lets terminal lifecycle override stale active status', () => {
      const keeper = makeKeeper({
        status: 'active',
        phase: 'Running',
        lifecycle_phase: 'Stopped',
      })
      expect(keeperDisplayStatus(keeper)).toBe('stopped')
    })
  })
})

describe('keeperDisplayRuntime', () => {
  it('prefers runtime_canonical then selected_runtime_canonical', () => {
    expect(
      keeperDisplayRuntime({
        runtime_canonical: 'agentCore.primary',
        selected_runtime_canonical: 'agentCore.secondary',
        runtime_id: 'legacy.runtime',
      }),
    ).toEqual({ label: 'Runtime', value: 'agentCore.primary' })
    expect(
      keeperDisplayRuntime({
        selected_runtime_canonical: 'agentCore.secondary',
        runtime_id: 'legacy.runtime',
      }),
    ).toEqual({ label: 'Runtime', value: 'agentCore.secondary' })
  })

  it('falls back to runtime_id', () => {
    expect(keeperDisplayRuntime({ runtime_id: 'keeper_unified' })).toEqual({
      label: 'Runtime',
      value: 'keeper_unified',
    })
  })

  it('returns null for missing or blank runtime evidence', () => {
    expect(keeperDisplayRuntime(null)).toBeNull()
    expect(
      keeperDisplayRuntime({
        runtime_canonical: ' ',
        selected_runtime_canonical: '',
        runtime_id: ' ',
      }),
    ).toBeNull()
  })

  it('does not use raw model fields as runtime evidence', () => {
    expect(
      keeperDisplayRuntime(
        makeKeeper({
          active_model_label: 'deepseek-v4-flash',
          active_model: 'claude-sonnet-4',
          model: 'fallback',
        }),
      ),
    ).toBeNull()
  })
})

describe('keeperRuntimeBlockerLabel', () => {
  it('labels backend-emitted terminal keeper failure classes', () => {
    expect(keeperRuntimeBlockerLabel('provider_runtime_error')).toBe(
      '런타임 호출 오류',
    )
    expect(keeperRuntimeBlockerLabel('runtime_exhausted')).toBe('런타임 후보 소진')
    expect(keeperRuntimeBlockerLabel('official_client_recovery_required')).toBe('공식 클라이언트 세션 복구 필요')
  })

  it('labels registry-derived and runtime-candidate failure classes', () => {
    expect(keeperRuntimeBlockerLabel('fiber_unresolved')).toBe('Fiber 미해결')
    expect(keeperRuntimeBlockerLabel('heartbeat_failures')).toBe('하트비트 실패')
    expect(keeperRuntimeBlockerLabel('turn_failures')).toBe('턴 실패 반복')
    expect(keeperRuntimeBlockerLabel('exception')).toBe('런타임 예외')
  })

  it('labels a configuration error and an operator stop', () => {
    expect(keeperRuntimeBlockerLabel('turn_configuration_error')).toBe('실행 설정 오류')
    expect(keeperRuntimeBlockerLabel('operator_interrupt')).toBe('운영자가 턴을 멈춤')
  })

  it('SSOT regression guard — every literal in KEEPER_RUNTIME_BLOCKER_CLASSES has a non-null label', () => {
    for (const cls of KEEPER_RUNTIME_BLOCKER_CLASSES) {
      expect(keeperRuntimeBlockerLabel(cls), `missing label for ${cls}`).not.toBeNull()
      // A label that repeats the wire string satisfies the check above while
      // telling the operator nothing they did not already see.
      expect(keeperRuntimeBlockerLabel(cls), `${cls} is labelled with its own wire string`).not.toBe(cls)
    }
  })
})

describe('keeperRuntimeBlockerHint', () => {
  it('explains runtime terminal failures when no summary is available', () => {
    expect(
      keeperRuntimeBlockerHint(makeKeeper({
        runtime_blocker_class: 'provider_runtime_error',
        runtime_blocker_summary: 'provider_runtime_error',
      })),
    ).toBe('런타임 호출 경계가 keeper 진행 전에 실패했습니다.')
  })

  it('explains recoverable tool-route failures when no summary is available', () => {
    expect(
      keeperRuntimeBlockerHint(makeKeeper({
        runtime_blocker_class: 'runtime_exhausted',
        runtime_blocker_summary: 'runtime_exhausted',
      })),
    ).toBe('런타임 후보가 모두 소진되어 runtime 상태 확인이 필요합니다.')
  })

  it('returns a summary that differs from the class as written', () => {
    expect(
      keeperRuntimeBlockerHint(makeKeeper({
        runtime_blocker_class: 'fiber_unresolved',
        runtime_blocker_summary: 'Provider turn timed out.',
      })),
    ).toBe('Provider turn timed out.')
    expect(
      keeperRuntimeBlockerHint(makeKeeper({
        runtime_blocker_class: 'heartbeat_failures',
        runtime_blocker_summary:
          'Heartbeat failed 8 times in a row; operator investigation is required before restart.',
      })),
    ).toBe(
      'Heartbeat failed 8 times in a row; operator investigation is required before restart.',
    )
  })

  const registryBlockerHintCases: Array<[KeeperRuntimeBlockerClass, string]> = [
    [
      'heartbeat_failures',
      '하트비트 실패가 누적되어 keeper 생존 상태 확인이 필요합니다.',
    ],
    [
      'turn_failures',
      '턴 실패가 반복되어 최근 실행 오류 확인이 필요합니다.',
    ],
    [
      'exception',
      'Keeper 런타임 예외가 기록되어 로그와 최근 turn 상태 확인이 필요합니다.',
    ],
  ]

  it.each(registryBlockerHintCases)(
    'explains registry-derived blocker %s when no summary is available',
    (blockerClass, expected) => {
      expect(
        keeperRuntimeBlockerHint(makeKeeper({
          runtime_blocker_class: blockerClass,
          runtime_blocker_summary: blockerClass,
        })),
      ).toBe(expected)
    },
  )
})

describe('keeperWorkPreview', () => {
  it('prefers a message output over the proactive preview', () => {
    expect(
      keeperWorkPreview(
        makeKeeper({
          recent_output_preview: '메시지 출력',
          last_proactive_preview: 'proactive',
        }),
      ),
    ).toBe('메시지 출력')
  })

  it('surfaces last_proactive_preview when message previews are empty', () => {
    // The proactive-only keeper: no broadcast (recent_output/input empty), no
    // current_task — work lives solely in last_proactive_preview.
    expect(
      keeperWorkPreview(
        makeKeeper({
          recent_output_preview: '',
          recent_input_preview: null,
          last_proactive_preview: 'Continuation checkpoint saved.',
        }),
      ),
    ).toBe('Continuation checkpoint saved.')
  })

  it('returns null when no signal exists', () => {
    expect(keeperWorkPreview(makeKeeper({}))).toBeNull()
    expect(keeperWorkPreview(null)).toBeNull()
    expect(keeperWorkPreview(undefined)).toBeNull()
  })
})
