open Runtime_codex_error.Shared_json
open Result.Syntax

let stage = "mcpServer/elicitation/request"
let refuse detail = Runtime_codex_error.protocol_error stage detail

let form_mode fields =
  let* schema = required_member stage "requestedSchema" fields in
  let* schema_fields = assoc_at stage schema in
  let* schema_type = required_string stage "type" schema_fields in
  let* properties = required_member stage "properties" schema_fields in
  let* _properties = assoc_at stage properties in
  if String.equal schema_type "object"
  then Ok Runtime_codex_turn.Form
  else refuse "form requestedSchema.type must be object"
;;

let mode_of_fields fields =
  let* name = required_string stage "mode" fields in
  match name with
  | "form" -> form_mode fields
  | "openai/form" | "openaiForm" ->
    let+ _schema = required_member stage "requestedSchema" fields in
    Runtime_codex_turn.Openai_form
  | "url" ->
    let* _url = required_string stage "url" fields in
    let+ _elicitation_id = required_string stage "elicitationId" fields in
    Runtime_codex_turn.Url
  | _ -> refuse "unknown elicitation mode"
;;

(* Codex MCP requests include approvals and forms, independently of shell
   approvalPolicy. This host cannot collect their input. Cancel that request,
   never grant permission or attribute a denial to the user, and let Codex
   continue with the MASC dynamic tools whose own gates remain authoritative.
   Schema: codex app-server generate-json-schema (0.153.4),
   McpServerElicitationRequestParams / McpServerElicitationRequestResponse. *)
let cancel io ~(turn : Runtime_codex_notification.turn) ~on_stream_event ~id params =
  let* fields = assoc_at stage params in
  let* thread_id = required_string stage "threadId" fields in
  let* turn_id = optional_string stage "turnId" fields in
  let* server_name = required_string stage "serverName" fields in
  let* _message = Runtime_codex_error.required_string_any stage "message" fields in
  let* mode = mode_of_fields fields in
  if String.equal thread_id turn.thread_id
     && Option.fold turn_id ~none:true ~some:(String.equal turn.turn_id)
  then (
    io.Runtime_codex_wire.send
      Runtime_codex_wire.Control
      (`Assoc
          [ "id", id; "result", `Assoc [ "action", `String "cancel"; "content", `Null ] ]);
    Log.Runtime_agent.info
      "Codex MCP elicitation cancelled because host input is unavailable (server=%s)"
      server_name;
    Runtime_codex_turn.emit_stream_event
      on_stream_event
      (Runtime_codex_turn.Elicitation_cancelled
         { server_name; mode; reason = Runtime_codex_turn.Host_input_unavailable });
    Ok ())
  else refuse "elicitation identity does not match the active thread/turn"
;;
