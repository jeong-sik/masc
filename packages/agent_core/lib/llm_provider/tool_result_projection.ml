open Types
module Id_map = Map.Make (String)

type error =
  | Duplicate_tool_use_id of
      { tool_use_id : string
      ; tool_name : string
      }
  | Conflicting_tool_use_id of
      { tool_use_id : string
      ; first_name : string
      ; conflicting_name : string
      }
  | Duplicate_tool_result_id of { tool_use_id : string }
  | Missing_tool_use_id of { tool_use_id : string }
  | Invalid_tool_use_role of
      { tool_use_id : string
      ; role : Types.role
      }
  | Invalid_tool_result_role of
      { tool_use_id : string
      ; role : Types.role
      }

type active_batch =
  { remaining : string Id_map.t
  ; consumed : string Id_map.t
  }

type 'media occurrence =
  { original : 'media Types.message_with
  ; content : ('media Types.content_block_with * string option) list
  }

type 'media projection = 'media occurrence list
type t = Types.media_source projection
type resolved_message = Types.media_source occurrence

let error_to_string = function
  | Duplicate_tool_use_id { tool_use_id; tool_name } ->
    Printf.sprintf
      "duplicate ToolUse identity %S for name %S in one assistant batch"
      tool_use_id
      tool_name
  | Conflicting_tool_use_id { tool_use_id; first_name; conflicting_name } ->
    Printf.sprintf
      "conflicting ToolUse identity %S names %S and %S in one assistant batch"
      tool_use_id
      first_name
      conflicting_name
  | Duplicate_tool_result_id { tool_use_id } ->
    Printf.sprintf "duplicate ToolResult identity %S in one active tool batch" tool_use_id
  | Missing_tool_use_id { tool_use_id } ->
    Printf.sprintf
      "ToolResult identity %S has no matching ToolUse in the active assistant batch"
      tool_use_id
  | Invalid_tool_use_role { tool_use_id; role } ->
    Printf.sprintf
      "ToolUse identity %S must use role assistant, got role %s"
      tool_use_id
      (Types.role_to_string role)
  | Invalid_tool_result_role { tool_use_id; role } ->
    Printf.sprintf
      "ToolResult identity %S must use role tool, got role %s"
      tool_use_id
      (Types.role_to_string role)
;;

let assistant_message_content blocks =
  let rec loop names resolved = function
    | [] ->
      let batch =
        if Id_map.is_empty names
        then None
        else Some { remaining = names; consumed = Id_map.empty }
      in
      Ok (batch, List.rev resolved)
    | (ToolUse { id; name; _ } as block) :: rest ->
      (match Id_map.find_opt id names with
       | None -> loop (Id_map.add id name names) ((block, None) :: resolved) rest
       | Some first_name when String.equal first_name name ->
         Error (Duplicate_tool_use_id { tool_use_id = id; tool_name = name })
       | Some first_name ->
         Error
           (Conflicting_tool_use_id
              { tool_use_id = id; first_name; conflicting_name = name }))
    | (ToolResult { tool_use_id; _ } as _block) :: _ ->
      Error (Invalid_tool_result_role { tool_use_id; role = Assistant })
    | ToolReference { tool_name } :: _ ->
      Error (Invalid_tool_result_role { tool_use_id = tool_name; role = Assistant })
    | (( Text _
       | Thinking _
       | ReasoningDetails _
       | RedactedThinking _
       | Image _
       | Document _
       | Audio _ ) as block)
      :: rest -> loop names ((block, None) :: resolved) rest
  in
  loop Id_map.empty [] blocks
;;

let plain_message_content ~role blocks =
  let rec loop resolved = function
    | [] -> Ok (List.rev resolved)
    | ToolUse { id; _ } :: _ -> Error (Invalid_tool_use_role { tool_use_id = id; role })
    | ToolResult { tool_use_id; _ } :: _ ->
      Error (Invalid_tool_result_role { tool_use_id; role })
    | ToolReference { tool_name } :: _ ->
      Error (Invalid_tool_result_role { tool_use_id = tool_name; role })
    | (( Text _
       | Thinking _
       | ReasoningDetails _
       | RedactedThinking _
       | Image _
       | Document _
       | Audio _ ) as block)
      :: rest -> loop ((block, None) :: resolved) rest
  in
  loop [] blocks
;;

let tool_message_content active blocks =
  let rec loop active saw_result resolved = function
    | [] -> Ok ((if saw_result then active else None), List.rev resolved)
    | ToolUse { id; _ } :: _ ->
      Error (Invalid_tool_use_role { tool_use_id = id; role = Tool })
    | ToolReference { tool_name } :: _ ->
      Error (Invalid_tool_result_role { tool_use_id = tool_name; role = Tool })
    | (ToolResult { tool_use_id; _ } as block) :: rest ->
      (match active with
       | None -> Error (Missing_tool_use_id { tool_use_id })
       | Some batch ->
         (match Id_map.find_opt tool_use_id batch.remaining with
          | Some tool_name ->
            let active =
              Some
                { remaining = Id_map.remove tool_use_id batch.remaining
                ; consumed = Id_map.add tool_use_id tool_name batch.consumed
                }
            in
            loop active true ((block, Some tool_name) :: resolved) rest
          | None ->
            if Id_map.mem tool_use_id batch.consumed
            then Error (Duplicate_tool_result_id { tool_use_id })
            else Error (Missing_tool_use_id { tool_use_id })))
    | (( Text _
       | Thinking _
       | ReasoningDetails _
       | RedactedThinking _
       | Image _
       | Document _
       | Audio _ ) as block)
      :: rest -> loop active saw_result ((block, None) :: resolved) rest
  in
  loop active false [] blocks
;;

let of_messages messages =
  (* Active correlation state is a persistent map scoped to one canonical
     assistant ToolUse occurrence batch. The returned projection is immutable;
     no provider serializer owns a cursor or scans backward through history. *)
  let rec loop active resolved = function
    | [] -> Ok (List.rev resolved)
    | (message : _ Types.message_with) :: rest ->
      let next =
        match message.role with
        | Assistant ->
          Result.map
            (fun (active, content) -> active, { original = message; content })
            (assistant_message_content message.content)
        | Tool ->
          Result.map
            (fun (active, content) -> active, { original = message; content })
            (tool_message_content active message.content)
        | User | System ->
          Result.map
            (fun content -> None, { original = message; content })
            (plain_message_content ~role:message.role message.content)
      in
      (match next with
       | Error _ as error -> error
       | Ok (active, message) -> loop active (message :: resolved) rest)
  in
  loop None [] messages
;;

let messages projection = projection
let original_message resolved = resolved.original
let content resolved = resolved.content

let result_label tool_use_id outcome =
  Text
    ("Media from tool result "
     ^ Yojson.Safe.to_string
         (`Assoc [ "tool_use_id", `String tool_use_id
                 ; "is_error", `Bool (tool_result_outcome_is_error outcome) ]))
;;

let rec media_parts = function
  | (Text _ | Image _ | Document _ | Audio _) as block -> [ block ]
  | ToolResult { tool_use_id; outcome; content_blocks = Some blocks; _ } ->
    result_label tool_use_id outcome :: List.concat_map media_parts blocks
  | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
    | ToolReference _ | ToolResult { content_blocks = None; _ }) as block ->
    [ Text (Yojson.Safe.to_string (Api_common.content_block_to_json block)) ]
;;

type expansion = Original_slots | Added_media

let project_image_followups messages =
  let flush pending reversed expansion =
    match pending with
    | [] -> reversed, expansion
    | _ ->
      { origin = Types.Tool_result_followup; role = User; content = List.rev pending; name = None
      ; tool_call_id = None; metadata = [] } :: reversed, Added_media
  in
  let rec loop reversed pending expansion = function
    | [] ->
      let reversed, expansion = flush pending reversed expansion in
      List.rev reversed, expansion
    | ({ role = Tool; _ } as message) :: rest ->
      let content, pending =
        List.fold_left
          (fun (content, pending) block ->
             match block with
             | ToolResult { tool_use_id; content = summary; outcome; json
                          ; content_blocks = Some blocks }
               when content_has_image blocks ->
               let followup = result_label tool_use_id outcome :: List.concat_map media_parts blocks in
               (ToolResult { tool_use_id; content = summary; outcome; json; content_blocks = None } :: content,
                List.rev_append followup pending)
             | ( Text _
               | Thinking _
               | ReasoningDetails _
               | RedactedThinking _
               | ToolUse _
               | ToolReference _
               | ToolResult _
               | Image _
               | Document _
               | Audio _ ) as block -> block :: content, pending)
          ([], pending) message.content
      in
      loop ({ message with content = List.rev content } :: reversed) pending expansion rest
    | ({ role = System | User | Assistant; _ } as message) :: rest ->
      let reversed, expansion = flush pending reversed expansion in
      loop (message :: reversed) [] expansion rest
  in
  loop [] [] Original_slots messages
;;

let with_image_followups messages =
  fst (project_image_followups messages)
;;
