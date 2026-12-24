(** Contract 4 — Fleet Candle Ledger ([GET /api/v1/candle/ledger]) &
    Categorized TOML Config Schema/Patch API
    ([GET /api/v1/config/schema], [POST /api/v1/config/patch]).

    - Reuses {!Candle_ledger}, {!Candle_balance}, {!Candle_config},
      {!Candle_event}, {!Keeper_runtime_setting_registry},
      {!Keeper_runtime_config}, {!Keeper_types_profile}, {!Toml_line_editor},
      {!Secret_patterns}, and {!Fs_compat.save_file_atomic}.
    - Zero raw secrets are ever serialized on schema reads or patch diffs.
    - Comment-preserving line edits produce a unified diff for [dry_run: true]
      and snapshot backups returning [snapshot_id] on atomic [dry_run: false]
      commits. *)

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create
  | Target_group of string
(** [Target_group id] is the group file [groups/<id>.toml], edited through the
    same schema and PATCH path as a Keeper file (RFC keeper-group D6). *)

type config_category =
  | Cat_runtime_providers
  | Cat_routing_failover
  | Cat_keepers_autonomy
  | Cat_sandbox_infra
  | Cat_memory_knowledge
  | Cat_economy_connectors
  | Cat_observability_ops

val all_config_categories : config_category list
val config_category_to_string : config_category -> string

type provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

val provenance_to_string : provenance -> string

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

val reload_scope_to_string : reload_scope -> string

val classify_runtime_key_reload_scope :
  ?known_provider_ids:(string, unit) Hashtbl.t ->
  string ->
  reload_scope
(** Classify a non-Registry [runtime.toml] key as {!Hot_reload} only when it
    belongs to a section republished into {!Runtime}'s materialized state by
    {!Runtime.commit_config_text_locked} ([providers], [models], [runtime],
    [media_readers], [browser], [machines], [typesafeai], [keeper_readers],
    [lsp.servers], or a declared provider binding table), to [fusion], which
    [Fusion_config_loader.load] reads from the file at each deliberation, or
    is a connector key synced live after
    [Target_runtime] patch commit ([slack.enabled], [slack.trigger_policy],
    [discord.trigger_policy]), and {!Restart_required} otherwise (including
    process-lifetime bind/port/storage/pool/TLS settings and non-reloaded
    sections such as [sandbox.*], [exec.ssh.*], [voice.*],
    [turn.*], [memory.*], and [board.*]). *)

val is_secret_key : string -> bool
(** True for keys whose raw values must always be masked (API keys, auth
    headers, cookies, sessions, HMAC/signing keys, tokens, passwords, secrets,
    private keys). *)

val redact_value_secrets : string -> string
(** Redact secret patterns, URL userinfo ([user:pass@]), and sensitive URL
    query parameters ([?key=], [?token=], [?api_key=], etc.) from a scalar
    value or TOML line. *)

val compute_unified_diff :
  before_label:string ->
  after_label:string ->
  before:string ->
  after:string ->
  string * Yojson.Safe.t list
(** Deterministic, secret-redacted line-level unified diff returning
    [(unified_diff_text, structured_hunks_json)]. *)

val parse_target :
  target:string option ->
  keeper:string option ->
  (config_target, string * string) result
(** Strict parser accepting [runtime], [keeper:<name>], [keeper] + [keeper=<name>],
    [keeper_create], or [group:<id>]. *)

val candle_ledger_json :
  ?now:float ->
  ?limit:int ->
  ?keeper:string ->
  base_path:string ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** [keeper] scopes balances and recent wallet events before [limit]. Event
    sequence numbers, supply, diagnostics and the total count remain global. *)

val config_schema_json :
  ?now:float ->
  base_path:string ->
  target:config_target ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/config/schema]. *)

val max_retained_config_snapshots : int
(** Number of newest regular [snap-*.toml] backup snapshots retained after a
    successful [dry_run: false] {!config_patch_json} commit. *)

val prune_config_snapshots : snaps_dir:string -> keep:int -> int
(** Best-effort retention pruning for [snaps_dir]. Considers only regular files
    ([Unix.S_REG] via [Unix.lstat]) whose basename starts with ["snap-"] and
    ends with [".toml"], orders them newest-first by [(mtime desc, name desc)],
    keeps the first [max 0 keep], and unlinks the rest while skipping symlinks,
    directories, special files, and unrelated filenames. Returns the count of
    unlinked snapshots; missing directories and per-entry unlink errors do not
    raise. *)

val config_patch_json :
  ?now:float ->
  config:Workspace.config ->
  actor:string ->
  caller:Server_auth_context.caller_context option ->
  body_str:string ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Handler for [POST /api/v1/config/patch]. Supports [dry_run: true] unified
    diff preview and [dry_run: false] atomic commit via
    {!Fs_compat.save_file_atomic} with backup [snapshot_id]. A committed
    [keeper_create] that passes every check registers the name as an operator
    Keeper with [caller] as its author
    ({!Server_operator_keeper_owner.ensure_registered}) before it writes the
    definition, and writes nothing when that is refused. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Register [/api/v1/candle/ledger], [/api/v1/config/schema], and
    [/api/v1/config/patch]. *)
