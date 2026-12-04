(** Settle Board writes and refresh the feed or thread affected by each reply. *)
open Masc_tui_core

val comment :
  now:Clock.Mono.t -> post_id:string -> modal_submission_id:int ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val vote :
  now:Clock.Mono.t -> post_id:string -> (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val delete_post :
  now:Clock.Mono.t -> post_id:string -> modal_submission_id:int ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
