(* Keeper_turn_helpers — string matching, event reporting, trajectory/receipt
   helpers, FSM guard post-actions, and local discovery readiness.

   Public sub-module included by [Keeper_unified_turn]. *)

open Keeper_meta_contract

val report_keeper_cycle_side_effect_issue :
  config:Workspace.config ->
  keeper_name:string ->
  side_effect:string ->
  ?severity:[< `Warn | `Error > `Warn ] ->
  string -> unit
(** Log and record a side-effect failure for a keeper cycle. *)

val with_trajectory :
  config:Workspace.config ->
  meta:keeper_meta ->
  (Trajectory.accumulator -> Keeper_agent_result.turn_settlement) ->
  Keeper_agent_result.turn_settlement
(** Runs one turn with the record of its tool calls, in the Keeper's current
    trace and for its current Task, and seals that record with how the run
    ended. An exception seals it too, and goes on unchanged. {!Trajectory} holds
    a record and every call in it until it is sealed. A record whose summary
    cannot be written stays held, and the failure is reported. *)

val pre_dispatch_tool_surface : Keeper_execution_receipt.tool_surface
(** Default tool surface for pre-dispatch receipts (no tools dispatched). *)

val record_pre_dispatch_terminal_observation :
  config:Workspace.config ->
  meta:keeper_meta ->
  runtime_id:string ->
  outcome:[ `Cancelled | `Error | `Skipped ] ->
  terminal_reason:Keeper_terminal_reason.t ->
  trajectory_outcome:Trajectory.trajectory_outcome ->
  keeper_turn_id:int ->
  ?error_kind:Keeper_execution_receipt.error_kind ->
  ?error_message:string ->
  unit -> unit
(** Record a terminal observation (receipt + activity graph event) for a
    pre-dispatch failure or early exit. *)
