(** The grants of approved resolutions in [Keeper_approval_queue].

    [approved_delivery_unlocked] finds the approved delivery of an approval
    id. It returns an error when the store of the workspace is unavailable,
    when the id belongs to another workspace
    ([grant_workspace_mismatch]), when the delivery rejected the request, when
    the entry is still pending, and when no entry has the id.
    [approved_resolution_request] returns the keeper, tool and input of an
    unconsumed grant and [None] for a consumed one, and
    [approved_resolution_delivery] returns them for both, with how far the
    approved call got. Both read under the store lock.
    [record_consumed_resolution_replay] writes the replay outcome of a
    consumed grant to the replay results file and to the delivery that holds
    the grant. It reports an outcome equal to the stored one
    ([resolution_replay_outcome_equal]) as already recorded and a different
    one as a conflict.
    [consume_approved_resolution] consumes the grant when the keeper, the tool
    and the input hash match the approved entry. It writes the snapshot under
    the lock and records the grant-consumed audit event after releasing it.
    [close_approved_resolution] spends the grant the same way for a turn that
    ended without the call, and records it as closed unused.
    [Keeper_approval_queue] includes this module. *)
open Keeper_approval_queue_result

type 'person answer = 'person Scoped_review_laws.answer =
  | Answered_by_person of 'person
  | Answered_by_judge

type review_answer = string answer

(** Who answered a scoped review ({!Keeper_gate_types.scoped_review}).
    [None] when the operation is not one, or when this source may not answer
    it: the Auto Judge answers only {!Keeper_gate_types.Judge_first}, and an
    Always Allowed rule or a remembered decision answers neither. *)
val review_answer :
  operation:string ->
  source:Keeper_approval_queue_rules_types.decision_source ->
  created_by:string option -> remember_rule:bool -> review_answer option

type review = private
  { reviewed_entry : Keeper_approval_queue_rules_types.pending_approval
  ; answer : review_answer
  ; reviewed_sequence : int
  }

(** The exact review to check outside the queue lock. The ordinary cycle
    grant path cannot spend this operation. *)
val review_read_elsewhere :
  Keeper_approval_queue_rules_types.pending_approval -> review_answer -> sequence:int -> review
(** The review that another process read from its queue. It spends nothing by
    itself: {!consume_review} compares it with the stored one again. *)

val approved_review :
  base_path:string -> id:string -> keeper_name:string ->
  channel:Keeper_continuation_channel.t -> (review option, grant_error) result

val review_wait_id : review -> (string option, grant_error) result
(** Recheck a folded submission after its caller yielded. Return the original
    approval while unspent, or the exact pending replacement if another
    caller has already retired the approval. No wait remains after execution. *)

val consume_review : review -> (grant_consumption, grant_error) result

(** End the exact review when its recipient turn has settled, whether
    or not the model used it. One it did not use is recorded as closed
    unused. This cannot authorize a call. Retrying after
    the receipt failed is idempotent. *)
val close_review :
  base_path:string -> id:string -> keeper_name:string ->
  channel:Keeper_continuation_channel.t -> (grant_consumption, grant_error) result

val approved_resolution_request :
  base_path:string ->
  id:string ->
  (approved_resolution_request option, grant_error) result

val consumed_resolution_origin :
  base_path:string -> id:string -> keeper_name:string -> tool_name:string -> input:Yojson.Safe.t ->
  (Keeper_continuation_channel.t * string option) option

val asked_in : base_path:string -> id:string -> Ids.Turn_ref.t option
(** The turn whose call asked for this approval, approved, rejected or still
    pending. [None] when the store holds no such approval of this workspace,
    or its request names no turn. *)

val decided_by :
  base_path:string -> id:string -> Keeper_approval_lifecycle.decision_source option
(** Who decided this approval, approved or rejected. [None] while it is pending
    and when the store holds no such approval of this workspace. *)

val approved_resolution_delivery :
  base_path:string ->
  id:string ->
  (approved_resolution_delivery, grant_error) result

val record_consumed_resolution_replay :
  base_path:string ->
  id:string ->
  outcome:resolution_replay_outcome ->
  (replay_recording, grant_error) result

val consume_approved_resolution :
  base_path:string ->
  id:string ->
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  (grant_consumption, grant_error) result

val close_approved_resolution :
  base_path:string ->
  id:string ->
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  (grant_consumption, grant_error) result
