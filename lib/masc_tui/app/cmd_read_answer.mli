(** What each read asks for and the message its answer becomes. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

val artifact :
  ('a Wire_artifacts.artifact_read, Msg.http_error) result -> ('a, Msg.http_error) result
(** GraphQL answers with a value when the artifact store is out; REST answers
    503. Both are the 503 here, so both follow one retry policy. *)

val answer :
  Executor_state.t ->
  epoch:Epoch.t ->
  path:string ->
  requested_at:Clock.Mono.t ->
  show:(Msg.t -> unit) ->
  show_meta:(Msg.t -> unit) ->
  Cmd.get_request ->
  Msg.t
(** Sends the request and waits for its answer. [path] is
    {!Cmd.get_request_path} of the request.

    A read that has something for the screen before its answer is complete gives
    it to [show]; the answer then takes its place. What came beside a page goes
    to [show_meta], and the answer does not replace it. *)
