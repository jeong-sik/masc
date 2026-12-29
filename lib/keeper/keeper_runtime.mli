(** Keeper Runtime — keeper reconciliation and supervisor runtime.

    Reconciles persisted keeper meta against on-disk Keeper configuration and
    materialises boot-time defaults; supplies the supervisor sweep used by the
    server-owned Keeper bootstrap. Runtime-only mutable state stays behind
    keeper runtime/execution modules. *)

(** {1 Boot meta materialization} *)

type boot_meta_resolution = {
  meta : Keeper_meta_contract.keeper_meta;
  materialized : bool;
      (** [true] when the meta was synthesised from defaults rather than
          loaded from disk. *)
}
(** Result of [load_or_materialize_boot_meta]. *)

type boot_meta_failure_cause =
  | Missing_meta
  | Meta_read_error
  | Config_invalid
  | Sandbox_profile_required
  | Sandbox_image_required
  | Sandbox_image_unresolved
      (** The profile starts a container and its [sandbox_image] does not
          resolve for the Keeper's image store: not in the catalog, nothing
          promoted on this host, or the catalog unreadable
          ({!Keeper_sandbox_image_admission}). *)
  | Materialization_failed
(** Structured cause for the last boot/materialization failure.  Labels are
    rendered only at JSON/log boundaries; fleet recovery policy should pattern
    match this type, not parse the human-facing [error] text. *)

val boot_meta_failure_cause_label : boot_meta_failure_cause -> string
(** Stable JSON label for {!boot_meta_failure_cause}. *)

type boot_meta_failure = {
  keeper_name : string;
  base_path : string;
  cause : boot_meta_failure_cause;
  config_error : Keeper_types_profile.keeper_toml_load_error option;
  error : string;
  recorded_at : string;
  recorded_at_unix : float;
}
(** Last boot/materialization failure observed for one keeper in one
    workspace.  Kept in memory so health surfaces the current supervisor
    blocker without scraping logs. *)

val boot_meta_failure_for :
  base_path:string -> name:string -> boot_meta_failure option
(** Lookup the last boot/materialization failure for [name] in [base_path], if
    the current process has observed one.  Cleared when the keeper loads or
    materializes successfully. *)

type autoboot_exclusion_reason =
  | Paused
  | Declarative_autoboot_disabled
  | Autoboot_disabled
  | Shutdown_admission_fence
(** Closed reason why a configured keeper is intentionally absent from
    {!bootable_keeper_names}. [Shutdown_admission_fence] is not derivable
    from keeper config: the autoboot caller holds the boot-scan shutdown
    inventory and stamps it for keepers whose admission a durable shutdown
    operation still owns — previously those keepers were silently dropped
    from both the boot set and the excluded list. *)

val autoboot_exclusion_reason_to_string : autoboot_exclusion_reason -> string
(** Stable JSON/log label for {!autoboot_exclusion_reason}. *)

val autoboot_exclusion_reason_to_yojson : autoboot_exclusion_reason -> Yojson.Safe.t
(** Stable JSON representation for {!autoboot_exclusion_reason}. *)

type autoboot_exclusion = {
  keeper_name : string;
  reason : autoboot_exclusion_reason;
}
(** Why keeper policy intentionally excludes a configured keeper from
    autoboot. Invalid configuration is a separate typed admission failure and
    is not collapsed into this policy type. *)

val bootable_keeper_names : Workspace.config -> string list
(** Names of every valid, autoboot-admitted keeper profile. Invalid configured
    keepers remain visible through configured-name/config-error surfaces and
    are still inspected by bootstrap, but never appear executable here. *)

val autoboot_exclusion_reason
  :  ?profile_snapshot:Keeper_types_profile.keeper_profile_snapshot
  -> Workspace.config
  -> string
  -> autoboot_exclusion_reason option
(** Per-keeper pause/autoboot policy exclusion, or [None] when policy admits
    the keeper. [None] does not assert configuration validity; callers that
    need executable admission use {!bootable_keeper_names}. Single-keeper
    projection of {!autoboot_excluded_keeper_reasons}.

    This is the one answer to "should this keeper be running": the boot path
    skips a keeper it names, and any other reader asking the same question
    asks here rather than re-deriving it. A reader that derived it from the
    activation mode alone saw an operator-paused keeper as one that should be
    running, and reported the work it still owned as a fleet fault
    (2026-09-15, one paused keeper degraded the fleet until a person
    intervened).

    [profile_snapshot] is a caller's already-read profile table, for a reader
    answering for the whole fleet in one pass. *)

val autoboot_exclusion_reason_of_reads
  :  meta:Keeper_meta_contract.keeper_meta option
  -> profile:(Keeper_types_profile.keeper_profile_defaults, 'e) result
  -> autoboot_exclusion_reason option
(** The rule {!autoboot_exclusion_reason} applies, over a meta and profile the
    caller already read — for a reader that holds both and must not answer
    from a second read of either. The meta decides first: a paused keeper is
    [Paused] whatever the profile says. A profile that did not load gives
    [None], so the boot path reaches the keeper and reports the error; a
    reader for which that is the unsafe direction checks [profile] itself. *)

val awaits_operator_start : Workspace.config -> string -> bool
(** [true] when the keeper is not registered in this process and
    {!autoboot_exclusion_reason} answers [Declarative_autoboot_disabled] or
    [Autoboot_disabled]: the server does not start it, so it comes up only
    when an operator starts it, and work queued for it meanwhile has no time
    at which it runs.

    [false] for a registered keeper; for one the boot path admits, which may
    not have booted yet; and for a paused one, whose resume is a different
    operator action than a start. *)

val boot_refusal : Workspace.config -> string -> boot_meta_failure option
(** Why the server refused to start the keeper: the last failure
    {!boot_meta_failure_for} keeps for it. Its [error] quotes the keeper's
    settings and its [cause] does not. [None] for a registered keeper,
    whose recorded failure is a reload of its declaration that did not work
    while it runs, and for a keeper {!autoboot_exclusion_reason} names, which
    is down on purpose. *)

val autoboot_excluded_keeper_reasons : Workspace.config -> autoboot_exclusion list
(** Configured keepers skipped by autoboot with operator-facing reason labels. *)

val ensure_keeper_meta :
  Workspace.config ->
  string -> (Keeper_meta_contract.keeper_meta, string) result
(** Load the keeper meta for [keeper_name], materialising defaults from
    the profile when the on-disk meta is missing fields. *)

val load_or_materialize_boot_meta :
  [> float Eio.Time.clock_ty ] Keeper_types_profile.context ->
  string -> (boot_meta_resolution, string) result
(** Eio-aware variant of [ensure_keeper_meta] used during server boot;
    surfaces whether the meta was materialised from defaults. Unlike
    [ensure_keeper_meta] it also refuses a Keeper whose effective meta cannot
    be made ([Config_invalid]) or whose container image does not resolve on
    this host ([Sandbox_image_unresolved]). *)

module For_testing : sig
  val park_unreadable_meta_before_rematerialization :
    now:float -> Workspace.config -> string -> unit
  (** Run the production parking path at a fixed observation time. *)
end

(** {1 Supervisor sweep state} *)

val sync_running_declarations : Workspace.config -> string list -> unit
(** One sweep's re-sync of the named running keepers with their TOML. Their
    stored meta and declarations are read in one pool job. A keeper whose
    stored meta differs is read again and written; a declaration that does
    not load is recorded where {!boot_meta_failure_for} answers it, and one
    that loads again clears that record. A keeper that is not running when
    the reads end is left as it is. *)

val start_created_keeper :
  [> float Eio.Time.clock_ty ] Keeper_types_profile.context ->
  name:string -> sha256:string -> unit
(** Give a newly committed operator declaration its first automatic start
    before chat opens. The caller has released all configuration locks.
    A manual Keeper or disabled automatic startup stays as configured.
    Boot refusal leaves the saved file in place. *)

type supervisor_observation =
  | Not_registered
  | Launching
  | Sweeping of float option
  | Sweep_stopped of float option

val supervisor_observation : base_path:string -> supervisor_observation
(** Read the current supervisor Pulse. The timestamp, when present, is a
    completed pass of that Pulse, independent of its registration time.
    A pass can contain a failed step. *)

val start_supervisor_sweep :
  [> float Eio.Time.clock_ty ] Keeper_types_profile.context -> unit
(** Spawn a supervisor sweep fiber for the keeper bound to [context];
    no-op when one is already running. *)

val stop_keepalive : ?base_path:string -> string -> unit
(** Stop the keepalive fiber for [keeper_name]. *)

val reset_test_state : string -> unit
(** Clear in-memory state for [base_path] in tests; not safe in production. *)
