(** ToolCallStream server-streaming handler. *)

open Grpc_svc_common

module T = Masc_grpc_types

(** Streaming tool call: the dispatcher is unary, so the stream carries a
    single [Final] chunk. Sequence numbers start at 1. Progress and
    binary chunks are reserved for dispatches with intermediate output. *)
let handle_tool_call_stream
      ~(tool_dispatcher :
         string ->
         string ->
         (string, Masc_grpc_types.tool_dispatch_error) result)
      (bytes : string)
  : string Grpc_eio.Stream.t
  =
  let req =
    decode_request_or_raise ~rpc:"ToolCallStream" T.ToolCallRequest.of_bytes_result bytes
  in
  let stream = Grpc_eio.Stream.create 16 in
  let response =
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
  let chunk = T.ToolCallChunk.{ seq = 1L; payload = `Final response } in
  let chunk_bytes = T.ToolCallChunk.to_bytes chunk in
  Transport_metrics.inc_grpc_bytes_sent ~bytes:(String.length chunk_bytes);
  Grpc_eio.Stream.add stream chunk_bytes;
  Grpc_eio.Stream.close stream;
  stream
;;
