import type {
  CommittedRuntimeTomlConfig,
  CommittedRuntimeSkillApplication,
  RuntimeTomlConfig,
} from '../api/dashboard-runtime'

type RuntimeTomlConfigFixtureInput = Omit<RuntimeTomlConfig, 'path' | 'source_revision'> & {
  path: string
}

interface CommittedRuntimeTomlConfigFixtureOptions {
  readonly order?: string
  readonly durability?: CommittedRuntimeTomlConfig['commit']['durability']
  readonly skills?: CommittedRuntimeSkillApplication
  readonly routing?: CommittedRuntimeTomlConfig['application']['routing']
  readonly keeperOverlay?: CommittedRuntimeTomlConfig['application']['keeper_overlay']
  readonly exactOutputRegistry?: CommittedRuntimeTomlConfig['application']['exact_output_registry']
}

const defaultRouting: CommittedRuntimeTomlConfig['application']['routing'] = {
  status: 'applied',
  requires_restart: false,
  applied_at: null,
}

const defaultKeeperOverlay: CommittedRuntimeTomlConfig['application']['keeper_overlay'] = {
  status: 'not_configured',
  requires_restart: false,
  applied_at: null,
  configured_count: 0,
  pending_keys: [],
  applied_keys: [],
  preempted_keys: [],
}

export function committedRuntimeTomlConfigFixture(
  config: RuntimeTomlConfigFixtureInput,
  options: CommittedRuntimeTomlConfigFixtureOptions = {},
): CommittedRuntimeTomlConfig {
  const sourceRevision = 'a'.repeat(64)
  const application = config.application
  const skills = options.skills ?? {
    state: 'published',
    input_source_revision: sourceRevision,
    snapshot_revision: 'skill-snapshot-revision',
    catalog_revision: 'skill-catalog-revision',
    config_state: 'configured',
  }

  return {
    ...config,
    ok: true,
    source_revision: sourceRevision,
    state: 'committed',
    commit: {
      source_revision: sourceRevision,
      order: options.order ?? '7',
      ...(options.durability === 'unconfirmed'
        ? { durability: 'unconfirmed' as const, durability_detail: 'fixture directory sync uncertainty' }
        : { durability: 'durable' as const, durability_detail: null }),
      warnings: [],
      ignored_legacy_keys: [],
    },
    application: {
      operation: application?.operation ?? 'test_write',
      routing: options.routing ?? defaultRouting,
      keeper_overlay: options.keeperOverlay ?? defaultKeeperOverlay,
      skills,
      exact_output_registry: options.exactOutputRegistry
        ?? { status: 'applied', requires_restart: false },
    },
  }
}
