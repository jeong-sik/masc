// Preset answers in the shape `Server_routes_http_routes_presets` and
// `Prompt_preset.*_to_json` write them, extra fields included.

export const manifest = (name: string, extra: Record<string, unknown> = {}) => ({
  schema_version: 3,
  name,
  description: `${name} description`,
  created_at: '2026-10-07T02:15:46Z',
  override_count: 1,
  override_keys: ['keeper.worldview'],
  keepers: ['code-reviewer', 'muse'],
  assignment_count: 2,
  lane_count: 2,
  ...extra,
})

export const listing = (names: readonly string[], unreadable: readonly unknown[] = []) => ({
  ok: true,
  presets: names.map(name => manifest(name)),
  unreadable,
})

export const snapshot = (name: string) => ({
  schema_version: 3,
  name,
  description: `${name} description`,
  created_at: '2026-10-07T02:15:46Z',
  default_revisions: null,
  prompt_overrides: [{
    key: 'keeper.worldview',
    value: '<world>\n잘한 일은 증거로 남긴 일이다.\n</world>',
    bytes: 52,
    authored_against: 'abc',
    template_variables: [],
  }],
  instructions: [
    { keeper_file: 'code-reviewer', bytes: 12, text: 'review code.' },
    { keeper_file: 'muse', bytes: 11, text: 'write well.' },
  ],
  assignments: [
    { keeper: 'code-reviewer', runtime: 'claude_code.sonnet' },
    { keeper: 'muse', runtime: 'glm-coding.glm-5.3' },
  ],
  lanes: [
    {
      job: 'verifier_exact',
      steps: [
        { service: 'claude-code', model: 'claude-opus-5-6', effort: 'high', accounts: ['second'] },
        { service: 'zai', model: 'glm-5.3-flash', thinking: false, request: { temperature: 0.2 } },
      ],
      enabled: true,
      max_output_tokens: 4096,
    },
    { job: 'librarian_exact', steps: null, enabled: false, max_output_tokens: null },
  ],
})

export const show = (name: string, extra: Record<string, unknown> = {}) => ({
  ok: true,
  preset: snapshot(name),
  directory: `/workspace/.masc/presets/${name}`,
  saved_settings: { status: 'differs' },
  jobs_back_to_default: [
    { job: 'hitl_auto_judge', on_now: true, on_after: true, lacks: null },
    { job: 'candle_appraiser', on_now: false, on_after: true, lacks: null },
    { job: 'workspace_memory_reader', on_now: true, on_after: false, lacks: null },
    { job: 'librarian_memory', on_now: true, on_after: true, lacks: 'OUTPUT_LIMIT' },
    { job: 'verifier_exact', on_now: true, on_after: true, lacks: 'ABLE_ACCOUNT' },
  ],
  default_prompts: { status: 'unknown', changes: [] },
  ...extra,
})

export const restored = (name: string, runtime: unknown = { effect: 'runtime_commit', status: 'unchanged' }) => ({
  ok: true,
  report: {
    restored: name,
    autosave: '_autosave',
    prompt_overrides: { effect: 'immediate', applied: ['keeper.worldview'], skipped: [] },
    instructions: {
      effect: 'keeper_restart',
      applied: ['code-reviewer'],
      skipped: [{ key: 'muse', reason: 'keeper TOML not found' }],
    },
    runtime,
    default_prompts: { status: 'matches', changes: [] },
  },
})

export const committedRuntime = {
  effect: 'runtime_commit',
  status: 'committed',
  commit: {
    source_revision: 'a'.repeat(64),
    order: '7',
    durability: 'unconfirmed',
    durability_detail: 'parent directory sync failed',
    warnings: [{ code: 'runtime_config_lock_release_unconfirmed', detail: 'flock release returned EIO' }],
  },
  exact_output_registry: { status: 'unpublished', requires_restart: false, reason: 'verifier_exact has no usable slot' },
  comments_lost: false,
}
