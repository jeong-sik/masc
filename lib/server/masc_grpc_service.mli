(** MASC gRPC Workspace Service.

    Implements the MascWorkspace gRPC service using grpc-direct.
    See proto/masc_workspace.proto for the canonical API contract. *)

(** Full gRPC service name: "masc.workspace.v1.MascWorkspace". *)
val service_name : string

(** The unary method that speaks to the fleet: ["Broadcast"]. The door asks
    its callers for [CanBroadcast] under this name. *)
val broadcast_method : string

(** Per-subscriber outbound buffer drop threshold.  Reads
    [MASC_GRPC_STREAM_MAX_BUFFER] on each call; defaults to 48.  When
    [Grpc_eio.Stream.length] reaches this value the subscriber
    callback drops new events and [masc_grpc_events_dropped_total]
    advances.  Exposed so tests and operators can verify the effective
    value without instrumenting the full subscribe handler. *)
val stream_max_buffer : unit -> int

(** {1 Who a broadcast speaks as}

    A request that carried a token speaks as the agent that token's
    credential names, the way HTTP and ToolCall bind a caller. Without a
    token, and for the internal Keeper token, the name the request claimed
    stands. *)
type broadcast_plan =
  | Speak_as of
      { from_agent : string
      ; request_named : string option
          (** The agent the request named, when it named another one. *)
      }
  | Refused of Masc_domain.masc_error
      (** The lookup's error: no credential answers for the carried token, or
          the credential store could not be read. Either way the claimed name
          is not used in its place. *)

val broadcast_plan :
  base_path:string ->
  auth_token:string option ->
  internal_keeper:bool ->
  claimed:string ->
  broadcast_plan

(** Create the gRPC service with all handlers wired to the given workspace config.

    @param workspace_config The MASC workspace configuration.
    @param tool_dispatcher Function that dispatches typed tool calls. *)
val create_service :
  workspace_config:Workspace_utils_backend_setup.config ->
  tool_dispatcher:
    (string ->
     string ->
     (string, Masc_grpc_types.tool_dispatch_error) result) ->
  Grpc_eio.Service.t
