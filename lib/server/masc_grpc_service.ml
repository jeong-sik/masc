(** MASC gRPC Workspace Service.

    Implements the MascWorkspace gRPC service using grpc-direct.
    All handlers delegate to the Workspace module for actual workspace logic.

    Wire format: protobuf binary via ocaml-protoc-plugin.
    See proto/masc_workspace.proto for the canonical API contract.

    Handlers live in [Grpc_svc_broadcast], [Grpc_svc_status],
    [Grpc_svc_subscribe] and [Grpc_svc_heartbeat] (shared helpers in
    [Grpc_svc_common]); this module keeps the service name, the buffer
    threshold export, the ToolCall handler and the wiring. *)

(** Service name matching the proto package.service pattern. *)
let service_name = "masc.workspace.v1.MascWorkspace"

(** Per-subscriber outbound buffer drop threshold (see
    [Grpc_svc_common.stream_max_buffer]). *)
let stream_max_buffer () = Grpc_svc_common.stream_max_buffer ()

module T = Masc_grpc_types

(** ToolCall handler: dispatch an MCP tool call via gRPC. *)
let handle_tool_call
      (tool_dispatcher :
         string ->
         string ->
         (string, Masc_grpc_types.tool_dispatch_error) result)
      (bytes : string)
  : string
  =
  let req =
    Grpc_svc_common.decode_request_or_raise ~rpc:"ToolCall" T.ToolCallRequest.of_bytes_result bytes
  in
  let result =
    match tool_dispatcher req.tool_name req.arguments_json with
    | Ok result_json ->
      T.ToolCallResponse.
        { success = true; result_json; error_message = ""; error_code = 0 }
    | Error error ->
      T.ToolCallResponse.
        { success = false
        ; result_json = ""
        ; error_message = error.T.message
        ; error_code = Mcp_error_code.to_wire_code error.T.code
        }
  in
  T.ToolCallResponse.to_bytes result
;;

(** {1 Service Construction} *)

(** Create the gRPC service with all handlers wired to the given workspace config.

    @param clock Clock for the heartbeat directive push fiber.
    @param workspace_config The MASC workspace configuration.
    @param tool_dispatcher Function that dispatches typed tool calls. *)
let create_service
      ~(clock : [> float Eio.Time.clock_ty] Eio.Resource.t)
      ~(workspace_config : Workspace_utils_backend_setup.config)
      ~(tool_dispatcher :
         string ->
         string ->
         (string, Masc_grpc_types.tool_dispatch_error) result)
  : Grpc_eio.Service.t
  =
  Grpc_eio.Service.create service_name
  |> Grpc_eio.Service.add_unary "Broadcast" (Grpc_svc_broadcast.handle_broadcast workspace_config)
  |> Grpc_eio.Service.add_unary "GetStatus" (Grpc_svc_status.handle_get_status workspace_config)
  |> Grpc_eio.Service.add_unary "ToolCall" (handle_tool_call tool_dispatcher)
  |> Grpc_eio.Service.add_server_streaming "Subscribe"
       (Grpc_svc_subscribe.handle_subscribe ~runtime_authority:(Sse.runtime_authority_exn
          ~base_path:workspace_config.base_path))
  |> Grpc_eio.Service.add_bidi_streaming "Heartbeat"
       (Grpc_svc_heartbeat.handle_heartbeat workspace_config ~clock)
;;
