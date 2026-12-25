(** Runs the commands whose answer is a stream: a Keeper chat turn, GitHub sign-in, and setup sign-in. *)

open Masc_tui_net
open Masc_tui_store

val chat_stream_header_timeout_sec : float
(** Streaming HTTP response header timeout ([45.0]s) for keeper chat & [/btw]
    submissions. *)

val chat_reattach_delay :
  acceptance:Keeper_chat_operation.State_name.t option ->
  terminal_seen:bool ->
  reattaches:int ->
  (unit, Msg.http_error) result ->
  float option
(** Seconds to wait before posting the same accepted chat request again from
    its last journal position. Acceptance records operation state; a terminal
    frame ends the stream. A clean EOF or retryable error after acceptance
    may reattach until the existing transport retries are exhausted. *)

val chat_reattach_same_instance :
  submitted_to:Http_client.workspace_guard -> Http_client.workspace_guard -> bool
(** [true] only when both guards name the same server instance: the one that
    accepted the request still answers. A missing instance on either side is
    [false]. *)

val run_chat_stream_result :
  (unit -> (unit, Msg.http_error) result) -> (unit, Msg.http_error) result
(** Run a chat stream body so unexpected exceptions (other than Eio
    cancellation and {!Io_domain.Closed}) become [Error (Msg.Transport _)] and
    are emitted as [Msg.Chat_stream_done] instead of leaking into [fork_safe]'s
    [Reply_action_ack] and leaving the stream buffer open. *)

val run_setup_login_stream :
  ?on_output:
    (text:string ->
    auth_url:Masc_tui_core.External_url.t option ->
    device_code:string option ->
    unit) ->
  ?on_input_ready:(login_id:string option -> unit) ->
  on_interrupted:(login_id:string -> Msg.http_error -> unit) ->
  publish:
    ((Masc_tui_protocol.Wire_setup_login.setup_login_receipt, Msg.http_error) result ->
    unit) ->
  stream:(on_chunk:(string -> unit) -> (unit, Msg.http_error) result) ->
  unit -> unit
(** Run a setup-login SSE stream, delivering each receipt at most once and
    closing the input for the observed login ID on error or EOF before a
    terminal receipt. A stream interruption leaves the server outcome unknown. *)

val run_github_login_stream :
  publish_chunk:(string -> unit) ->
  publish_done:
    (observation:
       Masc_tui_protocol.Wire_keeper_oauth.github_identity_observation option ->
    error:string option ->
    unit) ->
  stream:(on_chunk:(string -> unit) -> (unit, Msg.http_error) result) ->
  unit
(** Run a GitHub device-login SSE stream through {!run_chat_stream_result} so
    unexpected non-cancel exceptions in [stream] or [on_chunk] become
    [error = Some _] and always invoke [publish_done], while
    [Eio.Cancel.Cancelled] and {!Io_domain.Closed} propagate unchanged. *)

val hang_up_models : Executor_state.t -> unit
(** Ends the stream the Models screen follows, when there is one. *)

val execute_post_stream : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_store.Cmd.stream_post_request -> unit
