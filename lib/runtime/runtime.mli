(** Runtime = Provider + Model + Spec(binding).

    runtime→Runtime 전환. runtime 의 routes/runtime_id/tier/profile
    간접 레이어를 제거하고, binding(provider × model) 하나를 곧 하나의 Runtime
    으로 본다. 소비자는 Runtime 목록 + default Runtime 을 직접 소비한다.
    선언 스키마는 {!Runtime_schema}, materialized 값은 {!Runtime_instance} 소유. *)

open Runtime_config_error
open Runtime_schema
open Runtime_instance

type config_source_revision = private Config_source_revision of string
type config_commit_order = private Config_commit_order of int64

type config_observation = private
  { path : string
  ; source_text : string
  ; source_revision : config_source_revision
  }

type config_edit_error =
  | Config_source_conflict of config_observation
  | Config_edit_failed of string

type config_durability =
  | Durable
  | Durability_unconfirmed of { detail : string }

type config_commit_error =
  | Config_commit_refused of string
  | Config_commit_write_failed of Fs_compat.atomic_replace_failure
(** A refusal happens before replacement; a write failure here also precedes
    rename. A visible replacement returns a receipt, including uncertain durability. *)

(** What a config commit did to the exact-output registry. *)
type exact_output_registry_application =
  | Exact_output_registry_replaced
      (** A registry built from the committed text was published with the
          write. *)
  | Exact_output_registry_unpublished of { reason : string option }
      (** None is published. [reason] is why the server cannot build one from
          the committed text, now or at its next boot. [None] leaves nothing to
          say: the text has no internal job, or this process runs none. *)
  | Exact_output_registry_kept of
      { reason : Runtime_exact_output_registry.publication_error }
      (** The committed text does not rebuild the registry and neither did
          the file it replaced, so the fault predates the commit. The
          published registry stays as it was and no longer describes the
          file, and the file on disk publishes no registry at the next boot.
          {!exact_output_registry_stale} records it for health until a
          commit replaces the registry. *)

(** The registry a config commit kept because neither the committed text nor
    the file it replaced rebuilds one. It keeps serving, but the file on disk
    publishes no registry at the next boot. *)
type exact_output_registry_stale =
  { stale_reason : Runtime_exact_output_registry.publication_error
  ; stale_since_commit : config_commit_order
        (** The first commit that kept it; later kept commits do not move it. *)
  }

type config_commit_receipt = private
  { observation : config_observation
  ; durability : config_durability
  ; order : config_commit_order
  ; lock_warnings : config_lock_warning list
  ; exact_output_registry : exact_output_registry_application
  ; ignored_legacy_keys : string list
        (** Legacy keys the committed text still carries
            (e.g. ["models.gpt-5.max-prompt-bytes"]) that this masc reads
            past without a value. Empty on a receipt whose write did not
            land, where there is no committed text to name keys from. The
            editor that caused the commit says them in a warning so the
            reader knows the old key is now inert (#45985). *)
  }

and config_lock_warning =
  | Config_lock_release_unconfirmed of string

type keeper_assignment_state =
  | Assignment_missing
  | Assignment_present of string

type keeper_assignment_revision =
  | Runtime_config_missing
  | Runtime_config_present of
      { source_revision : config_source_revision
      ; assignment : keeper_assignment_state
      }

type keeper_assignment_cas_error =
  | Assignment_revision_conflict of keeper_assignment_revision
  | Assignment_io_error of string

type keeper_assignment_write =
  | Assignment_unchanged of keeper_assignment_revision
  | Assignment_committed of
      { receipt : config_commit_receipt
      ; revision : keeper_assignment_revision
      }

(** What a Keeper's removal did with the SSH endpoint its declaration named. *)
type keeper_endpoint_removal =
  | Keeper_endpoint_not_named  (** The caller named no endpoint. *)
  | Keeper_endpoint_undeclared of string
      (** The registry has no such name, or there is no runtime.toml: a
          repeated removal finds the endpoint already gone. *)
  | Keeper_endpoint_removed of string
      (** The endpoint's [\[exec.ssh.endpoints.<name>\]] table went in the
          same source commit. *)
  | Keeper_endpoint_kept of
      { endpoint : string
      ; reason : Runtime_config_text.own_endpoint_kept
      }
  | Keeper_endpoint_not_released of
      { endpoint : string
      ; detail : string
      }
      (** The entry could leave, and [release_endpoint] answered [Error]
          with this text. The entry stays in the registry. *)

type keeper_removal =
  { assignment_write : keeper_assignment_write
  ; endpoint_removal : keeper_endpoint_removal
  }

val keeper_endpoint_removal_to_string : keeper_endpoint_removal -> string

type keeper_assignment_transaction

type 'a config_lock_receipt = private
  { value : 'a
  ; warnings : config_lock_warning list
  }

val config_source_revision_of_text : string -> config_source_revision
(** Pure identity of the source text, independent of its storage path. *)

val config_observation : path:string -> string -> config_observation
(** Pure source identity used inside callers' locked config edits. *)

val config_source_revision_to_string : config_source_revision -> string
type lane_set_error =
  | Lane_set_revision_conflict of { expected : string; observed : string }
  | Lane_set_invalid of string

val lane_set_error_to_string : lane_set_error -> string
val config_commit_order_to_string : config_commit_order -> string
val compare_config_commit_order : config_commit_order -> config_commit_order -> int
val config_lock_warning_code : config_lock_warning -> string
(** The [code] the wire names the warning by. *)

val config_lock_warning_to_yojson : config_lock_warning -> Yojson.Safe.t

val config_lock_warning_of_yojson : Yojson.Safe.t -> (config_lock_warning, string) result
(** Reads what {!config_lock_warning_to_yojson} writes; an unknown code or a
    blank detail is an error. *)

(** The [commit] object of the server's answer to a runtime.toml save: the
    commit's identity, durability and lock warnings, without the
    configuration text. *)
module Config_commit_wire : sig
  type t = private
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability : config_durability
    ; lock_warnings : config_lock_warning list
    ; ignored_legacy_keys : string list
    }

  val of_receipt : config_commit_receipt -> t

  val attach_lock_warnings : config_lock_warning list -> t -> t
  (** Appends the warnings the lock reported after the commit returned. *)

  val to_yojson : t -> Yojson.Safe.t

  val of_yojson : Yojson.Safe.t -> (t, string) result
  (** Reads exactly what {!to_yojson} writes. A missing, repeated or unknown
      field, a revision that is not lowercase SHA-256 hex, an order that is
      not a positive decimal int64, a durable commit with a detail, an
      unconfirmed one with a blank detail, or a warning {!config_lock_warning_of_yojson}
      refuses is an error. *)
end

val config_commit_receipt_to_yojson : config_commit_receipt -> Yojson.Safe.t
(** [Config_commit_wire.(to_yojson (of_receipt receipt))]. Unconfirmed
    durability retains its original detail. *)
val exact_output_registry_application_to_string : exact_output_registry_application -> string
(** One English line for a log or a warning. *)

val exact_output_registry_application_to_yojson :
  exact_output_registry_application -> Yojson.Safe.t
(** Registry application is independent of the file's commit/durability. *)
val keeper_assignment_revision_to_yojson : keeper_assignment_revision -> Yojson.Safe.t
val keeper_assignment_revision_of_yojson :
  Yojson.Safe.t -> (keeper_assignment_revision, string) result

val with_keeper_assignment_transaction :
  ?runtime_config_path:string ->
  keeper_name:string ->
  (keeper_assignment_transaction -> 'a) ->
  ('a config_lock_receipt, string) result
(** Hold the process-wide and durable [runtime.toml] locks while observing and
    acting on one Keeper assignment. Callers that also hold a Keeper manifest
    lock must always acquire that manifest lock first. An unresolved journal
    rejects the callback before it observes or mutates the assignment. *)

val keeper_assignment_revision :
  keeper_assignment_transaction -> keeper_assignment_revision

val keeper_assignment_transaction_path : keeper_assignment_transaction -> string option

val commit_keeper_assignment :
  ?egress_allow:string list ->
  keeper_assignment_transaction ->
  runtime_id:string option ->
  (keeper_assignment_write, string) result
(** Compose the assignment and optional egress allowlist into one source
    commit. [runtime_id=None] clears the assignment; omitted [egress_allow]
    preserves the allowlist. The receipt describes the final source revision.
    [Assignment_unchanged] means neither setting changed the source bytes. *)

val restore_keeper_assignment_transaction :
  keeper_assignment_transaction -> (keeper_assignment_write, string) result
(** Restore the exact [runtime.toml] source bytes captured when the
    transaction began. The caller must still be inside the transaction
    callback, so no other admitted runtime writer can interleave. *)

val commit_keeper_removal :
  own_endpoint:string option ->
  release_endpoint:
    (Exec_ssh_endpoint.t -> remaining:Exec_ssh_endpoint.t list -> (unit, string) result) ->
  keeper_assignment_transaction -> (keeper_removal, string) result
(** Remove this exact Keeper's runtime assignment and egress override in one
    source commit, preserving other Keepers' settings. [own_endpoint] is the
    SSH endpoint the Keeper's declaration names and no other Keeper's does;
    its registry table goes in the same commit when the registry declares it
    [private_home = true] under the only name for its account, and stays
    otherwise. [None] leaves the registry as it is. That no other Keeper
    names the endpoint is the caller's claim and is not checked here: the
    registry does not hold declarations.

    [release_endpoint] is called with an entry that is about to leave and
    the entries that stay, before the commit and inside the caller's lock.
    It is where the caller lets go of what only that entry used. The text
    without the entry is validated first, so a text the commit would refuse
    costs nothing. On [Error] the entry stays and the rest of the removal
    goes on: an entry never leaves the registry with its release undone, and
    a release that cannot be done does not hold the Keeper's removal back.
    It is not called when no entry leaves. *)

val observe_keeper_assignment :
  ?runtime_config_path:string ->
  keeper_name:string ->
  unit ->
  (keeper_assignment_revision config_lock_receipt, string) result

val set_keeper_assignment_if_revision :
  ?runtime_config_path:string ->
  keeper_name:string ->
  runtime_id:string option ->
  expected:keeper_assignment_revision ->
  unit ->
  (keeper_assignment_write config_lock_receipt,
   keeper_assignment_cas_error) result
(** Compare and replace under the same runtime-config transaction. [Error]
    carries the exact observed revision. *)

module Assignment_for_testing : sig
  val commit_with_replace_file :
    replace_file:
      (string ->
       string ->
       (unit, Fs_compat.atomic_replace_failure) result) ->
    keeper_assignment_transaction ->
    runtime_id:string option ->
    (keeper_assignment_write, string) result

  val restore_with_replace_file :
    replace_file:
      (string ->
       string ->
       (unit, Fs_compat.atomic_replace_failure) result) ->
    keeper_assignment_transaction ->
    (keeper_assignment_write, string) result

  val set_with_release_failure :
    release_failure:File_lock_eio.durable_lock_error ->
    runtime_config_path:string ->
    keeper_name:string ->
    runtime_id:string option ->
    expected:keeper_assignment_revision ->
    unit ->
    (keeper_assignment_write config_lock_receipt,
     keeper_assignment_cas_error) result
end


type missing_catalog_model = Runtime_config_projection.missing_catalog_model =
  { runtime_id : string
  ; provider_id : string
  ; provider_label : string
  ; model_id : string
  }
(** Runtime binding whose concrete provider/model pair is absent from the AGENT_CORE
    capability catalog. [provider_label] is the exact AGENT_CORE capability namespace
    used for lookup. *)

val missing_catalog_model_to_string : missing_catalog_model -> string
(** Exact configured runtime/provider/model identity for unavailable-route diagnostics. *)

type missing_catalog_report =
  { config_path : string
  ; missing_models : missing_catalog_model list
  }

type unavailable_runtime_assignment = Runtime_config_projection.unavailable_runtime_assignment =
  { keeper_name : string
  ; runtime_id : string
  }

type startup_degradation =
  { report : missing_catalog_report
  ; configured_default_runtime_id : string
  ; disabled_runtime_ids : string list
  ; unavailable_assignments : unavailable_runtime_assignment list
  }
(** Operator-visible startup degradation. Missing-catalog runtime bindings are
    removed from the active runtime set so requests never dispatch through AGENT_CORE
    [provider_default]. The server may continue only when at least one
    catalog-known default remains and no default/lane/media route references a
    disabled runtime. Explicit Keeper assignments retain their configured IDs;
    only affected Keepers resolve to [Unavailable] and cannot dispatch. *)

type init_default_outcome =
  | Initialized
  | Initialized_degraded of startup_degradation

type strict_init_error =
  | Runtime_config_error of string
  | Missing_catalog_models of missing_catalog_report

val strict_init_error_to_string : strict_init_error -> string
val startup_degradation_to_string : startup_degradation -> string
val startup_degradation_to_yojson :
  exact_slots:exact_slot_degradation ->
  exact_registry_stale:exact_output_registry_stale option ->
  passed_over:Runtime_config_error.order_refusal list ->
  accounts:Runtime_account_admission.at_fault list ->
  startup_degradation option ->
  Yojson.Safe.t
(** The one startup report health, the runtime inventory and the dashboard
    read. Catalog-missing bindings, exact slots without a body deadline, the
    accounts and the steps the server goes past and the service tables nobody
    reads each make it [degraded]; the gaps, the lanes they empty, the accounts,
    the steps and the tables are listed in every shape, and
    [status_reasons]/[operator_action_reasons] name every cause present. An
    account at fault that nobody calls is listed with [called = false] and is no
    cause. *)

val load_list :
  config_path:string
  -> ( t list
       * t
       * (string * string) list
       * Runtime_schema.media_overrides
       * Runtime_lane.t list
     , load_failure )
     result
(** [load_list ~config_path] parses runtime.toml into [(runtimes, default,
    keeper_assignments, media_overrides, lanes)].
    Fails ([Error]) if
    [\[runtime\].default] is missing / unresolved, if any
    [\[runtime.assignments\]] target names neither a declared lane nor a
    configured runtime, if any
    [\[runtime.media\]] override does not resolve, or if any
    [\[runtime.lanes.<id>\]] candidate does not resolve (mirrors default
    validation — no silent fallback for a typo'd id). *)

(** The runtimes of a typed configuration, materialized and validated as
    {!load_list} does those of a file. Nothing is published: the global
    runtime list does not change. *)
val runtimes_of_config : config -> (t list, load_failure) result


(** {1 Lazy default runtime singleton}

    Initialized once at startup via {!init_default}.  All consumer
    code that previously resolved a runtime name now calls
    {!get_default_runtime_id} instead. *)

val init_default : config_path:string -> (unit, string) result
(** Parse + routing validation + populate the singletons. Does NOT apply
    the AGENT_CORE capability-catalog gate (use {!init_default_strict} for fail-closed
    callers or {!init_default_degraded_report} for server boot). Safe for tests
    with arbitrary-model runtime fixtures. *)

val exact_output_targets
  :  t list
  -> (Agent_core.Exact_output.declared_target list, Runtime_account_access.refusal) result
(** The exact-output slots of [runtimes]: every HTTP binding, carried whole with
    its resolved credential and its [exact-body-timeout-s]. The credential
    leaves the seal of the runtime table here, so a process that
    {!Runtime_account_access.authorize_api} refuses gets the refusal and no
    slot (plan D4). A binding whose
    runtime.toml states the five reads {!Runtime_exact_reads.parse} requires
    also declares its model: those reads as stated, laid over the
    capabilities its Keeper turns run on. The declaration answers where the
    catalog has no row for the model.
    Official-client runtimes do no exact output and are left out. *)

type exact_output_catalog =
  { catalog_input : Agent_core.Exact_output.resolver_catalog_input
  ; catalog_cli_runtime_ids : string list
        (** {!exact_output_cli_runtime_ids} of the runtimes that are on. *)
  ; catalog_description : string  (** A phrase naming it for the publication log. *)
  ; catalog_exact_slots : exact_slot_degradation
        (** What rule 3 leaves out of this build: the gap slots, which are not
            targets, and the lanes left empty, which the registry does not
            require. A lane is left empty when every slot is a gap or names a
            binding in [catalog_turned_off_ids]. The same function
            [set_loaded] records for the startup report. *)
  ; catalog_turned_off_ids : string list
        (** {!turned_off_ids}, as this build was judged with them: a rejected
            slot naming one is dropped, not refused. *)
  }

val exact_output_resolver_catalog :
  turned_off_ids:string list ->
  exact_output_lane_decls:Runtime_schema.exact_output_lane_decl list ->
  t list ->
  (exact_output_catalog, Runtime_account_access.refusal) result
(** The catalog an exact-output resolver snapshot for [runtimes] is built from.
    It is the embedded catalog with {!exact_output_targets} as its targets,
    less every slot rule 3 leaves out for [exact_output_lane_decls] and every
    runtime in [turned_off_ids]. The
    refusal is the one {!exact_output_targets} returns. Boot, every config
    commit, the save preview
    and the on-disk rebuild check read this one derivation, and pass
    [catalog_exact_slots.emptied_lane_ids] as the lanes excused from the
    required set. *)

val report_exact_output_registry
  :  runtimes:t list
  -> turned_off_ids:string list
  -> gaps:exact_slot_body_deadline_gap list
  -> Runtime_exact_output_registry.t
  -> unit
(** Log what [registry] left out: targets whose binding has no catalog row,
    rejected lane slots (a slot rule 3 left out is counted, not diagnosed
    again), [verifier_exact] slots that cannot judge, and the optional lanes
    with nothing admitted. A rejected slot's binding is read from [runtimes],
    its rule-3 gap from [gaps] and whether it is turned off from
    [turned_off_ids], all the ones [registry] was built from.
    Boot runs it after publishing and
    every config commit that replaces the registry runs it when what it
    reports changed (a kept registry's rejected slots are listed, not
    diagnosed, because it was built from an earlier text). The rule-3 slots
    and lanes themselves are named by {!warn_exact_slot_degradation}. *)

val rejected_exact_slot_refusals
  :  runtimes:t list
  -> turned_off_ids:string list
  -> gaps:exact_slot_body_deadline_gap list
  -> Agent_core.Exact_output.resolver_snapshot
  -> Runtime_exact_output_registry.rejected_slot list
  -> string list
(** One sentence per slot that a publication against [resolver_snapshot] goes
    without: its lane, position and id, why it is left out, and what to
    write. They are the words {!report_exact_output_registry} logs. A slot
    in {!turned_off_ids} has no sentence: it is
    dropped, not refused (RFC exact-lane-walks-one-slot-list §3.2 Q5). A slot
    in [gaps] gets the sentence {!warn_exact_slot_degradation} logs for it. A
    slot's binding is read from [runtimes]; [runtimes], [turned_off_ids] and
    [gaps] are the ones the snapshot was built from. The deployment preflight refuses a
    runtime.toml with these, after it has refused any rule-3 gap with
    {!exact_slot_degradation}'s own list, so there a rule-3 slot does not
    reach this function. *)

val warn_exact_slot_degradation : exact_slot_degradation -> unit
(** One WARN per exact slot rule 3 leaves out and one per lane left empty.
    Boot logs it before publishing, so it is said even when the registry
    cannot be published. A config commit logs it after the write: a save
    refuses only the gaps it adds, so the text it commits can keep gaps the
    file already had. *)

val load_exact_output_resolver_snapshot :
  Agent_core.Exact_output.resolver_catalog_input ->
  ( Agent_core.Exact_output.resolver_snapshot
  , Agent_core.Exact_output.resolver_snapshot_error )
  result
(** Build a resolver snapshot from [catalog], excluding targets whose provider
    or model has no catalog row. *)

val exact_output_runtime_observations :
  t list ->
  (string * Runtime_exact_output_registry.runtime_observation) list
(** Frozen observations for CLI slots and the HTTP targets built from
    these runtimes. *)

val exact_output_cli_runtime_ids : t list -> string list
(** The runtimes an exact lane calls as CLI slots
    ({!Runtime_schema.exact_slot_kind_of_api_format}): the ids a registry
    publication admits as written rather than as catalog targets. *)

val publish_exact_output_registry :
  ?runtime_observations:(string * Runtime_exact_output_registry.runtime_observation) list ->
  ?required_lane_ids:string list ->
  ?excused_lane_ids:string list ->
  cli_runtime_ids:string list ->
  lanes:Runtime_schema.exact_output_lane_decl list ->
  Agent_core.Exact_output.resolver_snapshot ->
  (Runtime_exact_output_registry.t, string) result
(** Publish one immutable AGENT_CORE resolver-and-lane snapshot and return that exact
    publication. [required_lane_ids] must each retain an admitted slot, less
    [excused_lane_ids] (the lanes left empty by gaps or turned-off
    slots); that validation happens
    before the global publication changes. *)

val unpublish_exact_output_registry :
  unit -> (unit, Runtime_exact_output_registry.publication_error) result
(** Withdraw the published exact-output registry and clear
    {!exact_output_registry_stale}, since no kept registry serves any more.
    Refuses, changing nothing, while a replacement reservation is active. *)

val init_default_strict : config_path:string -> (unit, string) result
(** Fail-closed startup entry point: {!init_default} plus the capability check
    on the materialized runtime list. Rejects ([Error]) a binding whose model
    the AGENT_CORE catalog does not carry and whose runtime block declares no
    capabilities of its own. *)

val init_default_strict_report :
  config_path:string -> (unit, strict_init_error) result
(** Typed form of {!init_default_strict}. Useful when callers need missing
    catalog models without string-matching the fatal error message. *)

val init_default_degraded_report :
  config_path:string -> (init_default_outcome, strict_init_error) result
(** Server bootstrap entry point. Applies the strict AGENT_CORE catalog gate, but when
    catalog-membership rows fail it can remove uncatalogued runtimes from the
    active set and continue in an operator-visible degraded mode. Explicit
    Keeper assignments retain their IDs and resolve to [Unavailable]. Parse
    errors, all-missing runtime sets, and missing default/lane/media routes
    remain fatal; no configured route is replaced by an implicit fallback. *)

val init_default_degraded_observation :
  config_observation -> (init_default_outcome, strict_init_error) result
(** Initialize from one immutable source observation so Runtime and sibling
    consumers can use the same exact bytes without a second filesystem read. *)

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
    (config_commit_receipt, string) result
  (** Production-equivalent runtime config replacement with an injected
      parent-directory sync operation. *)

end

val is_multi_account : unit -> bool
(** Whether {!Runtime_account_access} published multi-account mode. In
    multi-account mode, Keeper/Runtime lookup reads the person side-table and
    authorization log rather than operator runtime tables or default routes. *)

val get_default_runtime : unit -> t option
val get_runtimes : unit -> t list

val host_admission_capacity : Llm_provider.Provider_config.Admission_account.t -> int option
(** The concurrency cap of a named host account in the currently published
    configuration. Inactive, uncapped and person-owned bindings provide no cap.
    Reads one immutable catalogue snapshot, including during hot reload. *)

val catalogue_revision : unit -> int
(** Monotonic revision of the published runtime catalogue. *)

val await_catalogue_change : after:int -> int
(** Wait for a publication newer than [after], without polling. A publication
    that precedes the wait is returned immediately. *)

val config_text_revision : unit -> int
(** Monotonic revision of the runtime.toml text this process committed. It
    moves when a committed text becomes visible on disk, a failure after the
    rename included, and not on catalogue publications that write no text. *)

val await_config_text_change : after:int -> int
(** Wait for a committed text newer than [after], without polling. One that
    precedes the wait is returned immediately. *)

val get_default_route_and_runtimes : unit -> string option * t option * t list
(** The configured default route, its entry runtime and the runtime list from
    one read of the loaded state. [None] means no default is initialized, or
    the process is in multi-account mode where default fallback is disabled. *)
val get_runtime_ids : unit -> string list
val startup_degradation : unit -> startup_degradation option
val startup_degraded : unit -> bool

val exact_output_registry_stale : unit -> exact_output_registry_stale option
(** [Some] from a config commit that kept the exact-output registry until a
    commit replaces it, leaves none published, or boot publishes one. The
    startup report lists it as [exact_output_registry_stale] and names
    [exact_output_registry_stale] in its reasons. *)

val exact_slot_degradation : unit -> exact_slot_degradation
(** The gaps of the loaded file and the lanes they empty. *)

val exact_slot_lacks_body_deadline : t -> bool
(** Whether this runtime, named as an HTTP slot of an exact-output lane, is a
    rule-3 gap: a configured HTTP runtime whose provider declares no
    [exact-body-timeout-s]. The save refusal and the
    runtime listing both read this predicate. *)

val exact_slot_body_deadline_gaps : unit -> exact_slot_body_deadline_gap list
(** The exact slots the loaded file declares on a provider without
    [exact-body-timeout-s], computed when the file was loaded. Boot does not
    refuse the file for them; the exact-output registry leaves them out. *)

val steps_passed_over : unit -> Runtime_config_error.order_refusal list
(** What the loaded file asks for and the turns and jobs of this server go past:
    the steps its catalog says cannot run, and the tables of services nobody
    knows. The steps of a job that is off are not here. *)

val accounts_passed_over : unit -> Runtime_account_admission.at_fault list
(** The accounts of the loaded file something is wrong with. A turn goes past one
    that nothing can call, and the jobs go past every one. The runtimes of one
    that is called are in {!get_runtimes}. *)

val startup_report_to_yojson : unit -> Yojson.Safe.t
(** {!startup_degradation_to_yojson} of the file this server runs on. *)

val jobs : unit -> Runtime_schema.exact_output_lane_decl list
(** The internal jobs of the loaded file. A job does not call the runtimes of a
    step whose model cannot do it. *)

val called_by_jobs : Runtime_schema.config -> (string * string list) list
(** The same for settings nobody runs yet: each job by its
    {!Runtime_schema.exact_lane_key}, with the runtimes a server that comes up
    on them can call for it. *)

val runtimes_and_media : unit -> t list * Runtime_schema.media_overrides
(** Atomically consistent snapshot of configured runtimes plus optional
    [\[runtime.media\]] overrides. *)

val declared_runtimes_and_media : unit -> t list * Runtime_schema.media_overrides
(** {!runtimes_and_media}, with the runtimes this server goes without because
    nothing can call their account. It is for saying why nobody does what the
    file declares; {!Runtime_credential_state.why_not_callable} has the reason. *)

val runtime_id_for_keeper : string -> string option
(** [runtime_id_for_keeper keeper_name] is the route [keeper_name] is assigned.
    In single-user mode it reads [\[runtime.assignments\]] in runtime.toml —
    a declared lane name or a runtime id — or [None] when no explicit assignment
    exists (caller falls back to {!get_default_route}).
    In multi-account mode it reads {!Authz_keeper_state.find_by_engine_name} for
    [keeper_name] and returns its explicitly assigned Runtime id, or [None] when
    the authorization zone is uncertain, no such Keeper exists, or the Keeper
    has no assigned Runtime (never falling back to operator defaults). It is a
    routing label, not necessarily a materialized binding: pass it to
    {!resolve_assignment} to walk the lane, or to
    {!entry_runtime_id_of_route} for the binding the turn opens first. The id
    is opaque (only the AGENT_CORE adapter parses it). Keeper-to-runtime
    assignment is not sourced from keeper TOML. *)

val keeper_assignments : unit -> (string * string) list
(** The [keeper_name -> runtime_id] rows of [\[runtime.assignments\]] that have
    an effect: a row naming a person's Keeper is left out. The list is validated during {!init_default};
    a catalog-unavailable assignment retains its exact configured runtime ID.
    Dashboard/operator surfaces use this to expose assignment blast radius
    without parsing TOML independently. *)

type dashboard_runtime_resolved_snapshot =
  { rs_default_route : string option
  ; rs_spare_lane : Runtime_lane.t option
      (** [\[runtime\].spare], resolved to the declared lane it names. *)
  ; rs_default_runtime : t option
  ; rs_runtimes : t list
  ; rs_assignments : (string * string) list
  ; rs_lanes : Runtime_lane.t list
  ; rs_media : Runtime_schema.media_overrides
  ; rs_config_path : string option
  ; rs_source : (config_source_revision * Runtime_schema.config) option
      (** The configuration as the file writes it, with the revision of the
          text it was read from. [None] before one is loaded. *)
  ; rs_order_refusals : Runtime_config_error.order_refusal list
      (** {!steps_passed_over}, and what would keep a job that is off from
          running. *)
  ; rs_resolve_assignment : string ->
      [ `Lane of Runtime_lane.t | `Unavailable of missing_catalog_model | `Missing ]
  }

val dashboard_runtime_resolved_snapshot : unit -> dashboard_runtime_resolved_snapshot
(** All routing fields and assignment resolution from one loaded-state read. *)

type keeper_dispatch_snapshot
(** Effective route, the candidates the Keeper's walk calls (spare ones
    included for an operator Keeper) and their frozen dispatch identities
    from one loaded-state read. Unrelated config edits do not change it. *)

val keeper_dispatch_snapshot : keeper_name:string -> keeper_dispatch_snapshot
val same_keeper_dispatch :
  keeper_dispatch_snapshot -> keeper_dispatch_snapshot -> bool
(** Unchanged bindings retain their candidate cells across catalog reloads.
    A reassignment, lane edit, removal or binding replacement differs. *)

type dashboard_runtime_defaults_snapshot =
  { default_runtime : t option
  ; runtimes : t list
  ; media : Runtime_schema.media_overrides
  ; config_path : string option
  }

val dashboard_runtime_defaults_snapshot : unit -> dashboard_runtime_defaults_snapshot
(** Capture every value the dashboard's runtime-defaults read shows from one
    immutable loaded-state snapshot. *)

(** The exact-output lanes, one [\[runtime.exact_output_lanes.<id>\]] table
    each. They are {!Standalone_lane.t}, whose [all], [to_id] and [of_id] list
    and spell them; the equation keeps [Runtime.Librarian] and the other
    constructor paths. [Verifier] is the single selector for completion
    judgement calls. *)
type exact_lane = Standalone_lane.t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
      (** Appraises the grade, Task relations and Keeper contribution weights of a confirmed Candle payout. *)
  | Librarian_memory
      (** The lane the Librarian asks through for Memory changes
          ({!Librarian_memory_lane}). Not the working-context pass's
          [librarian_exact]. *)
  | Workspace_memory_curator
      (** The lane the World Memory curator asks through. Declaring
          [librarian_memory] does not start the curator. *)

val verifier_runtime_admission : t -> (unit, string) result
(** The one answer to "can this runtime judge a completion review?", used by
    lane resolution, readiness, dispatch and the runtime-file writer.

    A verifier candidate must take MASC's tools and run without its own,
    which every execution owner can. So what can fail is the model: an
    official client's must have [tools-support]. An Agent Core binding must take inline tools and a system
    prompt, because the review is dispatched with required tools and the managed
    verification.system prompt: without either, the dispatch is refused one
    attempt later by [Keeper_required_tools] or by AGENT_CORE's
    [Unsupported_system_prompt] (#37382). *)

val verifier_cli_slot_admission : runtime_id:string -> (unit, string) result
(** Admit the exact official-client binding with required tool support, without
    expanding any same-named Keeper lane. Lane-only IDs, Agent Core runtimes,
    and clients whose model takes no tools are refused. *)

val verifier_cli_slot_admission_in
  :  runtimes:t list
  -> lane_ids:string list
  -> runtime_id:string
  -> (unit, string) result
(** {!verifier_cli_slot_admission} over an explicit runtime table, for the
    runtime-file writer, which judges the table it just parsed rather than the
    loaded one. Both entry points must reach the same verdict: a slot one
    spelling admits and another refuses is what #37179 was. *)

type verifier_slot_rejection =
  { position : int
  ; slot_id : string
  ; detail : string
  }
(** One declared [verifier_exact] slot the lane cannot judge through.
    [position] counts from 1 along the lane's [slots], so it names the same
    line of runtime.toml as the registry's own rejected-slot report. *)

type verifier_exact_lane_slots =
  { admitted_slots : (string * Types_core.verifier_slot_kind) list
        (** The slots that can judge, with their kind, in declared order. *)
  ; slot_rejections : verifier_slot_rejection list
  }

val verifier_slot_rejection_to_string : verifier_slot_rejection -> string

val verifier_catalog_slot_admission : runtime_id:string -> (unit, string) result
(** {!verifier_runtime_admission} for an id written in [verifier_exact.slots].
    Judgement dispatches that id alone, so it must name a configured runtime;
    whether the same id is also an exact-output target is the registry's
    question, not this one. *)

val verifier_exact_lane_admission
  :  declared:Runtime_schema.exact_output_lane_decl
  -> registry_slots:Runtime_exact_output_registry.lane_slot list
  -> verifier_exact_lane_slots
(** Split one declared lane into the ids that can judge, in declared order,
    and the ones that cannot, numbering positions from the declaration so a
    rejected sibling does not shift them. A slot absent from [registry_slots]
    is skipped rather than rejected again: publication already reports it,
    with a cause this module cannot see. *)

val verifier_exact_lane_resolution : unit -> (verifier_exact_lane_slots, string) result
(** {!verifier_exact_lane_admission} applied to the published lane. The
    registry carries the ids verbatim because only this module holds the
    runtime table that answers admission. *)

val verifier_exact_lane_slots : unit -> ((string * Types_core.verifier_slot_kind) list, string) result
(** Acquire slot ids with their immutable admission kind, in the lane's one
    declared order — the single provider-selection SSOT for
    completion-authority judgement calls. [Error] names why the lane cannot
    judge (registry not published, lane unconfigured, or every declared slot
    rejected); there is no fallback to another route. New acquisitions remain
    fenced during publication. The acquired kind survives later activity or
    declaration changes; it does not freeze the runtime execution binding. *)

val verifier_exact_lane_readiness : unit -> (verifier_slot_rejection list, string) result
(** Whether the [verifier_exact] lane has a slot that can be dispatched now,
    for a caller that reports authority readiness rather than walking the lane.
    [Ok] carries the declared slots the lane cannot judge through, so a short
    lane says why it is short; [Error] names every rejection. This answers from
    the same admission as {!verifier_exact_lane_slots}: the two used to
    apply different predicates to catalog slots, and that disagreement let the
    authority start on a lane that refused every review (#37382). *)

val verifier_exact_slot_admission : candidate_kind:Types_core.verifier_slot_kind -> runtime_id:string -> (unit, string) result
(** Validate one configured direct slot. A declared CLI slot retains its
    execution-kind constraint, including when the lane is off. New implicit
    reviews acquire the lane through [verifier_exact_lane_slots] first; this
    candidate check does not revoke an already acquired review when activity
    changes. Explicit single-runtime overrides remain independent of lane activity. *)

val media_overrides : unit -> Runtime_schema.media_overrides
(** Optional [\[runtime.media\]] overrides ([vision_reader], [image_generator]).
    When unset, vision reading and image generation derive automatically from
    configured runtimes' capabilities. *)

val lanes : unit -> Runtime_lane.t list
(** [\[runtime.lanes.<id>\]] ordered failover candidate lists. Each lane carries
    an ordered list of runtime ids validated at load. *)

val browser_configuration : unit -> Browser_configuration.t option
(** Published Browser configuration. [None] means the runtime configuration
    is unavailable. Activity follows this snapshot immediately; backend paths
    are consumed when the server installs its executors. *)

val machine_configuration : unit -> Machine_configuration.t option
(** Activity from the same atomic published configuration as Runtime. [None]
    means no valid configuration is currently published. *)

val media_reader_declarations : unit -> Runtime_schema.media_reader_decl list option

(** The parsed configuration that {!set_loaded} materialized the active runtime
    table from, carried in the same atomic loaded state. [None] before boot
    publishes a runtime configuration or after {!enter_setup_required}. *)
val source_config : unit -> Runtime_schema.config option

val turned_off_ids : unit -> string list
(** The bindings the loaded file declares and turns off ([enabled = false]
    on the binding or its provider), the ones of the steps this server came up
    past, and the ones of {!accounts_passed_over}, from the same loaded state as
    {!get_runtimes}. An exact-lane slot naming one is dropped, not refused
    (RFC exact-lane-walks-one-slot-list §3.2 Q5). Boot and the deployment
    preflight judge the loaded file with these; a save preview judges its
    own text's set instead. *)

val exact_slot_kind_of_id : string -> Runtime_schema.exact_slot_kind
(** What an exact-lane slot id is, read from the loaded runtime table (RFC
    exact-lane-walks-one-slot-list §3.2): the kind of the runtime it names,
    enabled or turned off. Load refuses a slot whose id no binding carries; such
    an id reads as an HTTP slot here. *)
(** The immutable declaration list from the same atomic loaded state.
    [None] means no configuration is published; [Some []] is a valid published
    configuration with no media reader declarations. A returned list remains
    that exact snapshot after reload or restore. Declaration order is preserved
    and does not select a reader, confer priority, or probe an executable. *)

(** [\[keeper_readers\] operator_keepers] of {!source_config}: who reads an
    Operator Keeper's private records besides an Admin session (RFC
    keeper-events-reach-their-readers D6). [None] while no configuration is
    published; a reader treats that as no one besides an Admin session. *)
val operator_keeper_readers : unit -> Runtime_keeper_readers.operator_keepers option

val lsp_servers : unit -> Lsp_process_manager.language -> string * string list
(** [\[lsp.servers\]] applied over the client's own table: the command that
    starts a language's server, the operator's where one was written for that
    language. Pass it as [~servers] to the language-server pool and spawn. *)

val resolve_assignment :
  string -> [ `Lane of Runtime_lane.t | `Unavailable of missing_catalog_model | `Missing ]
(** Resolve a keeper assignment to a lane. The id names a declared lane or a
    runtime, and a lane of that name is taken first; an id naming a bare runtime
    resolves to a lane holding that runtime alone. A lane walks exactly the
    candidates it declares.
    In multi-account mode, IDs registered as person runtimes resolve ONLY via
    the person side-table (never falling back to the host table); non-person
    IDs resolve via host lanes/runtimes. *)

module Routing : sig
  type snapshot

  val capture : unit -> snapshot
  val resolve_assignment :
    snapshot -> string ->
    [ `Lane of Runtime_lane.t | `Unavailable of missing_catalog_model | `Missing ]
  val get_runtime_by_id : snapshot -> string -> t option
end
(** One publication of runtime.toml for a route and all the bindings
    inspected while shaping its prompt. Account authorization is still
    checked on each lookup. A deferred walk already has concrete ids. *)

val resolve_assignment_for_keeper :
  keeper_name:string ->
  string ->
  [ `Lane of Runtime_lane.t | `Unavailable of missing_catalog_model | `Missing ]
(** Owner-scoped assignment resolution: in multi-account mode, a Person Keeper
    resolves ONLY person runtimes (never host lanes), an Operator Keeper
    resolves ONLY host lanes/runtimes (never person runtimes), and unregistered
    keepers or uncertain zones return [`Missing].
    [`Unavailable] preserves the configured identity when its capability catalog
    entry is absent. [`Missing] means the id was not configured. Neither selects
    the default in place of the requested runtime. *)

(** Whether a walk goes on into [\[runtime\].spare] after its assignment's
    candidates. Only an operator Keeper's turn does; a person's Keeper turn, a
    guest's turn of one, a fork or patch walk, a one-shot walk and Lane Add-on
    sampling keep to their assignment. *)
type spill =
  | Own_assignment_only
  | Operator_keeper_spill
[@@deriving eq]

(** [Operator_keeper_spill] exactly for a Keeper
    {!Runtime_account_access.engine_keeper_admission} admits as a registered
    operator Keeper: the Keepers whose turns walk as operator turns. *)
val spill_of_keeper : keeper_name:string -> spill

(** The candidates a walk of [lane] may call. With [Operator_keeper_spill] and
    a spare lane loaded, the spare lane's candidates follow the lane's when the
    host table binds them, their context window is known and at least the
    smallest window the lane's candidates know, and no person registered them.
    Otherwise, or while the authorization zone cannot say who registered what,
    the lane's alone. *)
val lane_walk : ?keeper_name:string -> spill:spill -> Runtime_lane.t -> Runtime_lane.walk

val entry_runtime_id_of_route : ?keeper_name:string -> string -> string option
(** The concrete binding id a route opens first: the declared lane's entry
    candidate, or the runtime itself when the route names one. [None] when the
    route names neither. Callers needing a materialized runtime resolve the
    route here first — {!get_runtime_by_id} knows nothing about lanes and
    answers [None] for a lane name. *)

val get_runtime_by_id : string -> t option
(** [get_runtime_by_id id] is the materialized runtime whose binding-key id
    ["provider.model"] equals [id], or [None] if that runtime is not active.
    {!resolve_assignment} distinguishes a catalog-unavailable configured ID
    from an unknown ID. Used by the keeper turn driver to dispatch to the requested runtime (a
    keeper's runtime assignment or the default); [None] makes the driver
    fail fast rather than silently substituting the default. *)

val temperature_of_runtime_id : string -> float option
(** {!Runtime_instance.temperature_of_runtime} of the runtime with that id, and
    [None] for an id that is not configured. A Keeper turn sends it, and its
    own default ([turn] temperature) when there is none. *)

val reasoning_effort_of_runtime_id : string -> Llm_provider.Reasoning_effort.t option
(** Per-model [reasoning-effort] from runtime.toml, or [None] when unset or
    the runtime id is unknown. Consumed by
    {!Runtime_inference.resolve_reasoning_effort}. *)

val context_rollover_threshold_of_runtime_id : string -> float option
val tail_window_messages_of_runtime_id : string -> int option
val compaction_keep_ratio_of_runtime_id : string -> float option

val agent_compaction_threshold_of_runtime_id : string -> float option
(** Per-model [agent-compaction-threshold] from runtime.toml, or [None] when
    unset or the runtime id is unknown. The ACP Keeper passes it, times the
    lane's limit, to the host it starts. *)


val quota_scope_of_runtime_id : string -> Runtime_quota_window.scope option
(** Non-secret quota-scope identity of the runtime's provider
    ({!Runtime_quota_window.scope_of_credential}): rows sharing one
    credential account share one scope, so an exhausted window recorded on
    one row demotes every sibling backed by the same account. [None] when
    the runtime id is unknown. Consumed by
    {!Runtime_quota_window.demote_order} and the matching note site. *)

val top_p_of_runtime_id : string -> float option
(** Request [top_p] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when the runtime is not configured or no explicit value is
    declared.  This projects the Provider_config SSOT used for dispatch. *)

(** Request [top_k] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when absent. *)

(** Request [min_p] from the materialized AGENT_CORE provider config for runtime [id],
    or [None] when absent. *)

val pricing_of_runtime_id : string -> float option * float option
(** [(price_input, price_output)] per-million-token USD rates declared on the
    runtime [id] binding in runtime.toml, or [(None, None)] when the runtime is
    not configured or the operator left the rates unset.  Consumed by the
    turn-record writer so the dashboard renders actual cost or
    absence rather than a fabricated Claude default. *)

val get_default_route : unit -> string
(** [\[runtime\].default] as the file writes it: a declared lane's id or a
    runtime's. A keeper with no assignment is routed by this, resolved through
    {!resolve_assignment} like any assignment, so the default walks a lane's
    candidates whenever it names one. {!get_default_runtime_id} answers with
    the runtime that route enters on. Raises when no runtime is loaded, like
    {!get_default_runtime_id}, or in multi-account mode where default-route
    fallback is disabled. *)

val get_default_runtime_id : unit -> string
(** The runtime binding where the current default route enters: the route
    itself may be a lane name, which {!get_default_route} returns instead.
    @raise Failure if {!init_default} has not run or in multi-account mode. No
    silent fallback: an unresolved default is a startup-ordering bug, not a
    recoverable condition. Callers must invoke this at runtime, never as a
    module-level [let] binding (would crash config-less test binaries). *)

val config_path : unit -> string option
(** Path to the runtime config TOML, or [None] if unresolved. Delegates to
    [Config_dir_resolver]. *)

val runtime_config_path_missing_message : string
(** The one spelling of "no runtime config path resolves", shared by both
    error producers and the dashboard route that maps it to 404. Consumers
    that need to BRANCH on the condition use {!config_path} (or the typed
    results) rather than matching this sentence. *)

val load_config_observation :
  ?runtime_config_path:string -> unit -> (config_observation, string) result
(** Load one immutable runtime.toml observation, including its exact source
    revision. *)

val save_config_text :
  ?runtime_config_path:string -> string -> (config_commit_receipt, string) result
(** Validate raw runtime.toml and prepare its exact-output replacement without
    changing the active registry: a resolver snapshot built from the catalog
    {!exact_output_resolver_catalog} names for the runtimes this text loads,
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
    could use ({!enter_setup_required}).

    Refused when the text leaves a Fusion preset seat, enabled or not, naming
    a route a run cannot resolve in the text, unless that seat (same preset,
    kind and trimmed route) already did not resolve in the file on disk: every
    run of the preset would fail there, with [unknown_route] when no lane or
    runtime has the name and [route_unavailable] when it names a runtime the
    model catalog cannot serve. So removing or renaming a
    [\[runtime.lanes.<id>\]] table here is refused while a seat names it, as it
    is through {!remove_runtime_lane}. *)

type key_files =
  | Are_here  (** An account whose key file is missing refuses the save. *)
  | May_follow
      (** It does not: the account answers nothing until its file arrives, as
          when the file goes away after a save. *)

val save_config_text_if_current :
  ?runtime_config_path:string ->
  ?key_files:key_files ->
  expected_source_path:string ->
  expected_source_revision:string ->
  string ->
  (config_commit_receipt, config_edit_error) result
(** Save an editor's complete source only if its observed path and lowercase
    SHA-256 revision still identify the file. Read, comparison and commit share the config
    write lock. A conflict returns the current immutable observation without
    writing the file or changing runtime/registry state. A matching revision
    uses {!save_config_text}'s validation, durability and application contract.
    [key_files] is {!Are_here} when left out.
    Invalid revisions and read/validation/write failures are [Config_edit_failed]. *)

type models_edit =
  { receipt : config_commit_receipt
  ; undo : Runtime_models_edit.change list option
    (** The changes that take this one back, and that a save right after it
        accepts. [None] when there are none: the file lost a setting no change
        can write, or a step this server refuses to write. *)
  ; comments_lost : bool
    (** A comment inside what was rewritten is gone, and [undo] does not bring
        it back. *)
  ; unapplied : string list
    (** What the file says and the running exact-output registry does not
        follow, in words. *)
  ; before : Runtime_schema.config
  ; after : Runtime_schema.config  (** The settings as the file now says them. *)
  }

type models_edit_error =
  | Models_refused of Runtime_models_edit.refusal list
      (** Nothing was written. Each refusal names the place at fault. *)
  | Models_source_conflict of config_observation
      (** The file is no longer the revision the changes were made on. *)
  | Models_edit_failed of string

val edit_models :
  ?replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
  ?runtime_config_path:string ->
  expected_source_revision:string ->
  Runtime_models_edit.change list ->
  (models_edit, models_edit_error) result
(** Make every change or none, and commit the text as {!save_config_text}
    does. Read, comparison and commit share the config write lock. No change
    at all loads the file as it is now, so an edit made by hand takes effect.
    [replace_file] is as in {!commit_config_text_locked}. A caller learns from
    it whether the file was replaced, also when this raises. *)

val connect_accounts :
  ?runtime_config_path:string ->
  expected_source_revision:string ->
  (Runtime_schema.config ->
  (Runtime_models_edit.connection, Runtime_models_edit.refusal list) result)
  list ->
  Runtime_models_edit.change list ->
  (models_edit * Runtime_schema.provider list, models_edit_error) result
(** {!edit_models} with accounts the file does not have, which it connects
    before the changes and answers with. Each is made from the settings read
    under the lock, so its name is free there. *)

type asked_step =
  { account : string  (** The account the step calls first. *)
  ; runtime : t  (** Of that call alone, to ask it once. *)
  ; in_use : t list
    (** The loaded runtimes by which the orders, the jobs and the media seats
        of the file call the account for the same step. An order with a window
        of its own calls it by another id than the step alone has, and keeps
        its own mark of what the account last did. *)
  }

type unasked_step =
  | Cannot_be_asked of Runtime_models_edit.refusal list
  | Account_unread of
      { account : string
      ; why : Runtime_account_fault.unread
      }  (** Nothing can call the account. *)

val runtime_of_step :
  content:string ->
  Runtime_schema.config ->
  Runtime_schema.order_step ->
  (asked_step, unasked_step) result
(** What it takes to ask a step. The file, [content] and what the loader reads
    of it, need not hold the step; nothing is written or published. *)

val set_api_concurrency_if_revision :
  ?runtime_config_path:string ->
  runtime_id:string ->
  max_concurrent:int ->
  expected_source_revision:string ->
  unit ->
  (config_commit_receipt, config_edit_error) result
(** Change the declared allowance for all capped HTTP bindings sharing the
    runtime's admission endpoint. The configuration revision is checked at
    commit before replacing the file and publishing the scheduler allowance. *)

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
  (config_commit_receipt, config_commit_error) result
(** Validate and commit runtime.toml, then republish the live runtime
    registry, for a caller that already holds the config write lock:
    {!with_config_lock} took the durable lock and resolved the keeper
    journal. Everything else is {!save_config_text}'s -- the same validation,
    the same atomic replace, the same receipt. Callers outside the lock use
    {!save_config_text}; replacing the file without this commit leaves the
    published registry at its previous snapshot until the next restart. *)

val edit_config_text :
  ?runtime_config_path:string ->
  (string -> string) ->
  (config_commit_receipt, string) result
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
      { observation : config_observation
      ; lock_warnings : config_lock_warning list
      }
      (** The edit returned the text already stored. The lock warnings are
          the ones a commit's receipt would have carried. *)
  | Config_text_committed of config_commit_receipt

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
  ?key_files:key_files ->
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
    [key_files] is {!Are_here} when left out. *)

val preview_config_text :
  ?runtime_config_path:string -> string -> (string list, string) result
(** Run the same save precondition as {!validate_config_text}. On success,
    say in words which exact-output slots the save would leave out, or why the
    internal jobs would not follow the text. The preview never writes or
    publishes. *)

val set_runtime_id_for_keeper :
  ?runtime_config_path:string ->
  keeper_name:string ->
  runtime_id:string ->
  unit ->
  (keeper_assignment_write config_lock_receipt, string) result
(** Persist [keeper_name] -> [runtime_id] in
    [\[runtime.assignments\]] (runtime.toml SSOT), validate the resulting
    runtime config, atomically write it, and refresh the in-process runtime
    assignment cache. *)

val clear_runtime_id_for_keeper :
  ?runtime_config_path:string ->
  keeper_name:string ->
  unit ->
  (keeper_assignment_write config_lock_receipt, string) result
(** Remove [keeper_name] from [\[runtime.assignments\]], validate the resulting
    runtime config, atomically write it, and refresh the in-process runtime
    assignment cache. *)

val set_runtime_spare :
  ?runtime_config_path:string ->
  lane_id:string option ->
  unit ->
  (config_commit_receipt, string) result
(** Persist [\[runtime\].spare] through the same writer as
    {!set_runtime_default}: [Some lane_id] names the lane an operator Keeper's
    walk goes on into, [None] removes the key. The commit refuses a name that
    is not a declared conversation lane. *)

val set_runtime_default :
  ?runtime_config_path:string ->
  runtime_id:string ->
  unit ->
  (config_commit_receipt, string) result
(** Persist [\[runtime\]].default through the runtime.toml SSOT writer,
    validate the resulting config, atomically write it, and refresh the
    in-process runtime cache. *)

val runtime_default_text : runtime_id:string -> string -> (string, string) result
(** The edit {!set_runtime_default} commits, applied to a runtime.toml text.
    A command that saves through the running server (RFC-0482 §3.2) applies
    it to the text the server holds. *)

val first_run_runtime_text :
  ?fallback_runtime_ids:string list ->
  runtime_id:string ->
  string ->
  (string, string) result
(** The edit {!set_first_run_runtime} commits, applied to a runtime.toml text,
    for the same reason as {!runtime_default_text}. [Error] when an id is
    blank, repeated or spans lines, or names no enabled, materialized runtime
    of the text, with the model catalog this process loaded. The validation
    of the whole file is the writer's, on commit. An official client whose
    binding declares no [max-concurrent] becomes the default but is not
    written into any exact-output lane's [slots]: the operator declares its
    seats first, then runs setup again. *)

val set_first_run_runtime :
  ?runtime_config_path:string ->
  ?fallback_runtime_ids:string list ->
  runtime_id:string ->
  unit ->
  (config_commit_receipt, string) result
(** Atomically select the default runtime and bind the librarian, Board attention,
    Host Gate judge, and verifier exact-output lanes to that same runtime.
    The declared lane named after the primary runtime contains that runtime followed
    by [fallback_runtime_ids], in order. Exact-output lanes remain primary-only:
    HTTP runtimes use catalog slots; official clients use CLI slots. All candidates
    must be distinct, enabled, materialized runtime IDs. Keeper assignments are
    preserved. Intended for an explicit first-install setup action, since
    existing lane choices are replaced. Validation failures leave the configuration unchanged. *)

val set_runtime_lane_candidates :
  ?runtime_config_path:string ->
  ?expected_source_revision:string ->
  lane_id:string ->
  runtime_ids:string list ->
  unit ->
  (config_commit_receipt, lane_set_error) result
(** Persist [\[runtime.lanes."<lane_id>"\]].candidates through the runtime.toml
    SSOT writer, validate the resulting config, atomically write it, and refresh
    the in-process runtime cache. The list order is the failover order. Creates
    the lane table when the id has none — a runtime whose lane was synthesized
    ([self]) becomes a declared lane the first time an operator adds a
    candidate to it. An empty [runtime_ids] is rejected: a lane that resolves to
    nothing is not the same edit as removing the lane. When
    [expected_source_revision] is supplied, the file's source revision is
    compared while holding the write lock before replacing the whole order.
    A stale revision returns a typed conflict with both revisions. *)

val create_runtime_lane :
  ?runtime_config_path:string ->
  lane_id:string ->
  runtime_ids:string list ->
  unit ->
  (config_commit_receipt, string) result
(** Declare a new [\[runtime.lanes."<lane_id>"\]] with [runtime_ids] as its
    candidates, through the same validated write as
    {!set_runtime_lane_candidates}. One refusal, read under the write lock:
    the file already declares that lane, and a create that landed on it would
    replace its candidates without the operator having seen them.

    A [lane_id] that is also a runtime id is allowed and shadows that runtime:
    every keeper naming it, and every unassigned keeper when it is
    [\[runtime\].default], walks the lane's candidates. {!set_first_run_runtime}
    writes exactly that pair, so refusing it here left the install path's own
    output beyond an operator's reach. The Runtime surface marks which lanes a
    table declares. *)


val rename_runtime_lane :
  ?runtime_config_path:string ->
  lane_id:string ->
  new_lane_id:string ->
  unit ->
  (config_commit_receipt, string) result
(** Rename [\[runtime.lanes."<lane_id>"\]] to [new_lane_id] and rewrite every
    reference to it in the same validated write: the [\[runtime.assignments\]]
    entries that name it, [\[runtime\].default] when it does, and every Fusion
    preset seat that names it (rewritten through {!Fusion_config_writer}). A
    lane's name is its routing key ({!resolve_assignment} reads a lane before a runtime of
    the same id), so a file written with a reference missed would route those
    keepers to a lane that is no longer declared -- which is also why this is
    not a remove followed by a create.

    Refused when the file does not declare [lane_id], when it already declares
    [new_lane_id] (as a lane or as a header the line editor can see), and when
    the lane is not written as its own table.

    [\[runtime\].default] takes the new name like an assignment does, because
    it holds a route ({!get_default_route}).

    When a seat names the lane, the rename needs [\[fusion\]] to load, since
    the seats are rewritten through the Fusion writer; it is refused while
    [\[fusion\]] does not load, and when the writer cannot address a preset
    with a seat on the lane (inline [judges] tables, dotted
    [presets.<name>.judge] keys). When no seat names the lane, [\[fusion\]] is
    only read for its seats.

    What the rename does not reach:
    - A Fusion run already in progress resolves each seat when it reaches it,
      so a rename during the run can fail that run's judge.
    - A rewritten seat line loses its trailing comment, as any value
      {!Fusion_config_writer} rewrites does. *)

val remove_runtime_lane :
  ?runtime_config_path:string ->
  lane_id:string ->
  unit ->
  (config_commit_receipt, string) result
(** Remove the [\[runtime.lanes."<lane_id>"\]] table through the runtime.toml
    SSOT writer. Refused while a keeper still routes through the lane id,
    naming each way it does: an entry of [\[runtime.assignments\]],
    [\[runtime\].default], which every unassigned keeper walks, or a Fusion
    preset seat. The seats are read without validating the presets
    ({!Fusion_config.seat_routes_of_toml}), so an invalid preset elsewhere does
    not block the remove; both lane writers refuse only while a [\[fusion\]]
    value has the wrong TOML type and the seats cannot be read. Every save also
    refuses a Fusion seat that would stop resolving ({!save_config_text}). A
    keeper's route is read as a lane before a runtime ({!resolve_assignment}), so
    removing the lane would either fail the load or silently hand those
    keepers the runtime of the same id. Refused when the file does not declare
    the lane as its own table. *)

val remove_runtime_lane_if_revision :
  ?runtime_config_path:string ->
  expected_source_revision:string ->
  lane_id:string ->
  unit ->
  (config_commit_receipt, lane_set_error) result
(** Remove a named lane only while the source revision still matches, with
    comparison and publication under the same runtime configuration lock. *)

val set_exact_output_lane_slots :
  ?runtime_config_path:string ->
  lane:exact_lane ->
  slots:string list ->
  unit ->
  (config_commit_receipt, string) result
(** Persist [\[runtime.exact_output_lanes.<id>\]].slots the same way
    {!set_runtime_lane_candidates} persists conversation-lane candidates: the
    SSOT writer, full validation, atomic write, cache refresh. The list order
    is the walk order of the lane. An empty [slots] is rejected — mandatory
    exact lanes fail the boot fail-closed without one, so a lane that resolves
    to nothing is not the edit an operator is making. A lane the file does not
    declare yet gets its table; [lane] is one of the lanes the server runs, so
    that table is read. A lane the file declares other than as its own table
    (inline, or through dotted keys) is refused rather than declared twice.
    HTTP and CLI slots mix in the one list; each slot's kind is read from the
    runtime its id names when the whole file loads. *)

val append_exact_output_lane_slot :
  ?runtime_config_path:string ->
  lane:exact_lane ->
  slot:string ->
  unit ->
  (config_commit_receipt, string) result
(** Add [slot] to the end of [\[runtime.exact_output_lanes.<id>\]].slots as
    the file declares it, read under the runtime.toml write lock, and commit
    the result like {!set_exact_output_lane_slots}. An official client and an
    HTTP binding go to the same end of the one list. Declared slots the
    exact-output registry did not admit stay in place. Refused, by name, when
    the lane already declares [slot]. Tables are created and refused as
    {!set_exact_output_lane_slots} says. *)

type exact_slot_move =
  | Move_slot_up
  | Move_slot_down
  | Move_slot_first
      (** Which way {!move_exact_output_lane_slot} walks a slot through the
          declared order, which is the order the lane walks. *)

val drop_exact_output_lane_slot :
  ?runtime_config_path:string ->
  lane:exact_lane ->
  slot:string ->
  unit ->
  (config_commit_receipt, string) result
(** Take [slot] out of [\[runtime.exact_output_lanes.<id>\]].slots, read
    under the write lock for the reason {!append_exact_output_lane_slot}
    gives: the caller names one slot rather than an order rebuilt from the
    admitted view, so declared slots the registry rejected stay. Refused when
    the lane declares no such slot, naming what it does declare, and when
    [slot] is the lane's last slot -- a lane that resolves to nothing is not
    this edit; remove the lane's table. *)

val move_exact_output_lane_slot :
  ?runtime_config_path:string ->
  lane:exact_lane ->
  slot:string ->
  move:exact_slot_move ->
  unit ->
  (config_commit_receipt, string) result
(** Exchange [slot] with its neighbour, or promote it to the first position
    while preserving the relative order of the other candidates, in
    [\[runtime.exact_output_lanes.<id>\]].slots read under the write lock like
    {!drop_exact_output_lane_slot}. A slot passes slots of the other kind
    freely: the one list is the walk order. Refused when the lane declares no
    such slot, and when a neighbour move would pass the end. Promoting an
    already first candidate is also refused, leaving the order unchanged. *)

val replace_exact_output_lane_slot :
  ?runtime_config_path:string ->
  lane:exact_lane -> slot:string -> replacement:string -> unit ->
  (config_commit_receipt, string) result
(** Replace one declared candidate at its current position under the write
    lock. The replacement may be of either kind and must not already occur in
    the lane. Other candidates are preserved. *)

val enter_setup_required : reason:Runtime_startup_state.reason -> unit -> unit
(** Clear model dispatch state after startup configuration failure. Owner and
    workspace readiness are managed independently by server bootstrap. *)

val with_config_lock : runtime_config_path:string -> (unit -> ('a, string) result) -> ('a, string) result
(** Serialize an owner configuration activation with the existing file writers.
    Reject an unresolved configuration journal before invoking the action.
    The action must not recursively invoke a config writer. *)

val with_config_lock_observed : runtime_config_path:string -> (unit -> 'a) ->
  ('a config_lock_receipt, string) result
(** The same writer admission, retaining completed action values and lock-release
    warnings separately. The action must not recursively invoke a config writer. *)
val attach_lock_warnings : config_lock_warning list -> config_commit_receipt -> config_commit_receipt
(** Attach the owning lock's observed release warnings to its completed commit. *)

val with_manifest_config_lock :
  runtime_config_path:string -> manifest_path:string ->
  (unit -> ('a, string) result) -> ('a, string) result
(** Manifest-only mutations use the same manifest-then-runtime lock order as
    composite Keeper configuration writes. The action must not reacquire either
    lock. Both locks cover the authoritative read and mutation. *)
