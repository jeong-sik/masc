(** Reads the Goals and then the Tasks behind them, keeping the bodies the server says are unchanged. *)

open Masc_tui_core
open Masc_tui_store
open Masc_tui_protocol

val fetch_planning_with_tasks :
  fetch_goals:(unit -> (Wire_goals.goal list, Msg.http_error) result) ->
  fetch_tasks:(unit -> (Wire_tasks.tasks_read, Msg.http_error) result) ->
  (Wire_planning.planning_snapshot, Msg.planning_failure) result
(** The Tasks call goes out only after the Goals came back. The error
    identifies the read that failed. *)

val fetch_planning_graphql :
  timeout_sec:float ->
  Executor_state.t ->
  epoch:Epoch.t ->
  path:string ->
  (Wire_goals.goal list, Msg.http_error) result

val fetch_planning_tasks :
  timeout_sec:float ->
  Executor_state.t ->
  epoch:Epoch.t ->
  (Wire_tasks.tasks_read, Msg.http_error) result
