(** Edit responses can outlive the form that issued them. A successful
    write refreshes its catalog even when its form is gone. Only that
    submission may close the form or change its error. *)

open Masc_tui_core
open Masc_tui_protocol

val prompt :
  now:Clock.Mono.t ->
  modal_submission_id:int option ->
  write:Wire_prompts.write ->
  (Wire_prompts.write_outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
(** A save over a prompt that has changed keeps its form open. The next save
    from that form is over the prompt as the server answered with it. *)

val skill :
  now:Clock.Mono.t ->
  modal_submission_id:int ->
  action:[ `Create | `Save | `Delete ] ->
  reference:string ->
  (Wire_skills.skill_editor_outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
