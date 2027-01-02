(** Cross-cutting utilities used by many MASC subsystems.

    Kept small and dependency-light so every module can depend on it
    without introducing cycles. *)

val protect :
  module_name:string ->
  finally_label:string ->
  finally:(unit -> unit) ->
  (unit -> 'a) ->
  'a
(** Like [Fun.protect], but a failing [finally] is logged under [module_name]
    and [finally_label] instead of replacing the exception of the body. When
    the body returned normally, the failure is also re-raised if
    [MASC_STRICT_FINALIZERS] is a true word ({!String_util.bool_of_word}).
    [Eio.Cancel.Cancelled] from [finally] is
    always re-raised. *)

val masc_dirname : string
(** SSOT directory name for MASC runtime state. Value is [".masc"].
    Call sites MUST reference this constant (or {!masc_dir_from_base_path})
    rather than inlining the literal — see #9571. *)

val current_tasks_dirname : string
(** Directory of current Task selections keyed by canonical actor. *)

val logs_dirname : string
(** Runtime log directory under the MASC state root. *)

val cache_dirname : string
(** Ephemeral host render/cache directory under the MASC state root. *)

val patchbay_dirname : string
(** Patchbay receipt, walk-answer, walk-receipt, and walk-run directory under
    the MASC state root. *)

val connectors_dirname : string
(** Directory holding per-channel connector state under the MASC state root. *)

val owner_lease_dirname : string
(** Directory beside [<base_path>/.masc] that holds the BasePath owner lease
    when no lease root is configured. Value is [".masc-owner"]. *)

val searxng_dirname : string
(** The directory under [.masc] that is mounted into the SearXNG container as
    [/etc/searxng]. *)

val dos_dirname : string
(** The DOS machine's directory under [.masc]: its programs, saves and
    checkpoints. Value is ["dos"]. *)

val msx_dirname : string
(** The MSX machine's directory under [.masc]: its BIOS and cartridges.
    Value is ["msx"]. *)

val masc_dir_from_base_path : base_path:string -> string
(** [masc_dir_from_base_path ~base_path] is
    [Filename.concat base_path masc_dirname]. Canonical way to spell
    [<base_path>/.masc]. *)

val base_path_of_masc_subdir : string -> string option
(** The base path a directory belongs to: the parent of the nearest
    {!masc_dirname} on the way up from it, itself included. [None] for a path
    with none. The path is read as text, and the disk is not asked. *)

val keepers_runtime_dirname : string
(** OUTPUT root segment for server-written keeper runtime state. Single literal
    behind both keeper-dir SSOT functions; the input/output relocation flips it. *)

val config_keepers_dirname : string
(** The folder of Keeper declarations under a config root. It is not
    {!keepers_runtime_dirname}, which a relocation changes. *)

val workspace_connection_file : string
(** ["connection.toml"]: a workspace's desired HTTP port under its config root,
    and the name of the copy shipped in the embedded [config/] tree. masc reads
    the shipped copy in place when a workspace has no file of its own, and never
    seeds it: a workspace's own file records a port that was chosen for it. *)

val patch_templates_dirname : string
(** ["patch-templates"]: the directory of the embedded [config/] tree that
    holds the patch templates the server offers. masc reads them from the
    binary in place and never seeds them. *)

val slack_templates_dirname : string
(** ["slack-templates"]: the directory of the embedded [config/] tree that
    holds Slack Block Kit templates a Keeper fills. Read from the binary in
    place for the same reason as {!patch_templates_dirname}. *)

val model_services_file : string
(** ["model-services.toml"]: the file of the embedded [config/] tree that lists
    the services an account can be connected to. Read from the binary in place
    for the same reason as {!patch_templates_dirname}. *)

val identity_dirname : string
(** ["identity"]: the directory of the embedded [config/] tree that holds
    shipped Keeper OAuth provider declarations. Synced onto the runtime config
    root on server boot by [Managed_asset_sync.Identity] (with a SHA-256
    manifest), never blindly copied by fresh-root seeding. *)

val identity_client_setup_dirname : string
(** ["identity-client-setup"]: shared OAuth client setup guides referenced by
    provider declarations. Synced on server boot by
    [Managed_asset_sync.Identity_client_setup], never seeded verbatim. *)

val identity_overrides_dirname : string
(** ["identity-overrides"]: operator-owned per-provider declaration overrides
    under the runtime config root. Takes precedence over shipped declarations
    and is never overwritten by distribution upgrades. *)

val seeds_into_fresh_config_root : string -> bool
(** Whether a distribution config asset may be written into a fresh runtime
    config root. Takes an asset path relative to the embedded
    [config/] tree ([runtime.toml], [prompts/keeper.md]) or a bare top-level
    entry name, so the filesystem seed and the embedded seed answer from one
    place.

    [false] for keeper manifests — the roster is declared per workspace, and a
    fresh workspace starts with none — for [dune], a build input rather than
    runtime config, for [keeper.env], the retired
    deploy-time credential file, which must never seed fresh roots, for
    {!identity_dirname} and {!identity_client_setup_dirname}, which are owned
    and converged by [Managed_asset_sync] on server boot rather than seeded
    without a manifest, and for the top-level {!workspace_connection_file},
    {!model_services_file}, {!patch_templates_dirname} and
    {!slack_templates_dirname}, which are read from the binary in place. *)

val keepers_runtime_dir_of_base : base_path:string -> string
(** [<base_path>/.masc/keepers] for callers holding only a [base_path].
    Low-level SSOT that avoids the Workspace dependency cycle
    [Workspace.keepers_runtime_dir] would impose. *)

(** A channel connector whose in-process gateway keeps files of its own:
    channel bindings, the binding audit and poll cursors. *)
type connector_state =
  | Connector_discord
  | Connector_imessage
  | Connector_slack
  | Connector_telegram

val connector_state_dir_of_base : base_path:string -> connector_state -> string
(** [<base_path>/.masc/connectors/<kind>], where [<kind>] is [discord],
    [imessage], [slack] or [telegram]. The default directory of every file the
    connector's gateway writes. A path the operator sets through the
    connector's own environment or runtime.toml override does not pass through
    here. *)

val connector_bindings_filename : string
(** The channel→Keeper binding store in {!connector_state_dir_of_base}:
    ["bindings.json"]. *)

val connector_binding_audit_filename : string
(** The binding audit log in {!connector_state_dir_of_base}:
    ["binding_audit.jsonl"]. *)

type keeper_runtime_store =
  | Keeper_tool_usage
  | Keeper_runtime_manifests
  | Keeper_metrics
  | Keeper_execution_receipts
  | Keeper_turn_records
  | Keeper_provider_inputs
  | Keeper_provider_input_message_rows
  | Keeper_prompt_captures
  | Keeper_memory_recall_artifacts
  | Keeper_reaction_ledger
  | Keeper_trajectories
  | Keeper_shutdown_operations
  | Keeper_configuration_removals
(** Canonical child-store names under {!keepers_runtime_dirname}. *)

val keeper_runtime_store_dirname : keeper_runtime_store -> string
val keeper_runtime_stores : keeper_runtime_store list

type keeper_runtime_store_placement =
  | Keeper_scoped_dated
      (** [keepers/<name>/<store>/YYYY-MM/DD.jsonl]. Grows without bound, so
          both the startup pass and the 24h pass prune it by age. *)
  | Keeper_scoped_versioned
      (** [keepers/<name>/<store>/v<N>/]. A schema change moves to the next
          directory and the previous one is simply never read again, which is
          what a hard cut is supposed to look like. *)
  | Keeper_scoped_rotated
      (** [keepers/<name>/<store>/<file>.jsonl] plus numeric rotations. The
          flat-file pass owns these, not the dated one. *)
  | Keepers_root_scoped
      (** [keepers/<store>/<file>]: beside the keeper directories, so a reader
          that walks [keepers/] must not take it for a keeper. No retention
          pass owns it. *)
  | Workspace_scoped
      (** [<masc root>/<store>]: named here for the dirname, but not written
          under [keepers/]. *)

val keeper_runtime_store_placement
  :  keeper_runtime_store
  -> keeper_runtime_store_placement
(** Where a store puts its files, and therefore which retention pass owns it.

    A store has to say where it lives, and the match is exhaustive, so the next
    one cannot be added without answering. *)

val keepers_root_store_dirnames : string list
(** Directory names of the stores placed [Keepers_root_scoped]: they sit
    beside the keeper directories under [keepers/], so no keeper may take one
    of these names. *)

val is_keepers_root_store_dirname : string -> bool
(** Whether [name] is one of {!keepers_root_store_dirnames}, ignoring ASCII
    case: on a case-insensitive filesystem (macOS APFS by default)
    [keepers/Tool_Usage] is the same directory as [keepers/tool_usage]. *)

val secrets_dirname : string
(** The folder of [.masc] with a folder of secrets for each Keeper, under its
    name, and the three folders below beside them. Value is ["secrets"]. *)

val shared_secrets_dirname : string
(** The folder of [.masc/secrets] that every Keeper receives beside its own.
    Value is ["base"]. *)

val webhook_grants_dirname : string
(** The folder of [.masc/secrets] with the keys the owners of Keepers approved
    for webhook connections. Value is ["webhook-keepers"]. *)

val webhook_installation_keys_dirname : string
(** The folder of [.masc/secrets] with the webhook keys of whole
    installations. Value is ["lane-webhooks"]. *)

val auth_dir_from_base_path : base_path:string -> string
(** [<base_path>/.masc/auth]. SSOT path so {!Auth} and
    {!Keeper_identity} can both compute it without depending on each
    other (RFC P2 cycle-break prep). *)

val max_tool_result_wire_bytes : int
(** Ceiling for one tool result on the wire, below which an official-client
    CLI does not spill it to a file the Keeper cannot read.

    Bounds both halves of externalization: what becomes a blob, and how much
    of a blob one read returns, and it is the only ceiling on a tool result.
    A separate 64KB constant once carried both, which made a read of an
    externalized result exactly the size that gets spilled.

    It does not bound how much output the runtime accepts from a subprocess —
    that is {!max_process_capture_head_bytes} + {!max_process_capture_tail_bytes}.
    Conflating the two is what let a single [Execute] call retain 590MB. *)

val max_agent_core_inline_result_bytes : int
(** How much of one tool result MASC carries inline when it owns the wire.

    An agent-core lane has no CLI between the model and the result, so nothing
    spills and the reason {!max_tool_result_wire_bytes} is low does not apply.
    Bounding context growth is the only job left, so this is a separate number
    rather than the same one scaled.

    Applying the lower ceiling here turned a result the model could have read
    into a blob it had to fetch back, inside the same turn that produced it. *)

val max_process_capture_head_bytes : int
(** Bytes retained from the {e start} of one captured subprocess stream.
    Backed by a growable buffer, so this budget costs nothing until output
    actually reaches it. *)

val max_process_capture_tail_bytes : int
(** Bytes retained from the {e end} of one captured subprocess stream.
    Backed by a ring allocated eagerly at this size, so it is set to the
    256KB scale the dashboard already pays per keeper rather than to the
    head budget.

    Head + tail is the acceptance ceiling for a single stream. claude-code's
    comparable ceiling is 64 MiB, but it streams bash output to a file on
    disk while MASC retains the capture in memory for the turn, so the
    ceiling here is lower. The drainer keeps reading past the ceiling so the
    exit status and the tail (where failures report) stay exact; only
    retention is bounded, so memory is O(head + tail) rather than
    O(output). Elided bytes are reported by {!Exec_buffer.render}'s
    truncation marker rather than dropped silently. *)

val safe_filename : string -> string
(** Fold a value into one path component: lowercase, keep [a-z0-9._-], and
    escape anything else as [_XX]. Every layer that turns a name into a file
    name goes through this, so a name cannot mean two files. *)

val tool_call_read_index_basename : string
(** File name of the active derived SQLite read index ([read-index-v11.sqlite3])
    that [Keeper_tool_call_index] stores inside [<masc root>/tool_calls/].
    Versioned so mixed-version v10 readers ([read-index.sqlite3]) never open or
    contend with v11's database or sidecar lifecycle. Shared so the index owner
    and durable-source scanners agree on one spelling. *)

val is_tool_call_read_index_file : string -> bool
(** Whether [path] (or a bare file name) names {!tool_call_read_index_basename},
    the legacy v10 [read-index.sqlite3], or one of the sidecar files SQLite
    creates beside either while the WAL or rollback journal is active
    ([-wal], [-shm], [-journal]). *)

val tool_call_continuity_dirname : string
(** Directory inside [<masc root>/tool_calls/] where [Keeper_tool_call_index]
    keeps its record of each day file. *)

val activity_sequence_filename : string
(** File inside [<masc root>/activity-events/] where [Activity_graph] keeps the
    number of the last event. *)

val activity_lock_name : string
(** The path inside [<masc root>/activity-events/] whose lock file the writers
    of [Activity_graph] take. *)

val is_activity_side_file : string -> bool
(** Whether [name] is {!activity_sequence_filename} or that lock file. *)

val chat_operation_store_basename : string
(** File name of the authoritative SQLite operation store that
    [Keeper_chat_operation_store] keeps at
    [<masc root>/keepers/<keeper>/chat-operations.sqlite3]. Shared so the store
    owner and durable-source scanners agree on one spelling. *)

val is_chat_operation_store_sidecar_file : string -> bool
(** Whether [path] (or a bare file name) names one of the SQLite WAL or
    rollback-journal sidecar files beside {!chat_operation_store_basename}
    ([-wal], [-shm], [-journal]). Unlike {!is_tool_call_read_index_file}, the
    database file itself is authoritative and must be inspected rather than
    skipped. *)

val auth_dirname : string
(** The directory {!auth_dir_from_base_path} names below [<base>/.masc]. *)

val sqlite_wal_suffix : string
(** The suffix SQLite gives a database's write-ahead log. *)

val sqlite_shm_suffix : string
(** The suffix SQLite gives a database's shared-memory index. *)

val sqlite_journal_suffix : string
(** The suffix SQLite gives a database's rollback journal. *)

val recovery_mirror_suffix : string
(** The suffix of the last good copy a ledger keeps beside itself. *)

val tui_dirname : string
(** The TUI's directory below [<base>/.masc]. *)

val tui_music_dirname : string
(** The TUI music player's directory below [<base>/.masc]. *)

val tui_exports_dirname : string
(** Where the TUI saves a copy of an artifact, below [<base>/.masc], when there
    is no Downloads folder. *)

val tui_account_login_filename : string
(** The TUI's pending account login below [<base>/.masc]. *)

val tui_play_pending_filename : string
(** The TUI's pending Play requests below [<base>/.masc]. *)

val tui_artifact_share_pending_filename : string
(** The TUI's pending artifact shares below [<base>/.masc]. *)
