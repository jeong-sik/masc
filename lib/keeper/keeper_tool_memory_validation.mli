(** Pure memory mutation argument validation and typed failure evidence. *)

(** Which half of a derivation arrived without the other. *)
type derivation_half =
  | Rule_id_without_premise_ids
  | Premise_ids_without_rule_id

(** Why the [rule_id] and [premise_ids] this call carried cannot name a
    derivation. Closed and produced only by {!validate_memory_write_args}, so a
    new refusal has to say what to change before it can be made.
    [Keeper_memory_os_types.is_memory_id] stays the single premise grammar;
    this type only records which element broke it and where. *)

type derivation_rejection =
  | Rule_id_not_a_string
  | Premise_ids_not_an_array
  | Rule_id_blank
  | Premise_ids_empty
  | Premise_not_a_string of { index : int }
  | Premise_repeated of
      { index : int
      ; premise_id : string
      }
  | Premise_not_a_memory_id of
      { index : int
      ; premise_id : string
      }

(** Why a [keeper_memory_write] call wrote nothing, or cannot say what it
    wrote. *)
type memory_write_error_kind =
  | Content_empty
  | Source_path_invalid
  | Source_sha256_invalid
  | Source_sha256_without_path
  | Source_changed_since_read
  | Source_read_failed of Keeper_memory_source_current.source_read_failure
  | Derivation_incomplete of derivation_half
  | Derivation_invalid of derivation_rejection
  | Derived_source_path_unsupported
  | Board_ref_invalid
      (** [board_post_id] or [board_comment_id] is not a string, is blank, or
          fails the Board id grammar. *)
  | Board_comment_without_post
      (** [board_comment_id] was given without [board_post_id]. *)
  | Board_ref_with_derivation_unsupported
      (** A Board reference is an observation source; a derived conclusion
          cannot carry one. *)
  | Board_ref_with_source_path_unsupported
      (** A source-bound claim already names its file; it cannot also name a
          Board post. *)
  | Unsupported_derivation
  | Supersedes_invalid
      (** [supersedes] is not a string holding a memory identity. *)
  | Supersedes_with_source_path_unsupported
      (** [supersedes] names an ordinary current fact; a source-bound claim
          is replaced by writing its [source_path] again. *)
  | Supersedes_self
      (** The new claim has the exact bytes of the fact it supersedes. *)
  | Supersedes_not_current
      (** No current fact has the [supersedes] identity, and the claim is
          not current either. *)
  | Supersedes_premise_of_successor
      (** The new claim is derived and one of its missing premises is the
          fact [supersedes] removes. *)
  | Memory_unwritable of Keeper_memory_writer_answer.unwritable
      (** Memory took no write, for a reason that is not in the arguments. *)
  | Ordinary_persistence_failed
      (** The ordinary store did not confirm the outcome of this write. *)
  | Source_persistence_failed of Keeper_memory_budget_laws.Replacement.evidence
      (** The replacement stage distinguishes refusal, an uncertain save and
          a confirmed rename. The last carries the published revision. *)
  | Commit_receipt_inconsistent

type file_binding = { path : string; expected_sha256 : Keeper_memory_file.digest option }

(** What a [keeper_memory_write] call asks for. A claim bound to a file has
    only that file behind it. An ordinary one says what it was observed in or
    derived from, and may take the place of another fact. *)
type memory_write =
  | Source_bound of
      { body : string
      ; source : file_binding
      }
  | Ordinary of
      { body : string
      ; basis : Keeper_memory_os_types.basis
      ; supersedes : string option
      }

type memory_retract_error_kind =
  | Memory_id_invalid
  | Reason_empty
  | Fact_not_found
  | Retract_unwritable of Keeper_memory_writer_answer.unwritable
  | Retract_persistence_failed

type memory_retraction =
  { memory_id : string
  ; reason : string
  }

val memory_write_error_kind_to_string : memory_write_error_kind -> string

val class_of_memory_write_error_kind : memory_write_error_kind -> Tool_result.tool_failure_class
val memory_write_failure_effect : memory_write_error_kind -> Tool_result.failure_effect_disposition * string

(** [rejected_field] and [expected] for a refusal this kind can answer: which
    field to change and what it takes. Empty for the kinds whose payload
    already carries its own coordinates. Derived from the kind, so no failure
    site states it. *)
val memory_write_rejection_fields : memory_write_error_kind -> (string * Yojson.Safe.t) list

val validate_memory_write_args : Yojson.Safe.t -> (memory_write, memory_write_error_kind) result
val memory_write_basis_receipt : Keeper_memory_os_types.basis -> Yojson.Safe.t
val memory_retract_error_kind_to_string : memory_retract_error_kind -> string
val class_of_memory_retract_error_kind : memory_retract_error_kind -> Tool_result.tool_failure_class
val memory_retract_failure_effect : memory_retract_error_kind -> Tool_result.failure_effect_disposition * string
val validate_memory_retract_args : Yojson.Safe.t -> (memory_retraction, memory_retract_error_kind) result
