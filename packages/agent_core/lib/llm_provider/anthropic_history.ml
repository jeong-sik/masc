open Types

let project ?(tools_present = false) config messages =
  (* Request serialization and signed-prefix receipts must see the same
     projection, including documents and images introduced during a tool round. *)
  let caps = Input_budget.capabilities_of_config config in
  let messages, _documents_degraded =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_source_block
      ~supports_document_input:caps.supports_document_input
      messages
  in
  let messages, _images_degraded =
    Api_common.degrade_image_messages
      ~supports_image_input:caps.supports_image_input
      messages
  in
  Reasoning_history_projection.project_for_provider_config
    ~tools_present
    ~assistant_has_payload:(fun content -> content <> [])
    ~reasoning_block_supported:(function
      | Thinking _ | RedactedThinking _ -> true
      | ReasoningDetails _
      | Text _
      | ToolUse _
      | ToolReference _
      | ToolResult _
      | Image _
      | Document _
      | Audio _ -> false)
    config
    messages
;;

(* The checkpoint codec stores every media carrier as {type, media_type,
   data}. Messages uses different source fields for references. Keep that
   provider projection here, including images returned by tools, so replay
   retains the original typed source instead of adopting a wire format.
   https://platform.claude.com/docs/en/build-with-claude/vision *)
let media_source_to_json ~media_type = function
  | Base64 data ->
    `Assoc
      [ "type", `String "base64"
      ; "media_type", `String media_type
      ; "data", `String data
      ]
  | Url url -> `Assoc [ "type", `String "url"; "url", `String url ]
  | File_id file_id -> `Assoc [ "type", `String "file"; "file_id", `String file_id ]
;;

let rec content_block_to_json = function
  | Image { media_type; source } ->
    `Assoc
      [ "type", `String "image"
      ; "source", media_source_to_json ~media_type source
      ]
  | Document { media_type; source } ->
    `Assoc
      [ "type", `String "document"
      ; "source", media_source_to_json ~media_type source
      ]
  | ToolUse { id; name; input } ->
    Api_common.content_block_to_json
      (ToolUse { id = Tool_call_id_wire.wire_id_for_anthropic id; name; input })
  | ToolReference _ as block -> Api_common.content_block_to_json block
  | ToolResult { tool_use_id; outcome; content_blocks = Some blocks; _ } ->
    `Assoc
      [ "type", `String "tool_result"
      ; "tool_use_id", `String (Tool_call_id_wire.wire_id_for_anthropic tool_use_id)
      ; "content", `List (List.map tool_result_block_to_json blocks)
      ; "is_error", `Bool (tool_result_outcome_is_error outcome)
      ]
  | ToolResult { tool_use_id; content; outcome; content_blocks = None; _ } ->
    `Assoc
      (Api_common.tool_result_wire_fields
         ~tool_use_id:(Tool_call_id_wire.wire_id_for_anthropic tool_use_id)
         ~content
         ~outcome)
  | ( Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | Audio _ ) as block
    -> Api_common.content_block_to_json block
and tool_result_block_to_json = function
  | (Text _ | ToolReference _ | Image _ | Document _) as block -> content_block_to_json block
  | (Thinking _ | ReasoningDetails _ | RedactedThinking _
    | ToolUse _ | ToolResult _ | Audio _) as block ->
    (* Tool output is data, not a nested assistant turn. Messages accepts
       text, image, document, and search_result here; the other canonical
       variants remain visible as text without becoming protocol blocks.
       https://platform.claude.com/docs/en/agents-and-tools/tool-use/handle-tool-calls *)
    `Assoc
      [ "type", `String "text"
      ; "text", `String (Yojson.Safe.to_string (Api_common.content_block_to_json block))
      ]
;;

let message_to_json ?cache_control ~policy (message : message) =
  let marked =
    Option.bind cache_control (fun marker ->
      Anthropic_cache.marked_block message.content
      |> Option.map (fun index -> index, marker))
  in
  let block index block =
    match marked, content_block_to_json block with
    | Some (at, marker), `Assoc fields when at = index ->
      `Assoc (fields @ [ "cache_control", marker ])
    | (Some _ | None), json -> json
  in
  `Assoc
    (Message_origin_lowering.anthropic_message_header policy message
     @ [ "content", `List (List.mapi block message.content) ])
;;

let project_tool_references ~config ~tools messages =
  let supports = Provider_config.supports_deferred_tool_loading config in
  let catalog_names =
    List.filter_map
      (fun tool ->
         tool
         |> Yojson.Safe.Util.member "name"
         |> Yojson.Safe.Util.to_string_option)
      tools
  in
  let valid_name name = supports && List.mem name catalog_names in
  let rec project_block = function
    | ToolReference { tool_name } as block -> if valid_name tool_name then Some block else None
    | ToolResult ({ content_blocks = Some blocks; _ } as result) ->
      let blocks = List.filter_map project_block blocks in
      (match blocks with
       | [] -> Some (ToolResult { result with content_blocks = None })
       | _ :: _ -> Some (ToolResult { result with content_blocks = Some blocks }))
    | ToolResult { content_blocks = None; _ } as block -> Some block
    | ( Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | Image _
      | Document _
      | Audio _ ) as block -> Some block
  in
  List.map
    (fun (message : message) ->
       { message with content = List.filter_map project_block message.content })
    messages
;;

type row =
  { message : message
  ; sources : int list
  }

type t =
  { projection : Reasoning_history_projection.t
  ; policy : Message_origin_lowering.policy
  ; rows : row list
  ; prefix : Reasoning_history_projection.prefix_verdict option
  ; expired : lowered
  ; unanswerable : lowered
  }

and lowered =
  { dropped : int
  ; carried : int
  }

let lowered ~before ~after =
  let carried = List.length after in
  { dropped = List.length before - carried; carried }
;;

module Positions = Set.Make (Int)

(* The rows the prefix fold kept, with the content it kept. An emptied
   assistant is absent from the wire, including its header. *)
let folded (verdict : Reasoning_history_projection.prefix_verdict) merged =
  let removed = Positions.of_list verdict.removed_empty_assistant_indices in
  List.filteri (fun position _ -> not (Positions.mem position removed)) merged
  |> List.map2 (fun message row -> { row with message }) verdict.messages
;;

let prefix_verdict ~policy ~tools (config : Provider_config.t) messages =
  match config.kind with
  | Provider_config.Anthropic ->
    Some
      (Reasoning_history_projection.verify_prefix_binding
         ~head:(Anthropic_head.digested ~tools config)
         ~encode_block:content_block_to_json
         ~message_header:(Message_origin_lowering.anthropic_message_header policy)
         messages)
  (* Kimi carries rotation-tolerant reasoning this wire must not
     second-guess. No other provider speaks it. *)
  | Provider_config.Kimi
  | Provider_config.OpenAI_compat
  | Provider_config.Ollama
  | Provider_config.Gemini
  | Provider_config.Glm -> None
;;

let read ~tools config messages =
  let open Result.Syntax in
  let placed result =
    Result.map_error
      (fun error -> Reasoning_history_projection.Invalid_control_lowering error)
      result
  in
  let* projection = project ~tools_present:(tools <> []) config messages in
  let* policy = placed (Message_origin_lowering.policy_for_provider_config config) in
  (* Spent context groups leave before the merge: the wire never carries them
     and the prefix chain hashes what the request sends (#49549). *)
  let known_tools = project_tool_references ~config ~tools projection.messages in
  let current = Message_origin_lowering.drop_expired_turn_scoped_contexts policy known_tools in
  let source =
    let projected = Array.of_list projection.source_indices in
    let current = Array.of_list current.source_indices in
    fun position -> projected.(current.(position))
  in
  let merged =
    Api_common.merge_tool_result_followup_user_messages_with_source_indices current.messages
    |> List.map (fun (message, positions) ->
      { message; sources = List.map source positions })
  in
  let prefix =
    prefix_verdict ~policy ~tools config (List.map (fun row -> row.message) merged)
  in
  let kept =
    match prefix with
    | Some verdict -> folded verdict merged
    | None -> merged
  in
  (* The fold can spend a group the pass above kept: an assistant removal that
     leaves a context row unanswerable. The wire drops what it cannot legally
     carry instead of refusing. A refused request repeats identically on every
     retry and stops the lane (#49549). Real corruption still fails here: a
     context row that is not representable as system text, or one wearing an
     assistant or tool role. *)
  let+ sent =
    placed
      (Message_origin_lowering.project_turn_scoped_contexts
         policy
         (List.map (fun row -> row.message) kept))
  in
  let rows =
    let kept = Array.of_list kept in
    List.map2 (fun message position -> { (kept.(position)) with message })
      sent.messages sent.source_indices
  in
  { projection
  ; policy
  ; rows
  ; prefix
  ; expired = lowered ~before:known_tools ~after:current.messages
  ; unanswerable = lowered ~before:kept ~after:rows
  }
;;

let component = "backend_anthropic"

(* A spent context group leaving the request is an anomaly with a producer
   somewhere upstream. The wire still sends, but the operator reads here that
   it happened, where and how much (#49549). *)
let observe_lowered ~stage { dropped; carried } =
  if dropped > 0
  then
    Diag.info "anthropic" "%s"
      (Yojson.Safe.to_string
         (`Assoc
            [ "event", `String "spent_context_lowered"
            ; "stage", `String stage
            ; "dropped_rows", `Int dropped
            ; "carried_rows", `Int carried
            ]))
;;

let observe ~stream history =
  Reasoning_history_projection.observe ~component ~stream history.projection;
  observe_lowered ~stage:"pre_merge" history.expired;
  Option.iter
    (Reasoning_history_projection.observe_prefix_drops ~component ~stream)
    history.prefix;
  observe_lowered ~stage:"post_fold" history.unanswerable
;;
