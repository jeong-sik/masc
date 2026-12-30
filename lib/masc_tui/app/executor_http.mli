(** Sends one HTTP request and decodes its answer, on a worker when the body is large. *)

open Masc_tui_net
open Masc_tui_store

val msg_error_of_http : Http_client.http_error -> Msg.http_error

val is_graphql_path : string -> bool
(** [true] iff [path] targets the GraphQL endpoint ([/graphql] or
    [/graphql?...]). *)

val decode_raw_json_body :
  ?is_graphql:bool ->
  decode:(Yojson.Safe.t -> ('a, string) result) ->
  string ->
  ('a, Msg.http_error) result
(** Parse [raw_body] and decode it. When [is_graphql] is [true] and the JSON
    body carries an [errors] entry with [extensions.code = "FORBIDDEN"],
    return [Error (Msg.Http_error { status = 403; body = <message>; api_error = None })]
    before running [decode], discarding any partial [data]. *)

val worker_decode_threshold_bytes : int

val run_cpu_if_large : Executor_state.t -> name:string -> bytes:int -> (unit -> 'a) -> 'a

val decode_raw_json : ?is_graphql:bool -> Executor_state.t -> decode:(Yojson.Safe.t -> ('a, string) result) -> string -> ('a, Masc_tui_store.Msg.http_error) result

val fetch_and_decode_get_with_endpoint : timeout_sec:float -> Executor_state.t -> Masc_tui_net.Http_client.endpoint -> path:String.t -> decode:(Yojson.Safe.t -> ('a, string) result) -> ('a, Masc_tui_store.Msg.http_error) result

val fetch_startup_probe : timeout_sec:float -> Executor_state.t -> Masc_tui_net.Http_client.endpoint -> path:string -> decode:(Yojson.Safe.t -> ('a, string) result) -> ('a, Masc_tui_store.Msg.startup_probe_error) result

val fetch_and_decode_get : timeout_sec:float -> Executor_state.t -> path:String.t -> decode:(Yojson.Safe.t -> ('a, string) result) -> ('a, Masc_tui_store.Msg.http_error) result

val post_response_for : wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> ?extra_headers:(string * string) list -> body:string -> Masc_tui_net.Http_client.endpoint -> path:string -> (Masc_http_client.response, Masc_tui_net.Http_client.http_error) result

val post_raw_for : wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> body:string -> Masc_tui_net.Http_client.endpoint -> path:string -> (string, Masc_tui_net.Http_client.http_error) result

val post_login_control :
  wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t ->
  path:string -> body:Yojson.Safe.t -> login_id:string ->
  Masc_tui_protocol.Wire_setup_login.control ->
  (unit, Masc_tui_store.Msg.http_error) result

val post_and_decode : ?expected_status:int -> wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> path:String.t -> body:Yojson.Safe.t -> decode:(Yojson.Safe.t -> ('a, string) result) -> ('a, Masc_tui_store.Msg.http_error) result

val post_with_refusals :
  wait:Cmd.post_wait ->
  Executor_state.t ->
  path:string ->
  body:Yojson.Safe.t ->
  decode:(int -> Yojson.Safe.t -> ('a, string) result) ->
  refusal:(int -> (Yojson.Safe.t -> ('a, string) result) option) ->
  ('a, Msg.http_error) result
(** {!post_and_decode} for a request whose refusal is an answer: the body of a
    declined one says what was wrong. [decode] receives the actual success
    status and body. [refusal] says how to read the body of a
    status, or [None] when that status is only an error. *)

val post_mcp_and_decode : wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> method_:string -> tool_name:string option -> path:string -> body:Yojson.Safe.t -> decode:(Yojson.Safe.t -> ('a, string) result) -> ('a, Masc_tui_store.Msg.http_error) result

val post_ack : wait:Masc_tui_store.Cmd.post_wait -> Executor_state.t -> path:string -> body:Yojson.Safe.t -> (unit, Masc_tui_store.Msg.http_error) result
