(** Server_routes_http_routes_keeper_gate — HTTP routes for the Keeper Gate dashboard surface. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

type lane =
  | Workspace_calls
  | External_services

type gate_mode_recovery =
  | Recovery_completed of Keeper_gate.operator_recovery_report
  | Recovery_failed of string
  | Recovery_not_requested

type mode_refusal =
  | Auto_judge_unavailable of string
  | Mode_not_saved of string
  | Another_mode_in_force

val save_mode :
  ?expected:Keeper_gate_mode.t ->
  config:Workspace.config ->
  actor:string ->
  lane ->
  Keeper_gate_mode.t ->
  (Keeper_gate_mode.change * gate_mode_recovery, mode_refusal) result
(** What the approval screen's save does: the Auto Judge has to be available
    for its mode, open dashboards hear of the change, and calls that waited for
    the judge are started again. With [expected], a lane in any other mode is
    [Another_mode_in_force] and stays as it is. *)

module For_testing : sig
  type gate_mode_recovery =
    | Recovery_completed of Keeper_gate.operator_recovery_report
    | Recovery_failed of string
    | Recovery_not_requested

  val gate_mode_change_json :
    Keeper_gate_mode.change -> gate_mode_recovery -> Yojson.Safe.t
end
