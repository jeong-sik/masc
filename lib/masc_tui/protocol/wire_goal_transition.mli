(** The goal, action and intended result captured when the operator submits. *)
type expectation =
  | Phase of Wire_goals.goal_phase
  | Verification of { revision : string; previous : string option }

type request = private {
  goal_id : string;
  action : Wire_goals.goal_action;
  note : string option;
  expectation : expectation;
  expected_workspace : Wire_common.expected_workspace;
}

val for_goal :
  goal:Wire_goals.goal -> action:Wire_goals.goal_action ->
  expected_workspace:Wire_common.expected_workspace ->
  (request, Masc_tui_core.Say.t) result
(** Work out the destination, including a suspended Goal's precise restore
    phase. Dropping a Goal always requires [drop] and an explicit reason. *)

val drop :
  goal_id:string -> note:string -> expected_workspace:Wire_common.expected_workspace ->
  (request, string) result

val encode : request -> Yojson.Safe.t

type change =
  | Phase_changed of Wire_goals.goal_phase
  | Already_in_phase of Wire_goals.goal_phase
  | Verification_requested of string

type delivery = Delivered | Deferred
type receipt = { change : change; delivery : delivery }

val decode : request -> Yojson.Safe.t -> (receipt, string) result
(** A request for proof is still pending. A repeated drop cannot claim to
    have changed the previous operator's reason. *)
