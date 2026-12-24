open Runtime_claude_error.Shared_json
open Result.Syntax

(* The candidate boundary and strict decoder share the producer's field set. *)
let agent_retry_fields =
  [ "type"; "tool_use_id"; "tool_name"; "parent_tool_use_id"
  ; "elapsed_time_seconds"; "uuid"; "session_id"; "subagent_type"; "subagent_retry"
  ]
;;

type task_frame_kind = Task_start | Task_update | Task_progress | Task_notification

let task_kind = function
  | "task_started" -> Some Task_start | "task_updated" -> Some Task_update
  | "task_progress" -> Some Task_progress | "task_notification" -> Some Task_notification
  | _ -> None
;;

let task_fields kind =
  ["type"; "subtype"; "task_id"; "run_id"; "uuid"; "session_id"]
  @ match kind with
    | Task_start -> ["tool_use_id"; "description"; "subagent_type"; "is_backgrounded";
        "spawn_depth"; "parent_task_id"; "task_type"; "workflow_name"; "prompt";
        "skip_transcript"; "ambient"; "owned_by_subagent"; "awaited"]
    | Task_update -> ["patch"]
    | Task_progress -> ["tool_use_id"; "description"; "subagent_type"; "usage";
        "last_tool_name"; "summary"; "workflow_progress"]
    | Task_notification -> ["tool_use_id"; "status"; "reason"; "output_file"; "summary";
        "usage"; "resource_links"; "handback"; "handback_report"; "skip_transcript"; "ambient"]
;;

let task_observation_candidate fields =
  let subtypes = List.filter_map
    (fun (key,value) -> if key="subtype" then Some value else None) fields in
  (* Duplicate task discriminators are malformed telemetry too. Every value
     must identify task telemetry; mixed root/system frames still fail closed. *)
  let kinds = List.filter_map (function
    | `String subtype -> task_kind subtype | _ -> None) subtypes in
  kinds <> [] && List.length kinds = List.length subtypes
  && List.for_all (fun (key,_) ->
    List.exists (fun kind -> List.mem key (task_fields kind)) kinds) fields
;;

(* The retry notice's producer field set: what the strict decoder reads, plus
   the private error text it deliberately drops. This allowlist only decides
   which malformed (duplicate-key) frames reach that decoder instead of
   failing the turn; the decoder stays the final arbiter. *)
let api_retry_fields =
  [ "type"; "subtype"; "session_id"; "uuid"; "attempt"; "max_retries"
  ; "retry_delay_ms"; "error_status"; "error"
  ]
;;

let api_retry_observation_candidate fields =
  let subtypes = List.filter_map
    (fun (key,value) -> if key="subtype" then Some value else None) fields in
  (* Like task telemetry: every discriminator must name a retry notice, so
     mixed frames still fail closed at the uniqueness gate. *)
  subtypes <> []
  && List.for_all (function `String "api_retry" -> true | _ -> false) subtypes
  && List.for_all (fun (key,_) -> List.mem key api_retry_fields) fields
;;

(* The [type] tag of a stream-json frame, parsed once. Both dispatch loops and
   the progress-observation gate match on this value without a wildcard, so a
   tag this client learns to read is a compile error in each of them until it
   has an arm. A tag no arm decodes stays [Frame_other] and fails closed. *)
type frame_kind =
  | Frame_control_request
  | Frame_control_response
  | Frame_control_cancel_request
  | Frame_stream_event
  | Frame_assistant
  | Frame_rate_limit_event
  | Frame_result
  | Frame_user
  | Frame_system
  | Frame_tool_progress
  | Frame_command_lifecycle
  | Frame_other of string

let frame_kind_of_tag = function
  | "control_request" -> Frame_control_request
  | "control_response" -> Frame_control_response
  | "control_cancel_request" -> Frame_control_cancel_request
  | "stream_event" -> Frame_stream_event
  | "assistant" -> Frame_assistant
  | "rate_limit_event" -> Frame_rate_limit_event
  | "result" -> Frame_result
  | "user" -> Frame_user
  | "system" -> Frame_system
  | "tool_progress" -> Frame_tool_progress
  | "command_lifecycle" -> Frame_command_lifecycle
  | other -> Frame_other other
;;

let frame_kind_to_tag = function
  | Frame_control_request -> "control_request"
  | Frame_control_response -> "control_response"
  | Frame_control_cancel_request -> "control_cancel_request"
  | Frame_stream_event -> "stream_event"
  | Frame_assistant -> "assistant"
  | Frame_rate_limit_event -> "rate_limit_event"
  | Frame_result -> "result"
  | Frame_user -> "user"
  | Frame_system -> "system"
  | Frame_tool_progress -> "tool_progress"
  | Frame_command_lifecycle -> "command_lifecycle"
  | Frame_other tag -> tag
;;

let parse_wire_line line =
  let stage = "stream-json message" in
  let* json = Runtime_claude_error.parse_json_value ~stage line in
  (* Only positively identified provider observations reach their own strict
     decoder when malformed. Agent retry/clear has its own exact discriminant;
     this does not admit arbitrary non-heartbeat progress or relax auth JSON. *)
  let progress_observation =
    match json with
    | `Assoc fields ->
      let type_values =
        List.filter_map
          (fun (name, value) -> if name = "type" then Some value else None)
          fields
      in
      let heartbeat_values =
        List.filter_map
          (fun (name, value) -> if name = "heartbeat" then Some value else None)
          fields
      in
      (match type_values with
       | [ `String tag ] ->
         (match frame_kind_of_tag tag with
          | Frame_tool_progress ->
            List.exists (function `Bool true -> true | _ -> false) heartbeat_values
            || (heartbeat_values = []
                && List.exists (function "tool_name", `String "Agent" -> true | _ -> false) fields
                && List.mem_assoc "subagent_type" fields
                && List.for_all (fun (key,_) -> List.mem key agent_retry_fields) fields)
          | Frame_system ->
            task_observation_candidate fields || api_retry_observation_candidate fields
          | Frame_control_request
          | Frame_control_response
          | Frame_control_cancel_request
          | Frame_stream_event
          | Frame_assistant
          | Frame_rate_limit_event
          | Frame_result
          | Frame_user
          | Frame_command_lifecycle
          | Frame_other _ -> false)
       | _ -> false)
    | _ -> false
  in
  if progress_observation
  then Ok json
  else
    let* () = validate_unique_object_keys ~stage ~path:"$" json in
    Ok json
;;


let wire_fields json =
  let stage = "stream-json message" in
  let* fields = assoc_at stage json in
  let* tag = required_string stage "type" fields in
  Ok (frame_kind_of_tag tag, fields)
;;

let initialize_request request_id =
  `Assoc
    [ "type", `String "control_request"
    ; "request_id", `String request_id
    ; ( "request"
      , `Assoc [ "subtype", `String "initialize"; "hooks", `Null ] )
    ]
;;

let parse_control_response ~expected_request_id fields =
  let stage = "initialize control response" in
  let* response = required_member stage "response" fields in
  let* response_fields = assoc_at stage response in
  let* request_id = required_string stage "request_id" response_fields in
  if request_id <> expected_request_id
  then
    Runtime_claude_error.protocol_error
      stage
      (Printf.sprintf
         "response request_id %S does not match %S"
         request_id
         expected_request_id)
  else
    let* subtype = required_string stage "subtype" response_fields in
    match subtype with
    | "success" -> Ok ()
    | "error" ->
      let* detail = required_string stage "error" response_fields in
      Error (Runtime_claude_error.Turn_failed ("control initialization failed: " ^ detail))
    | other ->
      Runtime_claude_error.protocol_error stage (Printf.sprintf "unknown response subtype %S" other)
;;

(* The stream-json user message always carries a content-block array, never the
   bare-string form. Both are valid on the wire, but one shape means one code
   path: an image turn and a text turn differ only in how many blocks precede
   the text. Images come first — the same order the vision docs use, and the
   order a reader needs to make sense of the text that refers to them. *)
let image_block (image : Runtime_claude_turn.image_input) =
  `Assoc
    [ "type", `String "image"
    ; ( "source"
      , `Assoc
          [ "type", `String "base64"
          ; "media_type", `String image.Runtime_claude_turn.media_type
          ; "data", `String image.Runtime_claude_turn.base64_data
          ] )
    ]
;;

let parse_rate_limit ~expected_session_id fields =
  let stage = "rate_limit_event" in
  let* session_id = required_string stage "session_id" fields in
  let* () =
    if session_id = expected_session_id
    then Ok ()
    else Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
  in
  let* info = required_member stage "rate_limit_info" fields in
  let* info_fields = assoc_at stage info in
  let* status_wire = required_string stage "status" info_fields in
  let* status =
    match status_wire with
    | "allowed" -> Ok Runtime_claude_turn.Allowed
    | "allowed_warning" -> Ok Runtime_claude_turn.Allowed_warning
    | "rejected" -> Ok Runtime_claude_turn.Rejected
    | unknown -> Runtime_claude_error.protocol_error stage (Printf.sprintf "unknown status %S" unknown)
  in
  let* rate_limit_type = optional_string stage "rateLimitType" info_fields in
  let window =
    match rate_limit_type with
    | Some name -> Runtime_claude_turn.Named_window name
    | None -> Runtime_claude_turn.Unnamed_window
  in
  let* resets_at = Runtime_claude_error.optional_int stage "resetsAt" info_fields in
  Ok { status; window; Runtime_claude_turn.resets_at = Runtime_provider_usage_window.reset_for_routing resets_at }
;;

type assistant_block =
  | Assistant_text of string
  | Assistant_thinking of string
  | Assistant_native_tool of Runtime_native_tools.observation

type assistant_origin =
  | Model_response
  | Api_error_diagnostic of Runtime_claude_turn.api_error_cause option

type assistant_scope = Root_response | Child_response of string

(* Claude Code 2.1.292 forwards child tool envelopes even when child text
   forwarding is disabled. Their session id is the root session's, while
   this required field distinguishes whose model request the envelope carries. *)
let assistant_scope ~stage fields =
  match List.filter (fun (key, _) -> key = "parent_tool_use_id") fields with
  | [_, `Null] -> Ok Root_response
  | [_, `String parent] when String.trim parent <> "" -> Ok (Child_response parent)
  | [] -> Runtime_claude_error.protocol_error stage "field \"parent_tool_use_id\" is required"
  | [_] -> Runtime_claude_error.protocol_error stage "field \"parent_tool_use_id\" must be null or a nonblank string"
  | _ -> Runtime_claude_error.protocol_error stage "field \"parent_tool_use_id\" is duplicated"
;;

(* Claude Code 2.1.263's assistant envelope declares this optional boolean;
   its producer maps isApiErrorMessage=true to is_api_error_message=true.
   The text of an API diagnostic is not a model response. The terminal result
   classifies the failure; the diagnostic's [error] member adds the cause the
   client named, which the result frame does not repeat. Tool effects remain
   independent evidence. An [error] that is neither a string nor null is
   refused, as every member of this envelope with an undeclared shape is. *)
let assistant_origin ~stage fields =
  match List.assoc_opt "is_api_error_message" fields with
  | None | Some (`Bool false) -> Ok Model_response
  | Some (`Bool true) ->
    let* api_error_code = optional_string stage "api_error_code" fields in
    let code_cause =
      match api_error_code with
      | Some "oauth_not_allowed_for_organization" -> Some Runtime_claude_turn.Oauth_org_not_allowed
      | Some _ | None -> None
    in
    (match List.assoc_opt "error" fields with
     | None | Some `Null -> Ok (Api_error_diagnostic code_cause)
     | Some (`String "authentication_failed") ->
       Ok (Api_error_diagnostic (Some Runtime_claude_turn.Authentication_failed))
     | Some (`String "billing_error") ->
       Ok (Api_error_diagnostic (Some Runtime_claude_turn.Billing_error))
     | Some (`String "oauth_org_not_allowed") ->
       Ok (Api_error_diagnostic (Some Runtime_claude_turn.Oauth_org_not_allowed))
     | Some (`String "rate_limit") ->
       Ok (Api_error_diagnostic (Some Runtime_claude_turn.Rate_limit))
     | Some (`String _) ->
       Ok
         (Api_error_diagnostic
            (match code_cause with
             | Some _ as cause -> cause
             | None -> Some Runtime_claude_turn.Other_api_error_cause))
     | Some _ -> Runtime_claude_error.protocol_error stage "field \"error\" must be a string or null")
  | Some _ -> Runtime_claude_error.protocol_error stage "field \"is_api_error_message\" must be a boolean"
;;

let non_blank = function
  | Some value when String.trim value <> "" -> Some value
  | Some _ | None -> None
;;

let assistant_blocks ~stage ~mcp_tool_names content =
  match content with
  | `List blocks ->
    let rec loop ordinal parsed = function
      | [] -> Ok (List.rev parsed)
      | `Assoc fields :: rest ->
        let* type_ = required_string stage "type" fields in
        (match type_ with
         | "text" ->
           let* text = Runtime_claude_error.text_value stage fields in
           loop (ordinal + 1) ((ordinal, Assistant_text text) :: parsed) rest
         | "tool_use" ->
           let* call_id = optional_string stage "id" fields in
           let* tool_name = optional_string stage "name" fields in
           let tool_name = non_blank tool_name in
           let origin =
             match tool_name with
             | Some name when List.mem name mcp_tool_names ->
               Runtime_native_tools.Mcp_wrapper
             | Some _ | None -> Runtime_native_tools.Built_in
           in
           loop (ordinal + 1)
             ((ordinal, Assistant_native_tool
                { identity =
                    Option.map
                      (fun call_id -> Runtime_native_tools.Call_id call_id)
                      (non_blank call_id)
                ; tool_name
                ; origin
                })
              :: parsed)
             rest
         | "thinking" ->
           let* thinking = required_member stage "thinking" fields in
           (match thinking with
            | `String text ->
                loop (ordinal + 1) ((ordinal, Assistant_thinking text) :: parsed) rest
            | _ -> Runtime_claude_error.protocol_error stage "thinking must be a string")
         | "redacted_thinking" ->
             (* Omit opaque payloads, but retain every wire position in the
                identities of later public body and native call blocks. *)
             loop (ordinal + 1) parsed rest
         | other ->
           Runtime_claude_error.protocol_error
             stage
             (Printf.sprintf "unsupported assistant content type %S" other))
      | _ :: _ -> Runtime_claude_error.protocol_error stage "assistant content block must be an object"
    in
    loop 0 [] blocks
  | _ -> Runtime_claude_error.protocol_error stage "assistant content must be an array"
;;

(* The keeper side of this runtime hardcoded [usage = None] while the
   antigravity runtime fills the same slot from its CLI stream, which is why
   official-client turns carry no input_tokens (#28023) and why a window
   overflow is discovered from the result frame's own verdict below rather
   than from token counts (#27427). Read leniently: a turn must not fail
   because its usage block is absent or shaped differently than expected,
   and an absent value after this lands means the CLI does not send one. *)
let turn_usage_of_fields fields =
  match List.assoc_opt "usage" fields with
  | None | Some `Null -> None
  | Some (`Assoc usage_fields) ->
    let int_field name =
      match List.assoc_opt name usage_fields with
      | Some (`Int value) when value >= 0 -> Some value
      | _ -> None
    in
    (* The CLI mirrors Anthropic Messages usage: input_tokens is the
       exclusive count (tokens after the last cache breakpoint) and the
       cache components arrive as their own fields. Both are carried so
       the keeper can build the canonical inclusive api_usage
       (Backend_anthropic.usage_of_wire_counts); an absent cache field
       reads as 0, the same convention every Anthropic-format parse in
       agent_core uses. Presence of a usage block still requires both
       base counts. *)
    (match int_field "input_tokens", int_field "output_tokens" with
     | Some input_tokens, Some output_tokens ->
       let reported_cache_creation_input_tokens =
         int_field "cache_creation_input_tokens"
       in
       let reported_cache_read_input_tokens =
         int_field "cache_read_input_tokens"
       in
       Some
         { input_tokens
         ; output_tokens
         ; Runtime_claude_turn.cache_creation_input_tokens =
             (* DET-OK: absent wire field is 0 by api_usage convention *)
             Option.value reported_cache_creation_input_tokens ~default:0
         ; Runtime_claude_turn.cache_read_input_tokens =
             (* DET-OK: absent wire field is 0 by api_usage convention *)
             Option.value reported_cache_read_input_tokens ~default:0
         ; reported_cache_creation_input_tokens
         ; reported_cache_read_input_tokens
         }
     | Some _, None | None, Some _ | None, None -> None)
  | Some _ -> None
;;

(* The input side of an assistant frame's usage. Its output_tokens is a
   streaming snapshot and is dropped here so no reader can count it. *)
let request_input_of_fields fields : Runtime_claude_turn.request_input option =
  Option.map
    (fun (usage : Runtime_claude_turn.turn_usage) : Runtime_claude_turn.request_input ->
       { Runtime_claude_turn.input_tokens = usage.Runtime_claude_turn.input_tokens
       ; cache_creation_input_tokens = usage.Runtime_claude_turn.cache_creation_input_tokens
       ; cache_read_input_tokens = usage.Runtime_claude_turn.cache_read_input_tokens
       ; reported_cache_creation_input_tokens =
           usage.Runtime_claude_turn.reported_cache_creation_input_tokens
       ; reported_cache_read_input_tokens =
           usage.Runtime_claude_turn.reported_cache_read_input_tokens
       })
    (turn_usage_of_fields fields)
;;

let new_assistant_usage () =
  { Runtime_claude_turn.seen_message_ids = Hashtbl.create 8; newest_input = None }
;;

let observe_assistant_usage acc ~message_id usage =
  let count usage = acc.Runtime_claude_turn.newest_input <- Some usage in
  match usage with
  | None -> ()
  | Some usage ->
    (match message_id with
     | Some id when Hashtbl.mem acc.Runtime_claude_turn.seen_message_ids id -> ()
     | Some id ->
       Hashtbl.replace acc.Runtime_claude_turn.seen_message_ids id ();
       count usage
     | None ->
       (* A frame without a message id cannot be matched to a sibling, so
          it counts on its own. *)
       count usage)
;;

let parse_assistant ~expected_session_id ~tools fields =
  let stage = "assistant message" in
  let* session_id = required_string stage "session_id" fields in
  if session_id <> expected_session_id
  then Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
  else
    let* scope = assistant_scope ~stage fields in
    let* origin = assistant_origin ~stage fields in
    let* uuid = required_string stage "uuid" fields in
    let* message = required_member stage "message" fields in
    let* message_fields = assoc_at stage message in
    let* model = required_string stage "model" message_fields in
    let* content = required_member stage "content" message_fields in
    let message_id =
      match List.assoc_opt "id" message_fields with
      | Some (`String id) -> Some id
      | Some _ | None -> None
    in
    let usage = request_input_of_fields message_fields in
    let* blocks =
      assistant_blocks
        ~stage
        ~mcp_tool_names:(List.map Runtime_claude_turn.allowed_tool_name tools)
        content
    in
    Ok (scope, origin, uuid, model, blocks, message_id, usage)
;;

let native_tool_results ~expected_session_id fields =
  let stage = "user message" in
  let* session_id = optional_string stage "session_id" fields in
  let* () =
    match non_blank session_id with
    | Some session_id when session_id <> expected_session_id ->
      Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
    | Some _ | None -> Ok ()
  in
  match List.assoc_opt "message" fields with
  | Some (`Assoc message_fields) ->
    (match List.assoc_opt "content" message_fields with
     | Some (`List blocks) ->
       let rec loop results = function
         | [] -> Ok (List.rev results)
         | `Assoc block_fields :: rest ->
           (match List.assoc_opt "type" block_fields with
            | Some (`String "tool_result") ->
              let* call_id = optional_string stage "tool_use_id" block_fields in
              let* is_error = match List.assoc_opt "is_error" block_fields with
                | None -> Ok None
                | Some (`Bool value) -> Ok (Some value)
                | Some _ -> Runtime_claude_error.protocol_error stage "tool_result is_error must be a boolean"
              in
              let completion : Runtime_native_tools.completion =
                {outcome=Result_received {is_error}; exit_code=None} in
              loop (Option.to_list (Option.map (fun id -> id, completion) (non_blank call_id)) @ results) rest
            | Some (`String _) | None -> loop results rest
            | Some _ -> Runtime_claude_error.protocol_error stage "content block type must be a string")
         | _ :: _ -> Runtime_claude_error.protocol_error stage "user content block must be an object"
       in
       loop [] blocks
     | Some `Null | None -> Ok []
     | Some _ -> Runtime_claude_error.protocol_error stage "user content must be an array")
  | Some `Null | None -> Ok []
  | Some _ -> Runtime_claude_error.protocol_error stage "user message must be an object"
;;
