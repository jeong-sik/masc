(** Writes runtime.toml: checks the text, replaces the file, and publishes what it loads. *)

open Runtime_instance

module For_testing : sig
  type snapshot

  val snapshot : unit -> snapshot
  val restore : snapshot -> unit
  (** Capture/restore the entire atomic loaded state, including media reader
      declarations and their unpublished/published distinction, and the
      credential refusal table ({!Runtime_credential_refusal}). That table is
      keyed by credential, so every case on one fixture credential shares it. *)

  val with_config_lock_with_journal_sync_parent :
    sync_parent:(string -> unit) -> runtime_config_path:string ->
    (unit -> unit) -> (unit, string) result
  (** Production writer admission with an injected journal-parent sync. *)

  val save_config_text_with_sync_parent :
    ?runtime_config_path:string ->
    sync_parent:(string -> unit) ->
    string ->
    (Runtime_config_projection.config_commit_receipt, string) result
  (** Production-equivalent runtime config replacement with an injected
      parent-directory sync operation. *)

end

val save_config_text :
  ?runtime_config_path:string -> string -> (Runtime_config_projection.config_commit_receipt, string) result
(** Validate raw runtime.toml and prepare its exact-output replacement without
    changing the active registry: a resolver snapshot built from the catalog
    {!Runtime_exact_output_publication.exact_output_resolver_catalog} names for the runtimes this text loads,
    with every lane admitted against it, so a changed binding field such as
    [exact-body-timeout-s] is what the replacement carries. A text the
    registry cannot be rebuilt from is refused before the write when the file
    it replaces rebuilds; when that file does not either, the write goes
    through, the published registry is kept, and the receipt carries
    [Exact_output_registry_kept]. The writer then reserves that exact base and
    atomically replaces the file. A failure
    before rename leaves the published registry and runtime cache unchanged.
    Once rename is visible, the prepared immutable registry and runtime cache
    are synchronously converged even when parent-directory fsync fails; that
    durability-uncertain case returns an [Ok] receipt carrying
    [Durability_unconfirmed], because the replacement is already visible. A
    fully durable replacement returns an [Ok] receipt carrying [Durable]. While
    no registry is published, the same write-stage rules apply to the runtime
    cache, and a server then builds its first registry from the committed text
    ({!install_first_registry}).

    The first text that loads ends the wait of a server whose boot had none it
    could use ({!Runtime.enter_setup_required}).

    Refused when the text leaves a Fusion preset seat, enabled or not, on a
    name no order of the text has, unless that seat (same preset, kind and
    trimmed name) was already so in the file on disk: every run of the preset
    would fail there with [unknown_route]. So removing or renaming an order here
    is refused while a seat names it. *)

val save_config_text_if_current :
  ?runtime_config_path:string ->
  ?key_files:Runtime_config_check.key_files ->
  expected_source_path:string ->
  expected_source_revision:Runtime_config_projection.config_source_revision ->
  string ->
  (Runtime_config_projection.config_commit_receipt, Runtime_config_projection.config_edit_error) result
(** Save an editor's complete source only if its observed path and
    revision still identify the file. Read, comparison and commit share the config
    write lock. A conflict returns the current immutable observation without
    writing the file or changing runtime/registry state. A matching revision
    uses {!save_config_text}'s validation, durability and application contract.
    [key_files] is {!Runtime_config_check.Are_here} when left out.
    Read, validation and write failures are [Config_edit_failed]. *)

(** How a server makes the exact-output registry while none is published, as
    after a boot with a file it could build none from. Each says in [Error] why
    there can be none. *)
type first_registry =
  { left_out :
      runtimes:t list
      -> turned_off_ids:string list
      -> lanes:Runtime_schema.exact_output_lane_decl list
      -> (string list, string) result
    (** The slots a registry built from these would go without, in words. It
        publishes nothing: {!preview_config_text} asks it. *)
  ; publish : unit -> (unit, string) result
    (** Build one from the loaded text and publish it. A commit runs it under
        the config write lock, once its text is loaded. *)
  }

val install_first_registry : first_registry -> unit
(** A process that installs none runs no internal job, and its commits leave the
    registry unpublished. *)

val install_config_commit_observer : (runtime_config_path:string -> unit) -> unit
(** Install the process-wide observer every {!commit_config_text_locked}
    call reports to after its attempt, however it ends (RFC-0480 §3.4). The
    observer runs under the config write lock: it must not yield and must not
    raise. Only a process that installs one reports; a CLI or a TUI that
    commits in its own process reports nothing. *)

val add_config_commit_observer : (runtime_config_path:string -> unit) -> unit
(** Register an additional observer notified after every
    {!commit_config_text_locked} attempt, alongside the observer installed by
    {!install_config_commit_observer}. Must not yield; exceptions other than
    cancellation are logged and do not prevent subsequent observers from
    running. *)

val commit_config_text_locked :
  ?replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
  runtime_config_path:string ->
  string ->
  (Runtime_config_projection.config_commit_receipt, Runtime_config_projection.config_commit_error) result
(** Validate and commit runtime.toml, then republish the live runtime
    registry, for a caller that already holds the config write lock:
    {!Runtime_config_file.with_config_lock} took the durable lock and resolved the keeper
    journal. Everything else is {!save_config_text}'s -- the same validation,
    the same atomic replace, the same receipt. Callers outside the lock use
    {!save_config_text}; replacing the file without this commit leaves the
    published registry at its previous snapshot until the next restart. *)

val edit_config_text :
  ?runtime_config_path:string ->
  (string -> string) ->
  (Runtime_config_projection.config_commit_receipt, string) result
(** Read runtime.toml, hand its text to [edit], and commit what comes back --
    all three inside the config write lock, so a write that lands between the
    read and the commit cannot be silently overwritten. Everything after the
    edit is {!save_config_text}'s: the same validation, the same atomic
    replace, the same receipt. Use this rather than loading the file and
    calling {!save_config_text}, which leaves that gap open. An [Error]
    leaves runtime.toml as it was: a replacement that became visible answers
    [Ok], with [Durability_unconfirmed] when its durability is not confirmed.
    The account additions answer such an [Error] as a refusal that wrote
    nothing. *)

type config_edit =
  | Config_text_unchanged of
      { observation : Runtime_config_projection.config_observation
      ; lock_warnings : Runtime_config_projection.config_lock_warning list
      }
      (** The edit returned the text already stored. The lock warnings are
          the ones a commit's receipt would have carried. *)
  | Config_text_committed of Runtime_config_projection.config_commit_receipt

val edit_config_text_if_changed :
  ?runtime_config_path:string ->
  (string -> (string, string) result) ->
  (config_edit, string) result
(** {!edit_config_text}, except that an edit returning the stored text
    commits nothing: no write, no publication and no
    [runtime_config_changed]. The comparison is made under the same write
    lock as the read. An edit that answers [Error] commits nothing and its
    message is the result. *)

val validate_config_text :
  ?runtime_config_path:string ->
  ?called:string ->
  ?key_files:Runtime_config_check.key_files ->
  string ->
  (unit, string) result
(** Run the raw runtime.toml save precondition — TOML parse, ordered Skill
    source validation, config materialization, dispatch-cap validation, the
    [\[fusion\]] section, the Fusion seats {!save_config_text} judges, and
    the exact-output registry replacement it prepares —
    without writing or mutating the active
    registry. Preview endpoints call
    this so [can_save] reflects the same rejection {!save_config_text}
    enforces. Returns [Ok ()] when the text would be accepted for save;
    [Error msg] with the reason otherwise. The reason names the file as
    [called], its path when left out: an HTTP answer carries no path.
    [key_files] is {!Runtime_config_check.Are_here} when left out. *)

val preview_config_text :
  ?runtime_config_path:string -> string -> (string list, string) result
(** Run the same save precondition as {!validate_config_text}. On success,
    say in words which exact-output slots the save would leave out, or why the
    internal jobs would not follow the text. The preview never writes or
    publishes. *)

val commit_checked_text_locked :
  ?catalog:Llm_provider.Catalog_snapshot.publication ->
  ?replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) Result.t) ->
  ?called:string -> ?order_names:(string * string) list ->
  ?key_files:Runtime_config_check.key_files -> runtime_config_path:string -> string ->
  (Runtime_config_projection.config_commit_receipt, Runtime_config_projection.config_commit_error) result

val commit_runtime_config_text :
  ?catalog:Llm_provider.Catalog_snapshot.publication ->
  ?replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) Result.t) ->
  ?key_files:Runtime_config_check.key_files -> path:string -> string ->
  (Runtime_config_projection.config_commit_receipt, string) result
(** The commit of {!save_config_text} without its lock: the caller already
    holds the config write lock of [path]. *)

val prepare_config_text :
  ?runtime_config_path:string -> ?called:string -> ?order_names:(string * string) list ->
  ?key_files:Runtime_config_check.key_files -> string ->
  (Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list * Runtime_exact_output_publication.exact_output_commit_plan, string) result

val unapplied_exact_lanes :
  Runtime_config_projection.exact_output_registry_application -> string list
