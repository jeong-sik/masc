(** Which slots of the Verifier's exact-output lane can judge a completion review. *)

open Runtime_instance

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

(** Why the published lane has no slot to split. *)
type verifier_exact_lane_error =
  | Verifier_registry_unread of Runtime_exact_output_registry.unread
  | Verifier_lane_unresolved of
      { error : Runtime_exact_output_registry.lane_resolution_error
      ; declared_slot_ids : string list
            (** The slots the lane declares. Empty when nobody of its steps does
                its work, or when nothing declares the lane. *)
      }

val verifier_exact_lane_error_to_string : verifier_exact_lane_error -> string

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

val verifier_exact_lane_resolution :
  unit -> (verifier_exact_lane_slots, verifier_exact_lane_error) result
(** {!verifier_exact_lane_admission} applied to the published lane. The
    registry carries the ids verbatim because only this module holds the
    runtime table that answers admission. *)

val verifier_exact_lane_slots :
  unit -> ((string * Types_core.verifier_slot_kind) list, string) result
(** Acquire slot ids with their immutable admission kind, in the lane's one
    declared order — the single provider-selection SSOT for
    completion-authority judgement calls. [Error] names why the lane cannot
    judge (registry not published, lane unconfigured, or every declared slot
    rejected); there is no fallback to another route. New acquisitions remain
    fenced during publication. The acquired kind survives later activity or
    declaration changes; it does not freeze the runtime execution binding. *)

val verifier_exact_slot_admission :
  candidate_kind:Types_core.verifier_slot_kind -> runtime_id:string -> (unit, string) result
(** Validate one configured direct slot. A declared CLI slot retains its
    execution-kind constraint, including when the lane is off. New implicit
    reviews acquire the lane through [verifier_exact_lane_slots] first; this
    candidate check does not revoke an already acquired review when activity
    changes. Explicit single-runtime overrides remain independent of lane activity. *)

val report_verifier_exact_lane_admission : unit -> unit
