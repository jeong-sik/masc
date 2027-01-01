(** Settles a generic HTTP action acknowledgement against the submitting form
    and refreshes the view requested by its [Msg.ack_effect]. *)
open Masc_tui_core

val apply :
  now:Clock.Mono.t ->
  label:Say.t ->
  ack_scope:Msg.ack_effect ->
  for_modal:Nav.inline_action_kind option ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val repo_add :
  now:Clock.Mono.t -> modal_submission_id:int ->
  (string, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val schedule_create :
  now:Clock.Mono.t -> schedule_id:string -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_schedules.schedule_outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val publication_notice :
  Say.t -> Masc_tui_protocol.Wire_board_mutation.publication -> Model.toast_level * Say.t

val board_create :
  now:Clock.Mono.t -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board_mutation.post_outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
(** Only the form that issued this POST can close or display its retry error. *)

val binding_change :
  now:Clock.Mono.t -> modal_submission_id:int option ->
  (Masc_tui_protocol.Wire_connectors.binding_observation, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val task_create :
  now:Clock.Mono.t -> modal_submission_id:int ->
  (string Masc_tui_protocol.Wire_mcp_write.outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val task_transition :
  now:Clock.Mono.t -> modal_submission_id:int -> task_id:string ->
  (Masc_tui_protocol.Wire_task_write.transition Masc_tui_protocol.Wire_mcp_write.outcome,
   Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val goal_upsert :
  now:Clock.Mono.t -> modal_submission_id:int -> id:string option ->
  (Masc_tui_protocol.Wire_goal_save.receipt Masc_tui_protocol.Wire_mcp_write.outcome,
   Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val harness_correction_read :
  now:Clock.Mono.t -> notes_hash:string -> submission_id:int ->
  (Masc_tui_protocol.Wire_verification.correction_history, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val harness_overrule :
  now:Clock.Mono.t -> notes_hash:string ->
  verdict:Masc_tui_protocol.Wire_verification.harness_verdict_decision ->
  modal_submission_id:int ->
  (Masc_tui_protocol.Wire_verification.harness_correction, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val goal_transition :
  now:Clock.Mono.t -> goal_id:string -> modal_submission_id:int option ->
  (Masc_tui_protocol.Wire_goal_transition.receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val goal_measure :
  now:Clock.Mono.t -> modal_submission_id:int -> target:Nav.goal_measure_target ->
  (unit Masc_tui_protocol.Wire_mcp_write.outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val keeper_group_create :
  now:Clock.Mono.t ->
  modal_submission_id:int ->
  group_id:string ->
  (Masc_tui_protocol.Wire_keeper_group.outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
