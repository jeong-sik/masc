/**
 * Prompt presets as the server sends them (`Prompt_preset`, #32777).
 *
 * A preset is a named snapshot of the prompt overrides, the keeper
 * instructions and what runtime.toml says of the keeper assignments and the
 * internal jobs, kept under `<base>/.masc/presets/<name>/`.
 *
 * - `Query.presets` counts what each preset holds, and names the
 *   directories it could not read.
 * - `Query.preset(name:)` names everything that preset would
 *   change, whether the saved settings still match the live files, and
 *   whether the default prompt bodies moved since it was saved.
 * - `POST /api/v1/presets/create` snapshots the live state under a new name;
 *   `POST /api/v1/presets` does the same and replaces a preset of that name.
 * - `POST /api/v1/presets/restore` applies the preset, keeps the state from
 *   before as `_autosave` and reports each surface. When runtime.toml does not
 *   take its part, the answer is a 409 or a 422 and nothing was changed.
 * - `POST /api/v1/presets/delete` removes the preset directory.
 *
 * An unknown status word fails the decode, so a new outcome is a change the
 * screen has to learn rather than one it shows as a known word.
 */

import {
  decodeRuntimeConfigCommit,
  decodeCommittedRuntimeExactOutputRegistry,
  type RuntimeConfigCommit,
  type CommittedRuntimeExactOutputRegistryApplication,
} from '../../api/dashboard-runtime'
import { Schema, WireParseError } from '../../lib/wire-schema'

/** `Prompt_preset.autosave_name`: the preset a restore overwrites with the state it replaced. */
export const AUTOSAVE_PRESET = '_autosave'

/** `Prompt_preset.is_valid_name`: `[A-Za-z0-9._-]+`, and neither `.` nor `..`. */
export function isValidPresetName(name: string): boolean {
  return /^[A-Za-z0-9._-]+$/.test(name) && name !== '.' && name !== '..'
}

const nonBlank = Schema.String.pipe(Schema.filter(value => value.trim().length > 0))
const ManifestSchema = Schema.Struct({
  name: nonBlank,
  description: Schema.String,
  created_at: nonBlank,
  override_count: Schema.NonNegativeInt,
  override_keys: Schema.Array(nonBlank),
  keepers: Schema.Array(nonBlank),
  assignment_count: Schema.NonNegativeInt,
  lane_count: Schema.NonNegativeInt,
}).pipe(Schema.filter(row => row.override_count === row.override_keys.length))

const PresetListingSchema = Schema.Struct({
  ok: Schema.Literal(true),
  presets: Schema.Array(ManifestSchema),
  unreadable: Schema.Array(Schema.Struct({ name: Schema.String, reason: Schema.String })),
})

/** A step as a save of the model settings spells it: what it does not set is left out. */
const StepSchema = Schema.Struct({
  service: Schema.String,
  model: Schema.String,
  effort: Schema.optional(Schema.String),
  thinking: Schema.optional(Schema.Boolean),
  accounts: Schema.optional(Schema.Array(Schema.String)),
  request: Schema.optional(Schema.Record({ key: Schema.String, value: Schema.Unknown })),
})

const DefaultPromptsSchema = Schema.Union(
  Schema.Struct({ status: Schema.Literal('unknown', 'matches') }),
  Schema.Struct({
    status: Schema.Literal('differs'),
    changes: Schema.Array(Schema.Struct({
      key: Schema.String,
      saved_sha256: Schema.NullOr(Schema.String),
      current_sha256: Schema.NullOr(Schema.String),
    })),
  }),
)

const SnapshotSchema = Schema.Struct({
  name: Schema.String,
  description: Schema.String,
  created_at: Schema.String,
  prompt_overrides: Schema.Array(Schema.Struct({
    key: Schema.String,
    value: Schema.String,
    bytes: Schema.Int,
    template_variables: Schema.Array(Schema.String),
  })),
  instructions: Schema.Array(Schema.Struct({
    keeper_file: Schema.String,
    bytes: Schema.Int,
    // Null: the reader may not read this Keeper, or it is not registered here.
    text: Schema.NullOr(Schema.String),
  })),
  assignments: Schema.Array(Schema.Struct({ keeper: Schema.String, runtime: Schema.String })),
  lanes: Schema.Array(Schema.Struct({
    job: Schema.String,
    enabled: Schema.Boolean,
    // Null: the job follows the default order.
    steps: Schema.NullOr(Schema.Array(StepSchema)),
    max_output_tokens: Schema.NullOr(Schema.Int),
  })),
})

const SavedSettingsSchema = Schema.Union(
  Schema.Struct({ status: Schema.Literal('matches', 'differs') }),
  Schema.Struct({ status: Schema.Literal('unavailable'), reason: Schema.String }),
)

const JobBackToDefaultSchema = Schema.Struct({
  job: Schema.String,
  on_now: Schema.Boolean,
  // Whether it is on once runtime.toml says nothing of it.
  on_after: Schema.Boolean,
  // What the job goes without then. Null: it runs, or is off.
  lacks: Schema.NullOr(Schema.Literal('OUTPUT_LIMIT', 'MODEL', 'ABLE_ACCOUNT')),
})

const PresetShowSchema = Schema.Struct({
  ok: Schema.Literal(true),
  preset: SnapshotSchema,
  directory: Schema.String,
  saved_settings: SavedSettingsSchema,
  // Null: the server could not read runtime.toml, or take a job out of it.
  jobs_back_to_default: Schema.NullOr(Schema.Array(JobBackToDefaultSchema)),
  default_prompts: DefaultPromptsSchema,
})

const receipt = {
  ok: Schema.Literal(true),
  success: Schema.optional(Schema.Literal(true)),
  error: Schema.optional(Schema.Literal(null)),
  error_code: Schema.optional(Schema.Literal(null)),
}
const PresetSavedSchema = Schema.Struct({ ...receipt, preset: ManifestSchema })
const PresetDeletedSchema = Schema.Struct({ ...receipt, deleted: nonBlank })

const PartResultSchema = Schema.Struct({
  applied: Schema.Array(nonBlank),
  skipped: Schema.Array(Schema.Struct({ key: nonBlank, reason: nonBlank })),
})

const RuntimeOutcomeSchema = Schema.Union(
  Schema.Struct({ effect: Schema.Literal('runtime_commit'), status: Schema.Literal('unchanged') }),
  Schema.Struct({
    effect: Schema.Literal('runtime_commit'),
    status: Schema.Literal('committed'),
    commit: Schema.Unknown,
    exact_output_registry: Schema.Unknown,
    comments_lost: Schema.Boolean,
  }),
)

const RestoreReportSchema = Schema.Struct({
  restored: nonBlank,
  autosave: Schema.String.pipe(Schema.filter(isValidPresetName)),
  prompt_overrides: Schema.Struct({ ...PartResultSchema.fields, effect: Schema.Literal('immediate') }),
  instructions: Schema.Struct({ ...PartResultSchema.fields, effect: Schema.Literal('keeper_restart') }),
  // Read the variant before a struct decoder can discard contradictory commit fields.
  runtime: Schema.Unknown,
  default_prompts: DefaultPromptsSchema,
})

const PresetRestoredSchema = Schema.Struct({ ...receipt, report: RestoreReportSchema })

export type PresetListing = Schema.Schema.Type<typeof PresetListingSchema>
export type PresetSnapshot = Schema.Schema.Type<typeof SnapshotSchema>
export type PresetShow = Schema.Schema.Type<typeof PresetShowSchema>
export type DefaultPrompts = Schema.Schema.Type<typeof DefaultPromptsSchema>
export type JobBackToDefault = Schema.Schema.Type<typeof JobBackToDefaultSchema>
export type PartResult = Schema.Schema.Type<typeof PartResultSchema>
export type RuntimeOutcome = { readonly status: 'unchanged' } | {
  readonly status: 'committed'
  readonly commit: RuntimeConfigCommit
  readonly exact_output_registry: CommittedRuntimeExactOutputRegistryApplication
  readonly comments_lost: boolean
}
export type RestoreReport = Omit<Schema.Schema.Type<typeof RestoreReportSchema>, 'runtime'> & {
  readonly runtime: RuntimeOutcome
}
export type PresetSaved = Schema.Schema.Type<typeof PresetSavedSchema>
export type PresetDeleted = Schema.Schema.Type<typeof PresetDeletedSchema>
export type PresetRestored = { readonly ok: true; readonly report: RestoreReport }

const readSaved = Schema.decodeUnknownSync(PresetSavedSchema)
const readDeleted = Schema.decodeUnknownSync(PresetDeletedSchema)
const readRestored = Schema.decodeUnknownSync(PresetRestoredSchema)
const readRuntime = Schema.decodeUnknownResult(RuntimeOutcomeSchema, { onExcessProperty: 'error' })

function checkTarget(expected: string, actual: string, path: string[]): void {
  if (!isValidPresetName(expected) || actual !== expected) {
    throw new WireParseError([{ path, message: 'Preset receipt does not match the request' }])
  }
}

export function decodePresetSaved(name: string, input: unknown): PresetSaved {
  const saved = readSaved(input)
  checkTarget(name, saved.preset.name, ['preset', 'name'])
  return saved
}

export function decodePresetDeleted(name: string, input: unknown): PresetDeleted {
  const deleted = readDeleted(input)
  checkTarget(name, deleted.deleted, ['deleted'])
  return deleted
}

export function decodePresetRestored(name: string, input: unknown): PresetRestored {
  const { report } = readRestored(input)
  checkTarget(name, report.restored, ['report', 'restored'])
  const outcome = readRuntime(report.runtime)
  if (!outcome.ok) {
    throw new WireParseError(outcome.error.issues.map(issue => ({
      ...issue, path: ['report', 'runtime', ...issue.path],
    })))
  }
  const runtime = outcome.value
  if (runtime.status === 'unchanged') return { ok: true, report: { ...report, runtime: { status: 'unchanged' } } }
  const commit = decodeRuntimeConfigCommit(runtime.commit)
  if (!commit) {
    throw new WireParseError([{ path: ['report', 'runtime', 'commit'], message: 'Invalid runtime.toml commit receipt' }])
  }
  const registry = decodeCommittedRuntimeExactOutputRegistry(runtime.exact_output_registry)
  if (!registry) {
    throw new WireParseError([{ path: ['report', 'runtime', 'exact_output_registry'], message: 'Invalid Exact Output application receipt' }])
  }
  const { comments_lost } = runtime
  return { ok: true, report: { ...report, runtime: { status: 'committed', commit, exact_output_registry: registry, comments_lost } } }
}
