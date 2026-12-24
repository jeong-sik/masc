open Runtime_acp_driver
open Runtime_acp_profile
open Runtime_acp_usage
open Runtime_acp_media

let tool_call_wire_has_identity_fields (w : Runtime_acp_tool_call.tool_call_wire) =
  Option.is_some w.Runtime_acp_tool_call.title
  || Option.is_some w.Runtime_acp_tool_call.name
  || Option.is_some w.Runtime_acp_tool_call.kind
  || Option.is_some w.Runtime_acp_tool_call.meta_server_name
  || Option.is_some w.Runtime_acp_tool_call.meta_tool_name
  || Option.is_some w.Runtime_acp_tool_call.checkpoint
  || Option.is_some w.Runtime_acp_tool_call.raw_input
  || w.Runtime_acp_tool_call.locations <> []
;;

(* A tool call names its saved file once in the prompt's result, however
   many updates repeat it; a file named with no tool call id counts by its
   path. *)
type host_saved_key =
  | By_tool_call of string
  | By_path of string

let parse_session_update_with
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      ?merged_wire
      params
  =
  let update =
    match Runtime_acp_protocol.json_field "update" params with
    | Some u -> u
    | None -> params
  in
  match Runtime_acp_protocol.json_string_opt "sessionUpdate" update with
  | Some "agent_message_chunk" ->
    let message_id = Runtime_acp_protocol.json_string_opt "messageId" update in
    let image_opt =
      match Runtime_acp_protocol.json_field "content" update with
      | Some content ->
        (match extract_acp_image_blocks ?message_id content with
         | img :: _ -> Some (Runtime_acp_protocol.Media_output img)
         | [] -> None)
      | None -> None
    in
    (match image_opt with
     | Some _ as media -> media
     | None ->
       let text =
         match Runtime_acp_protocol.json_field "content" update with
         | Some content -> Runtime_acp_protocol.json_string_opt "text" content
         | None -> Runtime_acp_protocol.json_string_opt "text" update
       in
       Option.map (fun text -> Runtime_acp_protocol.Text_delta { text; message_id }) text)
  | Some "agent_thought_chunk" ->
    let text =
      match Runtime_acp_protocol.json_field "content" update with
      | Some content -> Runtime_acp_protocol.json_string_opt "text" content
      | None -> Runtime_acp_protocol.json_string_opt "text" update
    in
    Option.map (fun s -> Runtime_acp_protocol.Thought_delta s) text
  | Some "tool_call" ->
    let wire = Option.value merged_wire ~default:(Runtime_acp_tool_call.parse_tool_call_wire update) in
    let title = Option.value wire.Runtime_acp_tool_call.title ~default:"tool_call" in
    let status =
      Runtime_acp_protocol.json_string_opt "status" update
      |> Option.map Runtime_acp_protocol.parse_tool_status
      |> Option.value ~default:Runtime_acp_protocol.Tool_pending
    in
    let identity =
      Runtime_acp_tool_call.classify_tool_call ~driver ?managed_schema_root ?saved_results_root ?mcp_server_name wire
    in
    Some
      (Runtime_acp_protocol.Tool_call_started
         { tool_call_id = wire.Runtime_acp_tool_call.tool_call_id
         ; title
         ; kind = wire.Runtime_acp_tool_call.kind
         ; status
         ; raw_input = wire.Runtime_acp_tool_call.raw_input
         ; identity
         })
  | Some "tool_call_update" ->
    let wire = Option.value merged_wire ~default:(Runtime_acp_tool_call.parse_tool_call_wire update) in
    let tool_call_id = wire.Runtime_acp_tool_call.tool_call_id in
    let title = Runtime_acp_protocol.json_string_opt "title" update in
    let status = Option.map Runtime_acp_protocol.parse_tool_status (Runtime_acp_protocol.json_string_opt "status" update) in
    let raw_output = Runtime_acp_protocol.json_field "rawOutput" update in
    let identity =
      if tool_call_wire_has_identity_fields wire
      then
        Some
          (Runtime_acp_tool_call.classify_tool_call
             ~driver
             ?managed_schema_root
             ?saved_results_root
             ?mcp_server_name
             wire)
      else None
    in
    (* Only collect generated images from native image-generation tools; never
       collect echoed images from MCP tools (e.g. keeper_image_read) or file/screen
       read tools, and prefer [content] over [rawOutput] without duplicating both. *)
    let media_outputs =
      match identity with
      | Some id when Runtime_acp_tool_call.acp_tool_identity_emits_generated_media id ->
        let tc_id = if tool_call_id = "" then None else Some tool_call_id in
        let from_content =
          match Runtime_acp_protocol.json_field "content" update with
          | Some c -> extract_acp_image_blocks ?tool_call_id:tc_id c
          | None -> []
        in
        let raw_items =
          if from_content <> [] then from_content
          else
            match raw_output with
            | Some r -> extract_acp_image_blocks ?tool_call_id:tc_id r
            | None -> []
        in
        dedupe_media_outputs raw_items
      | Some _ | None -> []
    in
    Some
      (Runtime_acp_protocol.Tool_call_updated
         { tool_call_id
         ; title
         ; kind = wire.Runtime_acp_tool_call.kind
         ; status
         ; raw_input = wire.Runtime_acp_tool_call.raw_input
         ; raw_output
         ; identity
         ; media_outputs
         })
  | Some "usage_update" ->
    let nonneg_opt = Option.map nonneg in
    let used = Runtime_acp_protocol.json_int_opt "used" update |> nonneg_opt in
    let size = Runtime_acp_protocol.json_int_opt "size" update |> nonneg_opt in
    let meta = Runtime_acp_protocol.json_field "_meta" update in
    let meta_value keys =
      Option.bind meta (fun m -> List.find_map (fun k -> Runtime_acp_protocol.json_int_opt k m) keys)
    in
    let span = (profile_of_driver driver).usage_count_span in
    let primary_count keys = Runtime_acp_usage.stream_primary_count ~span (meta_value keys) in
    let meta_first keys = nonneg_opt (meta_value keys) in
    Some
      (Runtime_acp_protocol.Usage_updated
         { used
         ; size
         ; prompt_tokens = primary_count [ "promptTokens"; "inputTokens" ]
         ; completion_tokens = primary_count [ "completionTokens"; "outputTokens" ]
         ; cached_tokens = meta_first [ "cachedTokens"; "cachedReadTokens" ]
         ; cached_write_tokens = meta_first [ "cachedWriteTokens" ]
         ; thought_tokens = meta_first [ "thoughtTokens" ]
         ; total_tokens = meta_first [ "totalTokens" ]
         })
  | Some "current_mode_update" ->
    Option.map (fun m -> Runtime_acp_protocol.Mode_updated m) (Runtime_acp_protocol.json_string_opt "currentModeId" update)
  | Some "config_option_update" ->
    Option.map (fun options -> Runtime_acp_protocol.Config_options_updated options) (Runtime_acp_protocol.config_snapshot update)
  | _ -> None
;;

let parse_session_update ~driver params =
  parse_session_update_with ~driver params
;;

let parse_prompt_usage_for ~channel ~span result_json =
  let payload =
    match channel with
    | Usage_over_acp | Usage_in_muse_session_journal -> Runtime_acp_protocol.json_field "usage" result_json
    | Usage_in_grok_prompt_meta ->
      Option.bind (Runtime_acp_protocol.json_field "_meta" result_json) (Runtime_acp_protocol.json_field "usage")
  in
  match payload with
  | None -> empty_usage
  | Some fields -> Runtime_acp_usage.decode_payload ~channel ~span fields
;;

let parse_prompt_usage_of_profile profile result_json =
  parse_prompt_usage_for ~channel:profile.usage_channel ~span:profile.usage_count_span result_json
;;

let capability_present key json =
  match Runtime_acp_protocol.json_field key json with
  | Some (`Bool true | `Assoc _) -> true
  | Some _ | None -> false
;;

let parse_capabilities result_json =
  let caps = Option.value (Runtime_acp_protocol.json_field "agentCapabilities" result_json) ~default:(`Assoc []) in
  let prompt_caps = Option.value (Runtime_acp_protocol.json_field "promptCapabilities" caps) ~default:(`Assoc []) in
  let session_caps = Option.value (Runtime_acp_protocol.json_field "sessionCapabilities" caps) ~default:(`Assoc []) in
  let mcp_caps = Option.value (Runtime_acp_protocol.json_field "mcpCapabilities" caps) ~default:(`Assoc []) in
  let meta_agy =
    Runtime_acp_protocol.json_field "_meta" caps
    |> Option.value ~default:(`Assoc [])
    |> Runtime_acp_protocol.json_field "antigravity"
    |> Option.value ~default:(`Assoc [])
  in
  let agy_sp_append =
    Runtime_acp_protocol.json_field "systemPrompt" meta_agy
    |> Option.value ~default:(`Assoc [])
    |> Runtime_acp_protocol.json_bool_or ~default:false "append"
  in
  let agy_tier =
    Runtime_acp_protocol.json_field "_meta" result_json
    |> Option.value ~default:(`Assoc [])
    |> Runtime_acp_protocol.json_field "antigravity"
    |> Option.value ~default:(`Assoc [])
    |> Runtime_acp_protocol.json_string_opt "tier"
  in
  { Runtime_acp_protocol.load_session = Runtime_acp_protocol.json_bool_or ~default:false "loadSession" caps
  ; resume_session = capability_present "resume" session_caps
  ; close_session = capability_present "close" session_caps
  ; additional_directories = capability_present "additionalDirectories" session_caps
  ; image_prompt = Runtime_acp_protocol.json_bool_or ~default:false "image" prompt_caps
  ; embedded_context = Runtime_acp_protocol.json_bool_or ~default:false "embeddedContext" prompt_caps
  ; mcp_http = Runtime_acp_protocol.json_bool_or ~default:false "http" mcp_caps
  ; antigravity_system_prompt_append = agy_sp_append
  ; antigravity_tier = agy_tier
  }
;;

let parse_initialize_result = function
  | `Assoc fields as result_json ->
    (match List.filter (fun (key, _) -> String.equal key "protocolVersion") fields with
     | [ _, `Int selected ] when Int.equal selected Runtime_acp_protocol.protocol_version ->
       Ok (parse_capabilities result_json)
     | [ _, `Int selected ] ->
       Error (Printf.sprintf "agent selected ACP version %d (client supports %d)"
                selected Runtime_acp_protocol.protocol_version)
     | [] -> Error "initialize result is missing protocolVersion"
     | [ _ ] -> Error "protocolVersion must be a supported integer"
     | _ :: _ :: _ -> Error "initialize result contains duplicate protocolVersion fields")
  | _ -> Error "initialize result must be an object"
;;

let parse_session_modes result_json =
  let modes_obj = Runtime_acp_protocol.json_field "modes" result_json in
  let current_mode_id = Option.bind modes_obj (Runtime_acp_protocol.json_string_opt "currentModeId") in
  let available_modes =
    match Option.bind modes_obj (Runtime_acp_protocol.json_list_opt "availableModes") with
    | None -> []
    | Some entries -> List.filter_map (Runtime_acp_protocol.json_string_opt "id") entries
  in
  current_mode_id, available_modes
;;

let parse_session_models result_json =
  let models_obj = Runtime_acp_protocol.json_field "models" result_json in
  let current_model_id = Option.bind models_obj (Runtime_acp_protocol.json_string_opt "currentModelId") in
  let available_models =
    match Option.bind models_obj (Runtime_acp_protocol.json_list_opt "availableModels") with
    | None -> []
    | Some entries -> List.filter_map (Runtime_acp_protocol.json_string_opt "modelId") entries
  in
  current_model_id, available_models
;;

let parse_antigravity_tier result_json =
  Runtime_acp_protocol.json_field "_meta" result_json
  |> Option.value ~default:(`Assoc [])
  |> Runtime_acp_protocol.json_field "antigravity"
  |> Option.value ~default:(`Assoc [])
  |> Runtime_acp_protocol.json_string_opt "tier"
;;

let session_fields ~session_id json =
  let current_mode_id, available_modes = parse_session_modes json in
  let current_model_id, available_models = parse_session_models json in
  { session_id
  ; current_mode_id
  ; available_modes
  ; current_model_id
  ; Runtime_acp_protocol.reported_model_id = Runtime_acp_protocol.trim_nonempty_opt current_model_id
  ; Runtime_acp_protocol.reported_effort = None
  ; available_models
  ; Runtime_acp_protocol.config_options = Runtime_acp_protocol.parse_config_options json
  ; Runtime_acp_protocol.antigravity_tier = parse_antigravity_tier json
  ; Runtime_acp_protocol.replayed_context_used = None
  ; Runtime_acp_protocol.replayed_context_size = None
  }
;;

let parse_session_info result_json =
  match Runtime_acp_protocol.json_string_opt "sessionId" result_json with
  | None -> Error "session/new response missing sessionId"
  | Some session_id -> Ok (session_fields ~session_id result_json)
;;
