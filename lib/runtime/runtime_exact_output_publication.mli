(** What the exact-output registry is built from, which lane slots it goes without, and what a commit of runtime.toml does to it. *)

open Runtime_config_error
open Runtime_instance

val exact_output_registry_application_to_string :
  Runtime_config_projection.exact_output_registry_application -> string
(** One English line for a log or a warning. *)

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
  :  turned_off_ids:string list
  -> gaps:exact_slot_body_deadline_gap list
  -> Runtime_exact_output_registry.t
  -> unit
(** Log what [registry] left out: rejected lane slots (a slot rule 3 left out
    is counted, not named again), [verifier_exact] slots that cannot judge, and
    the optional lanes with nothing admitted. A rejected slot's rule-3 gap is
    read from [gaps] and whether it is turned off from [turned_off_ids], both
    the ones [registry] was built from.
    Boot runs it after publishing and
    every config commit that replaces the registry runs it when what it
    reports changed (a kept registry's rejected slots are listed without a
    reason, because it was built from an earlier text). The rule-3 slots
    and lanes themselves are named by {!warn_exact_slot_degradation}. *)

val rejected_exact_slot_refusals
  :  turned_off_ids:string list
  -> gaps:exact_slot_body_deadline_gap list
  -> Runtime_exact_output_registry.rejected_slot list
  -> string list
(** One sentence per slot that a publication goes without: its lane, position
    and id, and why it is left out. They are the words {!report_exact_output_registry} logs. A slot
    in {!turned_off_ids} has no sentence: it is
    dropped, not refused (RFC exact-lane-walks-one-slot-list §3.2 Q5). A slot
    in [gaps] gets the sentence {!warn_exact_slot_degradation} logs for it.
    [turned_off_ids] and [gaps] are the ones the registry was built from. The deployment preflight refuses a
    runtime.toml with these, after it has refused any rule-3 gap with
    {!Runtime_config_error.exact_slot_degradation}'s own list, so there a rule-3 slot does not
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

val exact_output_cli_runtime_ids : t list -> string list
(** The runtimes an exact lane calls as CLI slots
    ({!Runtime_schema.exact_slot_kind_of_api_format}): the ids a registry
    publication admits as written rather than as catalog targets. *)

type exact_output_commit_plan =
  | Commit_without_registry
  | Commit_with_registry of
      { prepared : Runtime_exact_output_registry.prepared_replacement
      ; application : Runtime_config_projection.exact_output_registry_application
      ; gaps : exact_slot_body_deadline_gap list
      }

val plan_exact_output_commit :
  config_path:string -> runtimes:Runtime_instance.t list -> turned_off_ids:string list ->
  lanes:Runtime_schema.exact_output_lane_decl list -> (exact_output_commit_plan, string) result

val exact_output_report_view :
  unit ->
  ((string * string) list * string list) option * (string * string * string) list * string list * Runtime_exact_output_registry.publication_error option

val record_registry_freshness : Runtime_config_projection.config_commit_receipt -> unit
(** Mark a retained resolver as stale or a rebuilt one as current while
    the replacement still excludes readers. Does not read the registry. *)

val report_registry_change :
  path:string -> turned_off_ids:string list ->
  previous_view:((string * string) list * string list) option * (string * string * string) list * string list * Runtime_exact_output_registry.publication_error option ->
  Runtime_config_projection.exact_output_registry_application -> unit
(** Report the resulting views only after the replacement releases readers. *)
