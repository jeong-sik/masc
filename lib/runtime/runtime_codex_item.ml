open Runtime_codex_error.Shared_json
open Result.Syntax

(* [MessagePhase] of an agentMessage item (codex-cli 0.163.0,
   [codex app-server generate-json-schema], v2/ItemCompletedNotification.json):
   [commentary] is mid-turn narration that tools or more output may follow,
   [partial_answer] is answer text that more output may follow, and
   [final_answer] is the turn's declared answer. The member is optional and
   nullable; the schema says providers do not send it consistently, so an
   absent or null phase reads as phase unknown and keeps the reading from
   before the member existed. A value the schema does not name is kept whole. *)
type message_phase =
  | Commentary
  | Partial_answer
  | Final_answer
  | Unrecognized_phase of string

let message_phase_of_string = function
  | "commentary" -> Commentary
  | "partial_answer" -> Partial_answer
  | "final_answer" -> Final_answer
  | other -> Unrecognized_phase other
;;

(* What a message can be for the turn's reply. A final answer is the reply.
   Commentary still streams but is never the reply, so a turn whose only
   messages are commentary has none. A partial answer, an absent or null
   phase and an unrecognized one are fallbacks, as every message was before
   the member existed: {!terminal_result} takes the newest fallback when no
   final answer came. *)
type reply_candidacy =
  | Final_reply
  | Fallback_reply
  | Not_a_reply

let reply_candidacy = function
  | Some Final_answer -> Final_reply
  | Some Commentary -> Not_a_reply
  | Some (Partial_answer | Unrecognized_phase _) | None -> Fallback_reply
;;

(* The id and declared phase of an agentMessage item. [item/started] reads
   only these: the message's text is not final until it completes. *)
let agent_message_phase_of_item ~stage item =
  let* fields = assoc_at stage item in
  match List.assoc_opt "type" fields with
  | Some (`String "agentMessage") ->
    let* item_id = optional_string stage "id" fields in
    let* phase = optional_string stage "phase" fields in
    Ok (Some (item_id, Option.map message_phase_of_string phase))
  | Some (`String _) -> Ok None
  | Some _ -> Runtime_codex_error.protocol_error stage "item type must be a string"
  | None -> Runtime_codex_error.protocol_error stage "item is missing type"
;;

type agent_message =
  { message_id : string option
  ; declared_phase : message_phase option
  ; message_text : string
  }

let agent_message_content_of_item ~stage item =
  let* identity = agent_message_phase_of_item ~stage item in
  match identity with
  | None -> Ok None
  | Some (message_id, declared_phase) ->
    let* fields = assoc_at stage item in
    (* The app-server schema requires [text] to be a string, not a non-empty
       string. In particular, a tool-only turn may complete an agent-message
       item with empty text after the tool result has been committed. Such an
       item is valid protocol but is not a visible assistant-message candidate. *)
    let* message_text = Runtime_codex_error.required_string_any stage "text" fields in
    Ok (Some { message_id; declared_phase; message_text })
;;

(* Model items and host-owned dynamic calls do not prove a native effect.
   Every other item remains effect-possible, including protocol additions.
   The installed 0.156.1 ThreadItem schema also names collabAgentToolCall and
   imageGeneration: treating an unmodelled type as model text would authorize
   replay after those actions. Unknown items are observed, not rejected. *)
type item_kind =
  | Command_execution
  | File_change
  | Mcp_tool_call
  | Image_generation_item
  | Sleep
  | Model_item
  | Reasoning_item
  | Compaction_item
  | Dynamic_tool_item
  | Unclassified_item of string

let item_kind_of_item ~stage item =
  let* fields = assoc_at stage item in
  match List.assoc_opt "type" fields with
  | Some (`String "commandExecution") -> Ok Command_execution
  | Some (`String "fileChange") -> Ok File_change
  | Some (`String "mcpToolCall") -> Ok Mcp_tool_call
  | Some (`String "imageGeneration") -> Ok Image_generation_item
  | Some (`String "sleep") -> Ok Sleep
  | Some (`String "contextCompaction") -> Ok Compaction_item
  | Some (`String ("userMessage" | "agentMessage" | "plan")) -> Ok Model_item
  | Some (`String "reasoning") -> Ok Reasoning_item
  | Some (`String "dynamicToolCall") -> Ok Dynamic_tool_item
  | Some (`String kind) -> Ok (Unclassified_item kind)
  | Some _ -> Runtime_codex_error.protocol_error stage "item type must be a string"
  | None -> Runtime_codex_error.protocol_error stage "item is missing type"
;;

let sniff_codex_image_mime bytes =
  let len = String.length bytes in
  if len >= 8
     && bytes.[0] = '\x89'
     && bytes.[1] = 'P'
     && bytes.[2] = 'N'
     && bytes.[3] = 'G'
     && bytes.[4] = '\r'
     && bytes.[5] = '\n'
     && bytes.[6] = '\x1a'
     && bytes.[7] = '\n'
  then Some "image/png"
  else if len >= 3 && bytes.[0] = '\xff' && bytes.[1] = '\xd8' && bytes.[2] = '\xff'
  then Some "image/jpeg"
  else if len >= 12
          && String.sub bytes 0 4 = "RIFF"
          && String.sub bytes 8 4 = "WEBP"
  then Some "image/webp"
  else if len >= 6
          && (String.sub bytes 0 6 = "GIF87a" || String.sub bytes 0 6 = "GIF89a")
  then Some "image/gif"
  else None
;;

let decode_codex_image_payload ?declared_mime raw =
  let trimmed = String.trim raw in
  if trimmed = "" then None
  else
    let mime_from_uri, b64 =
      if String.starts_with ~prefix:"data:" trimmed then
        match String.index_opt trimmed ',' with
        | None -> None, trimmed
        | Some comma ->
          let header = String.sub trimmed 5 (comma - 5) in
          let mime_part =
            match String.index_opt header ';' with
            | Some semi -> String.trim (String.sub header 0 semi)
            | None -> String.trim header
          in
          let payload =
            String.sub trimmed (comma + 1) (String.length trimmed - comma - 1)
          in
          let mime_opt = if mime_part = "" then None else Some mime_part in
          mime_opt, payload
      else None, trimmed
    in
    let compact =
      let buf = Buffer.create (String.length b64) in
      String.iter
        (fun c ->
           match c with
           | ' ' | '\t' | '\n' | '\r' -> ()
           | _ -> Buffer.add_char buf c)
        b64;
      Buffer.contents buf
    in
    match Base64.decode ~pad:false compact with
    | Error (`Msg msg) ->
      Log.Runtime_agent.warn
        "codex app-server: ignoring imageGeneration item with invalid base64 payload: %s"
        msg;
      None
    | Ok data_bytes when String.length data_bytes = 0 -> None
    | Ok data_bytes ->
      let mime_type =
        match sniff_codex_image_mime data_bytes with
        | Some sniffed -> sniffed
        | None ->
          (match mime_from_uri, declared_mime with
           | Some m, _ when String.trim m <> "" -> String.trim m
           | _, Some m when String.trim m <> "" -> String.trim m
           | _ -> "image/png")
      in
      Some (mime_type, data_bytes)
;;

let decode_image_generation_item ?(fallback_idx = 0) (item : Yojson.Safe.t) : Runtime_codex_turn.media_output option =
  match item with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String "imageGeneration") ->
       let item_id =
         match List.assoc_opt "id" fields with
         | Some (`String s) when String.trim s <> "" -> String.trim s
         | _ -> Printf.sprintf "image_generation_%d" fallback_idx
       in
       let declared_mime =
         match
           List.find_map
             (fun k ->
                match List.assoc_opt k fields with
                | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
                | _ -> None)
             [ "mimeType"; "mime_type"; "mediaType"; "media_type" ]
         with
         | Some m -> Some m
         | None ->
           (match List.assoc_opt "outputFormat" fields with
            | Some (`String ("png" | "PNG")) -> Some "image/png"
            | Some (`String ("jpeg" | "jpg" | "JPEG" | "JPG")) -> Some "image/jpeg"
            | Some (`String ("webp" | "WEBP")) -> Some "image/webp"
            | _ -> None)
       in
       let revised_prompt =
         List.find_map
           (fun k ->
              match List.assoc_opt k fields with
              | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
              | _ -> None)
           [ "revisedPrompt"; "revised_prompt" ]
       in
       let raw_payload =
         List.find_map
           (fun k ->
              match List.assoc_opt k fields with
              | Some (`String s) when String.trim s <> "" -> Some s
              | _ -> None)
           [ "result"; "data"; "imageBase64"; "image_base64"; "b64_json" ]
       in
       Option.bind raw_payload (fun raw ->
         Option.map
           (fun (mime_type, data_bytes) ->
              { Runtime_codex_turn.item_id; mime_type; data_bytes; revised_prompt })
           (decode_codex_image_payload ?declared_mime raw))
     | _ -> None)
  | _ -> None
;;

let decode_image_generation_item_for_tests item = decode_image_generation_item item

(* An item the app-server executes outside the model stream: it opens with
   [item/started], may write nothing while it runs, and closes with
   [item/completed] carrying the same [id]. [observation] is [None] for a
   wait the model asked for (the interruptible [clock.sleep] tool, up to
   twelve hours upstream): not a tool effect, so nothing is projected, but the
   wire is silent for the declared duration all the same. *)
type tool_item =
  { call_id : string
  ; observation : Runtime_native_tools.observation option
  }

let tool_item_of_item ~stage item =
  let* kind = item_kind_of_item ~stage item in
  let* fields = assoc_at stage item in
  let tool_item ~observation =
    let* call_id = required_string stage "id" fields in
    Ok (Some { call_id; observation = observation call_id })
  in
  let built_in tool_name call_id =
    Some
      { Runtime_native_tools.identity = Some (Call_id call_id)
      ; tool_name = Some tool_name
      ; origin = Runtime_native_tools.Built_in
      }
  in
  match kind with
  | Command_execution -> tool_item ~observation:(built_in "commandExecution")
  | File_change -> tool_item ~observation:(built_in "fileChange")
  | Mcp_tool_call ->
    (* The item names the server and the tool; the observation keeps both,
       as the Claude Code runtime keeps an MCP tool's own name. *)
    let* server = required_string stage "server" fields in
    let* tool = required_string stage "tool" fields in
    tool_item ~observation:(fun call_id ->
      Some
        { Runtime_native_tools.identity = Some (Call_id call_id)
        ; tool_name = Some (server ^ "/" ^ tool)
        ; origin = Runtime_native_tools.Mcp_wrapper
        })
  | Image_generation_item -> tool_item ~observation:(built_in "imageGeneration")
  | Sleep -> tool_item ~observation:(fun _ -> None)
  | Model_item | Reasoning_item | Compaction_item | Dynamic_tool_item -> Ok None
  | Unclassified_item kind -> tool_item ~observation:(built_in kind)
;;

let active_turn_item ~stage ~thread_id ~turn_id params =
  let* fields = assoc_at stage params in
  let* item_thread_id = required_string stage "threadId" fields in
  let* item_turn_id = required_string stage "turnId" fields in
  if item_thread_id <> thread_id || item_turn_id <> turn_id
  then Runtime_codex_error.protocol_error stage "item identity does not match the active turn"
  else required_member stage "item" fields
;;

let native_completion_of_item ~stage ~kind item =
  let* fields = assoc_at stage item in
  let* outcome = match kind with
    (* [tool_item_of_item] projects an unclassified item as a native tool, so
       the status the provider reports for it is read like a modelled one. *)
    | Command_execution | File_change | Mcp_tool_call | Image_generation_item
    | Unclassified_item _ ->
        (match List.assoc_opt "status" fields with
         | None | Some `Null -> Ok Runtime_native_tools.End_observed
         | Some (`String "completed") -> Ok Runtime_native_tools.Completion_reported
         | Some (`String "failed") -> Ok Runtime_native_tools.Error_reported
         | Some (`String "declined") -> Ok Runtime_native_tools.Decline_reported
         (* Codex reports an interrupted collaboration as a terminal status;
            it did not complete, so it is a failure, not a neutral end. *)
         | Some (`String "interrupted") -> Ok Runtime_native_tools.Error_reported
         | Some (`String status) -> Ok (Runtime_native_tools.Unrecognized_status status)
         | Some _ -> Runtime_codex_error.protocol_error stage "native item status must be a string")
    | Sleep | Model_item | Reasoning_item | Compaction_item | Dynamic_tool_item ->
        Ok Runtime_native_tools.End_observed
  in
  let* exit_code = match kind, List.assoc_opt "exitCode" fields with
    | Command_execution, Some (`Int code) -> Ok (Some code)
    | Command_execution, (None | Some `Null) -> Ok None
    | Command_execution, Some _ -> Runtime_codex_error.protocol_error stage "command exitCode must be an integer or null"
    | (File_change | Mcp_tool_call | Image_generation_item | Sleep | Model_item | Reasoning_item
      | Compaction_item | Dynamic_tool_item | Unclassified_item _), _ -> Ok None
  in
  Ok ({outcome; exit_code} : Runtime_native_tools.completion)
;;

(* The terminal list's newest final answer and newest fallback, whether it
   lists an agent message, and whether it lists one that no [item/completed]
   in [notified] reported: such a message completed at a point this client
   never saw. *)
let messages_of_items ~stage ~notified = function
  | `List items ->
    let rec loop final fallback completed unnotified = function
      | [] -> Ok (final, fallback, completed, unnotified)
      | item :: rest ->
        let* message = agent_message_content_of_item ~stage item in
        (match message with
         | None -> loop final fallback completed unnotified rest
         | Some { message_id; declared_phase; message_text } ->
           let unnotified =
             unnotified
             || (match message_id with
                 | Some item_id -> not (Hashtbl.mem notified item_id)
                 | None -> true)
           in
           if String.trim message_text = ""
           then loop final fallback true unnotified rest
           else (
             match reply_candidacy declared_phase with
             | Final_reply -> loop (Some message_text) fallback true unnotified rest
             | Fallback_reply -> loop final (Some message_text) true unnotified rest
             | Not_a_reply -> loop final fallback true unnotified rest))
    in
    loop None None false false items
  | _ -> Runtime_codex_error.protocol_error stage "turn items must be an array"
;;
