type unwritable =
  | Recovery_required of Librarian_store.recovery
  | Store_stopped of Librarian_store.stop
  | Keeper_not_registered
  | No_writer_in_process
  | Refused_past_validation of Librarian_direct.refusal
  | Not_a_snapshot of Librarian_envelope.refusal
  | Answer_of_another_write

(* A stopped store is named by why it stopped; the digests of a diverged one
   are the operator's to read, on the Memory screen. *)
let unwritable_to_string = function
  | Recovery_required (Append_unconfirmed _) -> "append_unconfirmed"
  | Recovery_required (Snapshot_pending _) -> "snapshot_pending"
  | Store_stopped (Log_diverged _) -> "store_stopped_log_diverged"
  | Store_stopped Memory_unreadable -> "store_stopped_memory_unreadable"
  | Store_stopped Log_unreadable -> "store_stopped_log_unreadable"
  | Store_stopped Store_unwritable -> "store_stopped_store_unwritable"
  | Store_stopped (Raised _) -> "store_stopped_raised"
  | Keeper_not_registered -> "keeper_not_registered"
  | No_writer_in_process -> "no_writer_in_process"
  | Refused_past_validation refusal -> "refused_" ^ Librarian_direct.refusal_kind refusal
  | Not_a_snapshot Revision_exhausted -> "not_a_snapshot_revision_exhausted"
  | Not_a_snapshot (Revision_not_next _) -> "not_a_snapshot_revision_not_next"
  | Not_a_snapshot (Facts_inconsistent _) -> "not_a_snapshot_facts_inconsistent"
  | Not_a_snapshot (Not_encodable _) -> "not_a_snapshot_not_encodable"
  | Answer_of_another_write -> "answer_of_another_write"
;;

(* The class says where a call failed. The effect says apart from it whether
   the change was durably committed. *)
let class_of_unwritable = function
  | Recovery_required _ | Store_stopped _ | Keeper_not_registered | No_writer_in_process ->
    Tool_result.Dependency_unavailable
  | Refused_past_validation _ | Not_a_snapshot _ | Answer_of_another_write ->
    Tool_result.Runtime_failure
;;

let effect_of_recovery evidence =
  match Librarian_registry_laws.recovered_line evidence with
  | None ->
    ( Tool_result.Effect_outcome_unknown
    , "The writer could not confirm the commit. Recover the store and check the \
       journal and current fact before deciding whether to retry." )
  | Some _ ->
    ( Tool_result.Proven_post_effect
    , "The journal committed this change. The current snapshot may be behind. \
       Recover the store before reading it and do not repeat this change." )
;;

(* A stopped dependency may have taken the call that caused it to stop. *)
let effect_of_unwritable ~nothing_written = function
  | Recovery_required evidence -> effect_of_recovery evidence
  | Store_stopped _ | Keeper_not_registered | No_writer_in_process
  | Refused_past_validation _ | Not_a_snapshot _ ->
    Tool_result.Proven_pre_effect, nothing_written
  | Answer_of_another_write ->
    ( Tool_result.Effect_outcome_unknown
    , "The reply did not match the request. Check the journal before retrying." )
;;

let recovery_fields (evidence : Librarian_store.recovery) =
  match Librarian_registry_laws.recovered_line evidence with
  | None -> []
  | Some line -> [ "commit_seq", `Int line.seq; "revision", `Int line.revision ]
;;

let unavailable : Librarian_machine.unavailable -> unwritable = function
  | Store_stopped stop -> Store_stopped stop
  | Writers_closed -> No_writer_in_process
  | Keeper_retired -> Keeper_not_registered
;;

type stated =
  | Committed of Librarian_log.commit
  | Already_held
  | Already_done
  | Refused of Librarian_direct.refusal

let stated (answer : Librarian_machine.write_answer) : (stated, unwritable) result =
  match answer with
  | Written commit -> Ok (Committed commit)
  | Already_held -> Ok Already_held
  | Already_done -> Ok Already_done
  | Refused refusal -> Ok (Refused refusal)
  | Already_absent -> Error Answer_of_another_write
  | Recovery_required evidence -> Error (Recovery_required evidence)
  | Not_a_snapshot refusal -> Error (Not_a_snapshot refusal)
  | Unavailable reason -> Error (unavailable reason)
;;

type retracted =
  | Retracted of Librarian_log.commit
  | Not_current

let retracted (answer : Librarian_machine.write_answer) : (retracted, unwritable) result =
  match answer with
  | Written commit -> Ok (Retracted commit)
  | Already_absent -> Ok Not_current
  | Already_held | Already_done -> Error Answer_of_another_write
  | Refused refusal -> Error (Refused_past_validation refusal)
  | Recovery_required evidence -> Error (Recovery_required evidence)
  | Not_a_snapshot refusal -> Error (Not_a_snapshot refusal)
  | Unavailable reason -> Error (unavailable reason)
;;
