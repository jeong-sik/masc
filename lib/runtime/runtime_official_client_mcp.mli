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

(** The message that was just answered, as this module decoded it.
    [Other_notification] is a notification it ignores; [Unsupported_request]
    is a request it answered with -32601. *)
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
    [None] is a tool this server does not have. *)
type tool_call =
  { name : string
  ; call_id : string
  ; arguments : Yojson.Safe.t
  ; answer : tool_result option -> dispatch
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
    here waits for a tool. *)

val handle_message :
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
    fiber. *)
