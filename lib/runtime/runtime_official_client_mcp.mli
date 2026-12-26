(** Exact JSON-RPC/MCP bridge shared by official subscription clients.

    Client adapters own their transport and tool representation. This module's
    parsed-message entrypoint owns protocol validation and dispatch:
    initialize, tools/list, tools/call, and notification no-response
    semantics. Each client adapter owns its raw transport parsing. *)

type error =
  { stage : string
  ; detail : string
  }

type tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  }

val turn_closed_result : tool_result
(** What a call gets for an answer when its turn closed before it started. It came
    later, or it still waited for the calls ahead of it. *)

(** The message that was just answered, as this module decoded it.
    [Other_notification] is any other notification, which has no answer;
    [Unsupported_request] is a request it answered with -32601. *)
type request =
  | Initialize
  | Initialized_notification
  | Tools_list
  | Tools_call
  | Other_notification
  | Unsupported_request

type dispatch =
  { request : request
  ; response : Yojson.Safe.t option
  ; tool_called : bool
  }

(** One decoded [tools/call]. [answer] builds the reply from the tool's result;
    [None] is a tool this server does not have. The client withdraws the call
    with [notifications/cancelled] in the same session, or in a way that its own
    transport has. Call [release] when the reply has been written or
    abandoned, including on failure. *)
type tool_call =
  { name : string
  ; call_id : string
  ; arguments : Yojson.Safe.t
  ; withdrawal : Runtime_tool_withdrawal.t
  ; answer : tool_result option -> dispatch
  ; release : unit -> unit
  }

type received =
  | Answered of dispatch
  | Tool_call of tool_call

type phase =
  | Awaiting_initialize
  | Awaiting_initialized
  | Ready

val phase_to_string : phase -> string

type session_snapshot =
  { phase : phase
  ; negotiated_protocol_version : string option
  }

type session

val create_session : unit -> session
(** Fresh closed lifecycle: initialize, initialized notification, then Ready. *)

val snapshot_session : session -> session_snapshot

val is_initialize_request : Yojson.Safe.t -> bool
(** True iff the raw JSON-RPC payload decodes cleanly as an [initialize]
    request carrying an [id]. Used by the HTTP transport so a fresh stateless
    MCP client (e.g. Mistral Vibe [vibe-acp] opening a new session per tool
    call, or a persistent ACP client reconnecting across turns) may re-run
    [initialize] without an [MCP-Protocol-Version] header. *)

val receive_message :
  session:session ->
  server_name:string ->
  tool_specs:(unit -> Yojson.Safe.t list) ->
  Yojson.Safe.t ->
  (received, error) result
(** Decode one message and answer everything but a [tools/call]. Whether, when
    and on which fiber a [tools/call] runs is the caller's decision: nothing
    here waits for a tool. The caller runs it inside of
    {!Runtime_tool_withdrawal.during}. *)

val handle_message :
  ?defer_release:((unit -> unit) -> unit) ->
  session:session ->
  server_name:string ->
  tool_specs:(unit -> Yojson.Safe.t list) ->
  call_tool:
    (name:string ->
     call_id:string ->
     arguments:Yojson.Safe.t ->
     tool_result option) ->
  Yojson.Safe.t ->
  (dispatch, error) result
(** {!receive_message}, with a [tools/call] run by [call_tool] on the caller's
    fiber. By default the call leaves the session on return or exception.
    A transport that writes the reply later registers the cleanup with
    [defer_release] before execution and runs it when the write ends or fails. *)
