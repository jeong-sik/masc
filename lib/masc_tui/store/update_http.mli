(** HTTP reply reducer, Channel 3 HTTP incident isolation, and loop-free
    [409 workspace_mismatch] recovery. *)

open Masc_tui_core

include module type of Update_incident
include module type of Update_session

val apply_http_reply :
  now:Clock.Mono.t -> Model.t -> Msg.http_reply -> Model.t * Cmd.t list
