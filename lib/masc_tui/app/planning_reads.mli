(** Reads the planning snapshot and the Tasks behind it, keeping the bodies the server says are unchanged. *)

open Masc_tui_core
open Masc_tui_store

val fetch_planning_with_tasks :
  observed_at:Clock.Mono.t ->
  fetch_planning:
    (unit ->
    (Masc_tui_protocol.Wire_planning.planning_snapshot, Msg.http_error) result) ->
  fetch_tasks:
    (unit ->
    (Masc_tui_protocol.Wire_tasks.task list, Msg.http_error) result) ->
  (Masc_tui_protocol.Wire_planning.planning_snapshot, Msg.planning_failure) result
(** Enrich the planning snapshot from Execution when it has no task rows.
    The error identifies the source that failed. *)

val fetch_planning_graphql : observed_at:Masc_tui_core.Clock.Mono.t -> timeout_sec:float -> Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> path:String.t -> (Masc_tui_protocol.Wire_planning.planning_snapshot, Masc_tui_store.Msg.http_error) result

val fetch_planning_tasks : timeout_sec:float -> Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> (Masc_tui_protocol.Wire_tasks.task list, Masc_tui_store.Msg.http_error) result
