(** gRPC server implementation for MASC.
    Disabled by default; enable with MASC_GRPC_ENABLED=1. *)

(** Default gRPC port (8936). *)
val default_port : int

(** Standard gRPC health service name. *)
val health_service_name : string

(** The permission a call to [target] must carry. Health answers anyone; a
    broadcast is speech and asks for [CanBroadcast], as the HTTP route
    /api/v1/broadcast does; every other call asks for [CanReadState]. *)
val permission_of_target : string -> Masc_domain.permission

(** The door a workspace call passes before any handler runs. It reads the
    bearer once and refuses the call unless the caller carries what
    {!permission_of_target} asks for. The identity it admits the call with
    names the agent the bearer's credential resolved to, or no agent when it
    resolved none. *)
val authorize_grpc_request :
  base_path:string ->
  H2.Request.t ->
  (Server_grpc_listener.rpc_auth_identity, string) result

(** Read the configured gRPC port from MASC_GRPC_PORT env or use default. *)
val configured_port : unit -> int

(** Whether gRPC transport is enabled (default-off, opt-in via env). *)
val is_enabled : unit -> bool

(** Build a gRPC server preloaded with reflection, health, and workspace
    services. Exposed for tests and local transport wiring checks. *)
val create_server :
  clock:[> float Eio.Time.clock_ty] Eio.Resource.t ->
  port:int ->
  workspace_config:Workspace_utils_backend_setup.config ->
  tool_dispatcher:
    (string ->
     string ->
     (string, Masc_grpc_types.tool_dispatch_error) result) ->
  Grpc_eio.Server.t

(** Start the gRPC workspace server in a forked fiber.

    Publishes [Disabled] when gRPC is not enabled. Otherwise the listener owns
    a separate switch and publishes [Listening] only after the actual loopback
    socket bind succeeds. Its typed failure does not cancel sibling transports.

    @param sw Eio switch for structured concurrency.
    @param env Eio environment.
    @param workspace_config The MASC workspace configuration.
    @param tool_dispatcher Function that dispatches tool calls. *)
val start :
  sw:Eio.Switch.t ->
  env:Eio_unix.Stdenv.base ->
  workspace_config:Workspace_utils_backend_setup.config ->
  tool_dispatcher:
    (string ->
     string ->
     (string, Masc_grpc_types.tool_dispatch_error) result) ->
  unit
