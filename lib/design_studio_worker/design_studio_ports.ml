module Exports = Design_studio_exports
module S = Mcp_protocol.Mcp_types
open Argument_shape

let observe = "lane_observe"

let observation =
  let sources = need "sources" nothing_in_it in
  closed (let+ () = need "binding" (closed sources) and+ () = sources in ())

let host_requests = "lane_host_requests"
let further = closed (may "after" text)
let host_result = "lane_host_result"

let delivery = closed (
    let+ id = need "request_id" text and+ result = need "result" (by_name anything) in
    id, (`Assoc result : Yojson.Safe.t))

let hinted read_only : S.tool_annotations =
  { title = None; read_only_hint = Some read_only; destructive_hint = Some false; idempotent_hint = None;
    open_world_hint = None }

let tool ?output_schema ?keeps name says input_schema : S.tool =
  { name; description = Some says; input_schema; output_schema; title = None; icon = None; execution = None;
    annotations = Option.map (fun keeps -> hinted (not keeps)) keeps }

let all =
  tool observe "Read the newest drafts, questions, choices and releases." (schema observation) ~keeps:false
    ~output_schema:Addon_worker.output_schema
  :: tool Lane_addon_call_context.tool_name "Invoke a tool of Design Studio with the principal admitted by the host."
    Lane_addon_call_context.input_schema
  :: tool Lane_addon_call_context.effects_tool "Declare the observation effects of Design Studio tools."
    Lane_addon_call_context.effects_input_schema ~keeps:false
  :: tool host_requests "What the host is to ask a person." (schema further)
  :: tool host_result "What came of it." (schema delivery)
  :: List.map (fun { Exports.name; keeps; says; takes } -> tool name says (schema takes) ~keeps) Exports.all
