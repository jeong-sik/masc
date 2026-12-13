(** Pure memory mutation argument validation and typed failure evidence. *)

type fact_store =
  | Ordinary_current
  | Source_bound_current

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

(** Why Memory could not acknowledge the write. A failed journal
    confirmation stops the writer. Recovery determines whether the
    write reached the journal. *)
type memory_unwritable =
  | Recovery_required of Librarian_store.recovery
  (** The writer took this call. Check its commit evidence before retrying. *)
  | Store_stopped of Librarian_store.stop
  (** The Keeper's store is stopped. An operator resumes or adopts it. *)
  | Keeper_not_registered
  | No_writer_in_process
  (** This process started no Memory writers for the workspace. The server
      of the workspace has them. *)
  | Refused_past_validation of Librarian_direct.refusal
  (** The writer refused what this tool's validation lets through: a
      turn without a trace, or a derivation it does not accept. *)
  | Not_a_snapshot of Librarian_envelope.refusal
  | Answer_of_another_write
  (** The writer answered a claim as it answers a retraction, or a
      retraction as it answers a claim. *)

(** Pure validation result for a [keeper_memory_write] call. Splitting
    this from the persistence step lets tests pin the error_kind
    taxonomy without constructing a [Workspace.config]. *)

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
  | Board_comment_without_post
  | Board_ref_with_derivation_unsupported
  | Board_ref_with_source_path_unsupported
  | Unsupported_derivation
  | Supersedes_invalid
  | Supersedes_with_source_path_unsupported
  | Supersedes_self
  | Supersedes_not_current
  | Supersedes_premise_of_successor
  | Memory_unwritable of memory_unwritable
  | Ordinary_persistence_failed
  | Source_persistence_failed of Keeper_memory_budget_laws.Replacement.evidence
  | Commit_receipt_inconsistent
  | No_memory_write_error

type file_binding = { path : string; expected_sha256 : Keeper_memory_file.digest option }

type memory_write_validation =
  | Memory_write_ok of
      { body : string
      ; source : file_binding option
      ; basis : Keeper_memory_os_types.basis
      ; supersedes : string option
      }
  | Memory_write_invalid of
      { error_kind : memory_write_error_kind
      ; extras : (string * Yojson.Safe.t) list
      }

type memory_retract_error_kind =
  | Memory_id_invalid
  | Reason_empty
  | Fact_not_found
  | Retract_unwritable of memory_unwritable
  | Retract_persistence_failed
  | No_memory_retract_error

type memory_retract_validation =
  | Memory_retract_ok of
      { memory_id : string
      ; reason : string
      }
  | Memory_retract_invalid of memory_retract_error_kind

val memory_write_error_kind_to_string : memory_write_error_kind -> string

(** Which of the reasons it was, as a token for a receipt. *)
val memory_unwritable_to_string : memory_unwritable -> string

(** Shared write and retract evidence. A confirmed pending snapshot
    names the durable sequence and target revision. *)
val recovery_fields : Librarian_store.recovery -> (string * Yojson.Safe.t) list

val class_of_memory_write_error_kind : memory_write_error_kind -> Tool_result.tool_failure_class
val memory_write_failure_effect : memory_write_error_kind -> Tool_result.failure_effect_disposition * string
val memory_write_rejection_fields : memory_write_error_kind -> (string * Yojson.Safe.t) list
val memory_write_error_effect_disposition : memory_write_error_kind -> Tool_result.failure_effect_disposition
val validate_memory_write_args : Yojson.Safe.t -> memory_write_validation
val memory_write_basis_receipt : Keeper_memory_os_types.basis -> Yojson.Safe.t
val memory_retract_error_kind_to_string : memory_retract_error_kind -> string
val class_of_memory_retract_error_kind : memory_retract_error_kind -> Tool_result.tool_failure_class
val memory_retract_failure_effect : memory_retract_error_kind -> Tool_result.failure_effect_disposition * string
val validate_memory_retract_args : Yojson.Safe.t -> memory_retract_validation
