(** Keeper_runtime_config — load startup runtime env seeding from
    [<resolved config root>/runtime.toml].

    Per-base-path config for transport liveness, capacity, WebSearch
    provider selection, and other startup-scoped runtime parameters that
    previously lived only in environment variables. Closes the architectural gap
    where tools/Keeper instructions/runtime are per-base-path but selected runtime tuning
    was global.

    Precedence (highest first):
      1. Process env var (caller override, e.g. CI/test)
      2. TOML value from [<resolved config root>/runtime.toml]
      3. Hardcoded default in the owning [Env_config_*] reader.

    A row the registry declares [Toml_only] has no step 1: the process
    environment is not read for it, so the shell that started the server
    cannot change what the file says. {!load_and_apply} declares those names to
    {!Config_boot_overrides} before it reads anything; a name read before that
    call is read with the process environment first.

    The TOML loader runs at server startup, after OCaml module initialization.
    It stores boot defaults in a process-local override table; TOML-backed
    readers resolve that table when called instead of caching module-load
    values. The parent environment is not mutated. After startup {!apply_saved}
    puts the rows that hold on a save in force; every other row waits for a
    restart.

    @since 0.7.1 *)

(** Load TOML from [<resolved config root>/runtime.toml] and
    record any overrides in the process-local boot override store.

    The resolved config root is [<base_path>/.masc/config].

    Process-level env vars set by the caller take precedence — the TOML
    value is only applied when the env var is unset. This preserves the
    CI/test workflow of overriding via env. A [Toml_only] row is applied
    whatever the environment holds.

    Returns [Ok num_overrides] (count of TOML keys actually applied,
    excluding those preempted by existing env vars), or [Error msg] on
    parse failure.  Missing file is not an error: returns [Ok 0]. *)
(** Why [load_and_apply] failed. The bootstrap counter labels itself from this
    rather than re-reading the rendered message, so a new constructor forces a
    label rather than silently counting nothing. *)
type load_failure_kind =
  | Read
  | Parse
  | Validate

type load_failure =
  { kind : load_failure_kind
  ; message : string
  }

val load_failure_kind_label : load_failure_kind -> string

val load_failure_to_string : load_failure -> string
(** Renders as before: "read <path>: <detail>", "parse …", "validate …". *)

val load_and_apply : base_path:string -> (int, load_failure) result
(** Declares the registry's file-owned names first
    ({!Config_boot_overrides.declare_file_owned}), so the validation below and
    every later read of them leave the process environment out. A load that
    fails withdraws the declaration.

    Validates the registry's effective readers before applying overrides, even
    with no TOML file. Strict malformed environment input is a [Validate]
    failure at startup rather than a later Keeper-cycle exception.

    The file is judged by {!validate_doc} before any of its values is stored,
    so a file that fails leaves the boot override store as it was: a blank
    [autonomous.wake_prompt] is a [Validate] failure that names the key, not
    an exception on every autonomous turn.

    After a successful load, emits a startup warning for each pair returned by
    {!ignored_file_owned_env_warnings}. *)

val apply_saved : base_path:string -> (unit, load_failure) result
(** Reads the workspace's runtime.toml again after a save and puts the values of
    {!Keeper_runtime_setting_registry.on_save_settings} in force: a key the
    file no longer holds goes back to this build's default. Every other row
    keeps the value the server started with. The file is judged as
    {!load_and_apply} judges it, so a file that fails changes nothing. A file
    that is not there fails too: a save has just written it. *)

val ignored_file_owned_env_warnings :
  ?env_lookup:(string -> string option) -> unit -> (string * string) list
(** [(env_name, toml_key)] in registry order for every
    {!Keeper_runtime_setting_registry.Toml_only} row whose [env_name] is set in
    [env_lookup] (default {!Sys.getenv_opt}) to a non-blank value that was not
    written by this process via {!Config_boot_overrides.put_process_env}. *)

val toml_path : base_path:string -> string
(** The runtime.toml {!load_and_apply} reads, for a table another reader
    owns and reads itself once the file is applied ([graphql_hive]). *)

val workspace_string :
  base_path:string -> string -> (string option, load_failure) result
(** [workspace_string ~base_path key] is the string at the dotted [key] of the
    workspace's runtime.toml, read without judging or applying the file, for
    a value needed before {!load_and_apply} runs: the address a server binds
    is one. [Ok None] when there is no file or no such key. A file that does
    not read or parse fails as it does in {!load_and_apply}; another type at
    [key] is a [Validate] failure. *)

(** Read the raw TOML value for [env_name] from the shadow registry.
    Returns [None] when the key was absent from [runtime.toml]
    or the file did not exist.

    This is the TOML intent *independent* of any env override — it lets
    operator surfaces warn when an env var silently differs from the
    operator's TOML configuration (issue #17192). *)
(** Pure resolution: parse TOML and determine which env vars would be
    overridden, without mutating the process-local boot override store.

    [~env_lookup] defaults to {!Sys.getenv_opt}; tests inject a fake env
    to avoid global process env dependency.

    Returns [(count, overrides)] where [overrides] is
    [(env_name, value) list]. *)
val resolve_overrides :
  ?env_lookup:(string -> string option) ->
  Keeper_toml_loader.toml_doc ->
  int * (string * string) list

(** {1 Typed Keeper setting schema and validation} *)

type validation_severity =
  | Error
  | Warning

type validation_issue_kind =
  | Invalid_schema_version
  | Unknown_key
  | Retired_key
      (** A setting an earlier shipped file carried and nothing reads any more.
          Always a [Warning]: the file is accepted and the value ignored. *)
  | Type_mismatch
  | Out_of_range

type validation_issue =
  { key : string
  ; kind : validation_issue_kind
  ; severity : validation_severity
  ; detail : string
  }

type validation_report =
  { schema_version : int
  ; forward_schema : bool
  ; issues : validation_issue list
  }

val retired_account_tables : string list
(** Tables under [\[providers.<account>\]] that an earlier version wrote and
    nothing reads any more. {!validate_doc} warns of one a file still holds, and
    the reader of the accounts passes over it. *)

val validate_doc : Keeper_toml_loader.toml_doc -> validation_report
(** Every owned key against its registry row: the type, the range, and what
    the row says the value has to mean
    ({!Keeper_runtime_setting_registry.setting.value_meaning}). Also checks that
    the watchdog covers explicit stream timeouts. Saving,
    previewing, the deployment check and the boot load all decide by this
    report. *)

val validate_source_text : string -> (validation_report, string) result

val validate_turn_timeouts : string -> (unit, string) result
(** Check timeout ordering when a targeted edit uses the shared runtime writer. *)

val connector_keys : string list
(** Every key the Slack, Discord, Telegram and iMessage connectors read from
    runtime.toml themselves. *)

val owned_namespaces : string list
(** The top-level runtime.toml tables whose unknown keys are refused:
    [keeper_settings] and the first segment of every registry key ([turn],
    [wire_capture], [web_search], ...) and of every one of {!connector_keys}. *)
val validation_report_is_valid : validation_report -> bool
val validation_warnings : validation_report -> string list
(** ["<key>: <detail>"] for each [Warning]. {!load_and_apply} logs them. *)

val validation_report_to_yojson : validation_report -> Yojson.Safe.t

val setting_schema_to_yojson : unit -> Yojson.Safe.t
(** Registry-generated schema for documentation and operator UI. *)

val settings_projection_to_yojson :
  Keeper_toml_loader.toml_doc -> Yojson.Safe.t
(** Per-setting configured/effective source, application status, and consumer
    projection. Effective values reflect the current process snapshot; a newly
    saved startup overlay remains visibly pending until restart. *)

val overlay_application_to_yojson :
  Keeper_toml_loader.toml_doc -> Yojson.Safe.t
(** Aggregate startup-overlay application state for save/read responses. *)

(** TOML schema (for documentation):

    {[
      [heartbeat]
      sleep_chunk_sec             = 1.5

      [turn]
      # stream_idle_timeout_sec omitted: the fail-safe floor applies.
      [web_search]
      searxng_url                 = "http://127.0.0.1:8888"
      provider                    = "auto"
    ]}

    Keeper-owned unknown keys are validated explicitly; unrelated
    runtime/provider namespaces remain owned by their respective loaders. *)
