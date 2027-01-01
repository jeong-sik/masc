(** Sends what the operator decided about a verification, a Goal, or a Keeper. *)

open Masc_tui_core
open Masc_tui_protocol

val verification_workspace_changed : Say.t

val same_verification_workspace :
  Nav.verification_target -> base_path:string -> masc_root:string -> bool

val check_verification_verdict_precondition :
  Model.t -> Wire_verification.verification_request -> (Wire_common.expected_workspace, Say.t) result

val approve_verification_request :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_verification.verification_request ->
  Model.t * Cmd.t list

val reject_verification_request :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_verification.verification_request ->
  Model.t * Cmd.t list

val request_goal_transition :
  now:Clock.Mono.t -> Model.t -> level:Model.toast_level -> toast:Say.t ->
  Wire_goals.goal -> Wire_goals.goal_action -> Model.t * Cmd.t list

val goal_measure_target : Model.t -> (Nav.goal_measure_target, Say.t) result

val request_goal_complete_guarded :
  now:Clock.Mono.t -> Model.t -> Wire_goals.goal -> Model.t * Cmd.t list

val post_keeper_operator_note :
  keeper:string -> text:string -> modal_submission_id:int option ->
  Model.t -> Model.t * Cmd.t list
