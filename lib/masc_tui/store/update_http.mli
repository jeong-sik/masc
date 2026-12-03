(** HTTP reply reducer, Channel 3 HTTP incident isolation, and loop-free
    [409 workspace_mismatch] recovery. *)

open Masc_tui_core

include module type of Update_incident
include module type of Update_session

val retry_server_starting : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** One second after the identity check was refused because the server is
    starting, ask the server's health again while the session still waits on
    it. The answer decides the next step: a session, or another refusal that
    schedules the next look. Does nothing in any other state. *)

val apply_http_reply :
  now:Clock.Mono.t -> Model.t -> Msg.http_reply -> Model.t * Cmd.t list
