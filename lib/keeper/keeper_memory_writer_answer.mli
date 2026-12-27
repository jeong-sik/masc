(** What a Keeper's Memory writer answered, read once for every caller: the
    Memory tools and the operator's routes. *)

(** Why Memory could not acknowledge the write. A failed journal
    confirmation stops the writer. Recovery determines whether the
    write reached the journal. *)
type unwritable =
  | Recovery_required of Librarian_store.recovery
  (** The writer took this call. Check its commit evidence before retrying. *)
  | Store_stopped of Librarian_store.stop
  (** The Keeper's store is stopped. An operator resumes or adopts it. *)
  | Keeper_not_registered
  | No_writer_in_process
  (** This process started no Memory writers for the workspace. The server
      of the workspace has them. *)
  | Refused_past_validation of Librarian_direct.refusal
  (** The writer refused what the caller's validation lets through: a
      turn without a trace, or a derivation it does not accept. *)
  | Not_a_snapshot of Librarian_envelope.refusal
  | Answer_of_another_write
  (** The writer answered a claim as it answers a retraction, or a
      retraction as it answers a claim. *)

(** Which of the reasons it was, as a token for a receipt. *)
val unwritable_to_string : unwritable -> string

val class_of_unwritable : unwritable -> Tool_result.tool_failure_class

(** What the write left behind, and that in words. [nothing_written] is the
    sentence for a write that did not happen. *)
val effect_of_unwritable
  :  nothing_written:string
  -> unwritable
  -> Tool_result.failure_effect_disposition * string

(** Shared write and retract evidence. A confirmed pending snapshot
    names the durable sequence and target revision. *)
val recovery_fields : Librarian_store.recovery -> (string * Yojson.Safe.t) list

(** The answer to a write that states a claim, new or in place of another. *)
type stated =
  | Committed of Librarian_log.commit
  | Already_held
  (** The claim is current with another category or basis. Nothing was
      written. *)
  | Already_done
  (** The claim is current and the fact it replaces is not. Nothing was
      written. *)
  | Refused of Librarian_direct.refusal

val stated : Librarian_machine.write_answer -> (stated, unwritable) result

(** The answer to a retraction. *)
type retracted =
  | Retracted of Librarian_log.commit
  | Not_current

val retracted : Librarian_machine.write_answer -> (retracted, unwritable) result
