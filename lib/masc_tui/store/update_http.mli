(** Applies the reply of an HTTP request to the model.

    Each reply goes to the module of its area ([Update_http_account],
    [Update_http_fleet], ...), in the function named after it. *)
open Masc_tui_core

val apply_http_reply :
  now:Clock.Mono.t -> Model.t -> Msg.http_reply -> Model.t * Cmd.t list
