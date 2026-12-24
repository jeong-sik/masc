type tool_profile = Mcp_server_eio_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

type auth_failure =
  { message : string
  ; auth_error_code : string option
  }

val auth_failure_of_masc_error : Masc_domain.masc_error -> auth_failure
(** Encodes one typed authentication failure for the MCP transport. This is
    the shared HTTP/1.1 and HTTP/2 boundary; callers must not rebuild the wire
    code independently. *)

type runtime = {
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

type deps = {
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
