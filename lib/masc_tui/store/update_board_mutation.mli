(** Settle Board writes and refresh the feed or thread affected by each reply. *)
open Masc_tui_core

val recipients :
  now:Clock.Mono.t ->
  modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board.Direct.preview, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val direct :
  now:Clock.Mono.t -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board.Direct.receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val recheck_post :
  now:Clock.Mono.t -> post_id:string ->
  Model.t * Cmd.t list -> Model.t * Cmd.t list
(** After a local refusal, ask for the same post if it is still shown
    and there is no current read or non-retryable failure. *)

val author :
  now:Clock.Mono.t -> post_id:string -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board.author_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val comment :
  now:Clock.Mono.t -> post_id:string -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board_mutation.publication, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val vote :
  now:Clock.Mono.t -> post_id:string -> (Masc_tui_protocol.Wire_board_mutation.vote, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val delete_post :
  now:Clock.Mono.t -> post_id:string -> modal_submission_id:int ->
  (Masc_tui_protocol.Wire_board_mutation.deletion, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
