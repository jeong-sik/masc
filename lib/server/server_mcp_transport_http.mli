type tool_profile = Server_mcp_transport_http_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

type runtime = Server_mcp_transport_http_types.runtime = {
  base_path : string;
  sw : Eio.Switch.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  handle_request :
    ?profile:tool_profile ->
    ?mcp_session_id:string ->
    ?otel_mcp_protocol_version:string ->
    ?otel_transport_context:Otel_dispatch_hook.transport_context ->
    principal:Auth.request_principal ->
    ?keeper_caller:Keeper_access.caller ->
    ?auth_token:string ->
    Mcp_request_body.t ->
    Yojson.Safe.t;
  clear_resource_subscriptions_for_session : string -> unit;
}

type auth_failure = Server_mcp_transport_http_types.auth_failure =
  { message : string
  ; auth_error_code : string option
  }

type deps = Server_mcp_transport_http_types.deps = {
  get_origin : Httpun.Request.t -> string;
  cors_headers : string -> (string * string) list;
  auth_token_from_request : Httpun.Request.t -> string option;
  is_ready : unit -> bool;
  get_runtime_result : unit -> (runtime, string) result;
  get_base_path : unit -> string;
  get_server_state : unit -> Mcp_server.server_state option;
  principal : Auth.request_principal;
  keeper_caller : Keeper_access.caller option;
}

val respond_mcp_session_forbidden :
  ?id:Yojson.Safe.t ->
  deps:deps ->
  endpoint:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  session_id:string ->
  protocol_version:string ->
  auth_failure ->
  unit

val mcp_protocol_versions : string list
val mcp_protocol_version_default : string
val default_base_path : unit -> string
val is_valid_protocol_version : string -> bool
val remember_protocol_version :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  ?owner:string ->
  string ->
  string ->
  unit

val remember_protocol_version_if_initialize_succeeded :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  ?owner:string ->
  string ->
  request_body:Mcp_request_body.t ->
  response_json:Yojson.Safe.t ->
  unit

val session_owner : string -> string option
val presence_session_id : string -> string
val verify_post_session_owner :
  principal:Auth.request_principal ->
  session_id:string ->
  (unit, Masc_domain.masc_error) result
val verify_delete_session_owner :
  principal:Auth.request_principal ->
  session_id:string ->
  (unit, Masc_domain.masc_error) result

val remember_mcp_profile :
  ?otel_transport_context:Otel_dispatch_hook.transport_context ->
  string ->
  tool_profile ->
  unit
val forget_mcp_session : string -> unit
val profile_label : tool_profile -> string
val reap_stale_sessions : base_path:string -> is_active_session:(string -> bool) -> int
val validate_mcp_session_profile :
  profile:tool_profile -> string -> (unit, string) result
val validate_mcp_session_delete_profile :
  profile:tool_profile -> string -> (unit, string) result
val method_from_body : Mcp_request_body.t -> string option

(** A [tools/call] body with the admitted credential's name as its
    [_agent_name], replacing any the client sent, for every credential
    ({!Mcp_actor_injection.inject_agent_name_into_body}). Other bodies are
    returned as they were. *)
val body_with_canonical_http_actor :
  principal:Auth.request_principal ->
  Mcp_request_body.t ->
  Mcp_request_body.t
val validate_session_requirement :
  session_was_provided:bool -> Mcp_request_body.t -> (unit, string) result
val validate_session_known :
  session_was_provided:bool ->
  is_known:bool ->
  Mcp_request_body.t ->
  (unit, string) result
val is_known_session : string -> bool
val ensure_sse_backing_session_for_known_transport_session :
  transport_session_id:string -> sse_session_id:string -> unit

val body_tools_call_name : Mcp_request_body.t -> string option
val protocol_version_from_body : Mcp_request_body.t -> string option
val get_session_id_query : string -> string option
val get_header_any_case : Httpun.Headers.t -> string -> string option
val get_cookie_value : Httpun.Request.t -> string -> string option
val get_session_id_any : Httpun.Request.t -> string option
val get_protocol_version : Httpun.Request.t -> string
type protocol_version_rejection =
  Server_mcp_transport_http_session.protocol_version_rejection =
  | Unsupported_version of { requested : string }
  | Session_version_mismatch of
      { session_id : string
      ; expected : string
      ; got : string
      }

val protocol_version_rejection_body : protocol_version_rejection -> string
val protocol_version_rejection_body_for_request :
  request_body:Mcp_request_body.t -> protocol_version_rejection -> string
val protocol_version_rejection_code :
  protocol_version_rejection -> Mcp_error_code.t
val protocol_version_rejection_message : protocol_version_rejection -> string

val validate_protocol_version_continuity :
  session_id:string ->
  Httpun.Request.t ->
  (unit, protocol_version_rejection) result
val get_protocol_version_for_session :
  ?session_id:string -> Httpun.Request.t -> string
val classify_mcp_accept :
  Httpun.Request.t -> Mcp_transport_protocol.Http_negotiation.accept_mode
val request_uses_stateless_protocol : Httpun.Request.t -> Mcp_request_body.t -> bool
val body_jsonrpc_id : Mcp_request_body.t -> Yojson.Safe.t option
(** The [id] of a JSON-RPC body, or [None] when absent or malformed. Absent
    and [null] are different answers and stay so: JSON-RPC 2.0 requires a
    request to carry an id. *)

val profile_opens_server_stream : tool_profile -> bool
(** Whether the endpoint opens a long-lived server stream (the GET agent stream
    or [subscriptions/listen]). The seat does not: both carry workspace
    traffic. *)

val serves_subscriptions_listen : profile:tool_profile -> Mcp_request_body.t -> bool
(** Whether the transport answers this body with a [subscriptions/listen]
    stream rather than a single response: the body is a listen request and the
    endpoint {!profile_opens_server_stream}. Otherwise the body goes to the
    dispatcher, which refuses listen where the endpoint has no stream. *)

val body_jsonrpc_params : Mcp_request_body.t -> Yojson.Safe.t option
(** [params] of a JSON-RPC body, or [None] when it is absent or the body is
    malformed. *)

val validate_2026_request_headers :
  Httpun.Request.t ->
  Mcp_request_body.t ->
  (unit, Server_mcp_transport_http_headers.header_rejection) result
val should_use_sse_for_body :
  Httpun.Request.t ->
  Mcp_request_body.t ->
  Mcp_transport_protocol.Http_negotiation.accept_mode ->
  bool
val mcp_headers : string -> string -> (string * string) list
val json_headers :
  deps:deps -> string -> string -> string -> (string * string) list
val check_sse_connect_guard
  : string -> (unit, Sse_reject_reason.t * float) result
val stop_sse_session : string -> unit
val is_active_sse_session : string -> bool
val reap_stale_guards : unit -> int
val close_all_sse_connections : unit -> unit
val handle_post_mcp :
  deps:deps ->
  ?profile:tool_profile ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
val handle_get_mcp :
  deps:deps ->
  may_read:(Sse.About.t -> bool) ->
  ?profile:tool_profile ->
  ?sse_kind:[ `Agent_stream | `Observer ] ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** An authenticated Observer without a session header, query or cookie uses
    a fresh server-generated connection id, scoped to the admitted workspace.
    It does not initialize an MCP session. Supplied session ids and other
    stream kinds keep the initialized-session registration checks.
    [may_read] is the stream's reader function, registered with the hub and
    used for its replay ({!Server_keeper_event_readers.may_read}). *)
val handle_delete_mcp :
  deps:deps ->
  ?profile:tool_profile ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
val handle_ag_ui_events :
  deps:deps -> may_read:(Sse.About.t -> bool) -> Httpun.Request.t -> Http_reqd.t -> unit
val handle_presence_events :
  deps:deps -> may_read:(Sse.About.t -> bool) -> Httpun.Request.t -> Http_reqd.t -> unit

module For_testing : sig
  val with_disconnect_hook :
    (Server_mcp_transport_http_conn.sse_conn_info option -> unit) ->
    (unit -> 'a) -> 'a
end
