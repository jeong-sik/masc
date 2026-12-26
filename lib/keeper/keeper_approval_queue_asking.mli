(** The questions that a Keeper's turn asks the Gate queue.

    One process holds the queue. In that process a question is answered here;
    in a Keeper's own process it is asked of the server. The functions have the
    meaning they have in the [Keeper_approval_queue_*] module that answers.
    [Keeper_approval_queue] includes this module. *)

open Keeper_approval_queue_rules_types
open Keeper_approval_queue_result
open Keeper_approval_queue_grant
open Keeper_approval_queue_query

type ask = Keeper_approval_queue_wire.question -> (Yojson.Safe.t, string) result
(** [Error] says that no answer came. *)

val hold_elsewhere : base_path:string -> ask -> unit
(** This process holds no queue: its questions go to [ask], and everything else
    in [Keeper_approval_queue] finds the store unavailable. *)

val in_queue :
  base_path:string ->
  keeper_name:string ->
  start_judge:
    (base_path:string ->
     keeper_name:string ->
     tool_name:string ->
     approval_id:string ->
     Keeper_gate_types.deferred_reason ->
     (Keeper_gate_types.deferred_reason, storage_error) result) ->
  Keeper_approval_queue_wire.question ->
  Yojson.Safe.t
(** Answer a question of this Keeper where the queue is. *)

val start_judge :
  base_path:string ->
  keeper_name:string ->
  tool_name:string ->
  approval_id:string ->
  Keeper_gate_types.deferred_reason ->
  here:(unit -> (Keeper_gate_types.deferred_reason, storage_error) result) ->
  (Keeper_gate_types.deferred_reason, storage_error) result
(** What a submitted request waits for once its judge was started. The judge
    works in the process that holds the queue. *)

val open_request :
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  base_path:string ->
  origin:Keeper_approval_origin.t ->
  ?task_id:string ->
  ?goal_id:string ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  unit ->
  (pending_submission option, storage_error) result

val submit_pending :
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  base_path:string ->
  ?turn_id:int ->
  origin:Keeper_approval_origin.t ->
  ?request_context:Yojson.Safe.t ->
  ?observation:Keeper_approval_queue_rules_types.observed_refusal ->
  ?cable_handover:Keeper_approval_queue_rules_types.cable_handover ->
  ?task_id:string ->
  ?goal_id:string ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  unit ->
  (pending_submission, storage_error) result

val person_refusal :
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  base_path:string ->
  string option

val approved_resolution_request :
  base_path:string ->
  id:string ->
  (approved_resolution_request option, grant_error) result

val approved_resolution_delivery :
  base_path:string ->
  id:string ->
  (approved_resolution_delivery, grant_error) result

val consume_approved_resolution :
  base_path:string ->
  id:string ->
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  (grant_consumption, grant_error) result

val record_consumed_resolution_replay :
  base_path:string ->
  id:string ->
  outcome:resolution_replay_outcome ->
  (replay_recording, grant_error) result

val consumed_resolution_origin :
  base_path:string -> id:string -> keeper_name:string -> tool_name:string -> input:Yojson.Safe.t ->
  (Keeper_continuation_channel.t * string option) option

val asked_in : base_path:string -> id:string -> Ids.Turn_ref.t option

val approved_review :
  base_path:string -> id:string -> keeper_name:string ->
  channel:Keeper_continuation_channel.t -> (review option, grant_error) result

val review_wait_id : review -> (string option, grant_error) result

val consume_review : review -> (grant_consumption, grant_error) result

val observe_waiting_request : base_path:string -> id:string ->
  (waiting_observation option, storage_error) result

val get_pending_entry_for_workspace :
  base_path:string
  -> id:string
  -> (pending_approval option, storage_error) result

val pending_entries_of_keeper :
  base_path:string -> keeper_name:string -> Keeper_approval_queue_wire.entries_of_keeper

val pending_count_for_keeper_in_workspace :
  base_path:string -> keeper_name:string -> (int, storage_error) result

val ensure_resolution_chat_projection :
  base_path:string ->
  keeper_name:string ->
  approval_id:string ->
  tool_name:string option ->
  decision:decision ->
  (unit, string) result

val ensure_replay_chat_projection :
  base_path:string ->
  keeper_name:string ->
  approval_id:string ->
  tool_name:string option ->
  outcome:resolution_replay_outcome ->
  (unit, string) result

val ensure_settled_continuation_chat_projection :
  base_path:string ->
  keeper_name:string ->
  keep_unused:bool ->
  resolution:Keeper_event_queue.hitl_resolution ->
  (continuation_projection_result, string) result

val ensure_failed_continuation_chat_projection :
  base_path:string ->
  keeper_name:string ->
  keep_unused:bool ->
  resolution:Keeper_event_queue.hitl_resolution ->
  route:Keeper_runtime_failure_route.route ->
  (continuation_projection_result, string) result

val settle_called_off :
  base_path:string ->
  keeper_name:string ->
  resolution:Keeper_event_queue.hitl_resolution ->
  (unit, string) result

val approval_is_spent :
  base_path:string -> Keeper_event_queue.hitl_resolution -> (bool, grant_error) result
