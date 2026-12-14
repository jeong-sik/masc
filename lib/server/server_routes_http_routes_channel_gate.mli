(** Server_routes_http_routes_channel_gate — HTTP routes for the
    channel-gate connector dashboard surface.

    Wires read-only operator endpoints exposing the state of every
    registered connector. Daemon-side fetch fibers are spawned under
    [~sw]; periodic refresh uses [~clock]. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t

val add_routes_with :
  slack_app_token_check:Server_slack_app_token_check.slack ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** {!add_routes} with the Slack that the two token save routes (a Keeper's
    own app, the shared app) ask before they change anything, given by the
    caller. {!add_routes} passes {!Server_slack_app_token_check.slack_api}. *)

val record_validation_error_metric :
  duration_ms:int -> string -> string -> unit

val resolve_connector_status_name : ?name:string -> unit -> string option

(** Dispatch a Keeper list/status read and prepare its projected response on
    the shared read-only executor when available. Authentication belongs to
    the calling route; the HTTP response is written on the caller's domain.
    This helper is not for mutating Keeper tools. *)
val respond_keeper_tool_json :
  ?config:Workspace.config ->
  ?project:(Yojson.Safe.t -> Yojson.Safe.t) ->
  ?kind:Pool_work.kind ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Mcp_server.server_state ->
  Httpun.Request.t ->
  Http_reqd.t ->
  tool_name:string ->
  args:Yojson.Safe.t ->
  unit

module Sandbox_read_for_testing : sig
  val work_kind : Pool_work.kind
  val capture_workspace :
    Mcp_server.server_state -> Httpun.Request.t ->
    (Workspace.config, Workspace.expected_workspace_error) result
  val http_status_code_of_outbound : Channel_gate.outbound_message -> int
  val http_status_code_of_gate_error : Channel_gate.gate_error -> int
end

module Gate_roster_for_testing : sig
  val add_route :
    read_candle:(base_path:string -> Candle_observe.t) ->
    sw:Eio.Switch.t ->
    clock:float Eio.Time.clock_ty Eio.Resource.t ->
    Http_server_eio.Router.t -> Http_server_eio.Router.t
end
