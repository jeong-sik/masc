open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_chat_history_page_path ~keeper ?limit ?cursor () =
  let base =
    Printf.sprintf "/api/v1/keepers/%s/chat/history/page"
      (percent_encode keeper)
  in
  let params =
    (match limit with
    | None -> []
    | Some n -> [ Printf.sprintf "limit=%d" (max 1 n) ])
    @
    match cursor with
    | None -> []
    | Some c -> [ "cursor=" ^ percent_encode c ]
  in
  match params with
  | [] -> base
  | _ -> base ^ "?" ^ String.concat "&" params

type connector_location = {
  server_name : string option;
  channel_name : string option;
}

type chat_surface =
  | Surface_dashboard
  | Surface_agent
  | Surface_broadcast
  | Surface_discord of {
      reply_origin : Wire_discord_reply.origin option;
      location : connector_location;
    }
  | Surface_slack of connector_location
  | Surface_telegram of connector_location
  | Surface_webhook
  | Surface_gate of {
      label : string;
      location : connector_location;
    }

type chat_peer =
  | Peer_keeper of string
  | Peer_external of string
  | Peer_agent_session of string
  | Peer_unresolved of string option

type approval_step = {
  tool_name : string option;
  held_tool : string option;
  phase : Keeper_approval_lifecycle.approval_lifecycle_phase;
  decided_by : Keeper_approval_lifecycle.decision_source option;
  call_summary : string option;
}

type chat_role =
  | Role_user
  | Role_peer of {
      peer : chat_peer;
      surface : chat_surface option;
    }
  | Role_assistant
  | Role_system
  | Role_approval of approval_step
  | Role_tool
  | Role_request_failure

type history_thinking =
  | Thinking_visible of string
  | Thinking_redacted
  | Thinking_partial of string

type retained_image = {
  media_path : string;
  caption : string option;
  mime_type : string option;
  attachment_id : string option;
  width : int option;
  height : int option;
  bytes : int option;
  filename : string option;
  kind : Wire_attachment.kind;
}

let retained_image_of_attachment ?caption (a : Wire_attachment.t) =
  let caption =
    match caption with
    | Some c when not (String.equal (String.trim c) "") -> Some c
    | Some _ | None -> a.filename
  in
  {
    media_path = a.url;
    caption;
    mime_type = Some a.mime_type;
    attachment_id = Some a.attachment_id;
    width = a.width;
    height = a.height;
    bytes = if a.bytes > 0 then Some a.bytes else None;
    filename = a.filename;
    kind = a.kind;
  }

type trace_tool_status =
  | Trace_tool_pending
  | Trace_tool_ok
  | Trace_tool_err

type trace_tool_step = {
  name : string;
  tool_call_id : string option;
  execution_id : string option;
  status : trace_tool_status option;
  dur : string option;
  args : string option;
  result : string option;
}

type tool_step_meta = {
  status : trace_tool_status option;
  dur : string option;
  result : string option;
}

type chat_message = {
  id : string;
  role : chat_role;
  content : string;
  ts_unix : float;
  turn_ref : string option;
  model_used : string option;
  tool_call_id : string option;
  tool_call_name : string option;
  execution_id : string option;
  provenance : Keeper_chat_delivery_identity.delivery_provenance option;
  failure_kind : string option;
  thinking : history_thinking option;
  retained_images : retained_image list;
  tool_meta : tool_step_meta option;
  trace_tools : trace_tool_step list;
}

type chat_history_page = {
  messages : chat_message list;
  has_more : bool;
  next_cursor : string option;
}

let decode_connector_location json =
  let* server_name = optional_nonblank_string json "server_name" in
  let* channel_name = optional_nonblank_string json "channel_name" in
  Ok { server_name; channel_name }

(* The server's closed [Surface_ref.t] vocabulary; it rejects an unknown kind
   the same way. *)
let decode_chat_surface ~message json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "dashboard" -> Ok Surface_dashboard
  | "agent" -> Ok Surface_agent
  | "broadcast" -> Ok Surface_broadcast
  | "discord" ->
      let* location = decode_connector_location json in
      Ok
        (Surface_discord
           {
             reply_origin = Wire_discord_reply.decode_origin ~message ~surface:json;
             location;
           })
  | "slack" ->
      let* location = decode_connector_location json in
      Ok (Surface_slack location)
  | "webhook" -> Ok Surface_webhook
  | "gate" ->
      let* label = required_nonblank_string json "label" in
      let* location = decode_connector_location json in
      if String.equal label "telegram" then Ok (Surface_telegram location)
      else Ok (Surface_gate { label; location })
  | other -> Error (Printf.sprintf "unknown surface kind value %S" other)

type speaker_authority =
  | Authority_owner
  | Authority_keeper
  | Authority_external
  | Authority_agent_session

(* The server writes [Keeper_chat_store.speaker_authority] as these four
   labels. *)
let speaker_authority_of_string = function
  | "owner" -> Some Authority_owner
  | "keeper" -> Some Authority_keeper
  | "external" -> Some Authority_external
  | "agent_session" -> Some Authority_agent_session
  | _ -> None

(* Every Keeper input is a [user] row: the operator's, another Keeper's
   message or broadcast, a connector author's, an agent session's. Only
   [speaker_authority] says which, so a row without it is unresolved rather
   than the operator's. *)
let decode_user_role json =
  let* authority =
    decode_optional_enum ~field:"speaker_authority" speaker_authority_of_string
      json
  in
  let* speaker_id = optional_nonblank_string json "speaker_id" in
  let* speaker_name = optional_nonblank_string json "speaker_name" in
  let name = match speaker_name with Some _ -> speaker_name | None -> speaker_id in
  let peer_role peer =
    let* surface_json = optional_object_field json "surface" in
    let* surface =
      match surface_json with
      | None -> Ok None
      | Some s -> Result.map Option.some (decode_chat_surface ~message:json s)
    in
    Ok (Role_peer { peer; surface })
  in
  match authority, name with
  | Some Authority_owner, (Some _ | None) -> Ok Role_user
  | Some Authority_keeper, Some n -> peer_role (Peer_keeper n)
  | Some Authority_external, Some n -> peer_role (Peer_external n)
  | Some Authority_agent_session, Some n -> peer_role (Peer_agent_session n)
  | ( Some (Authority_keeper | Authority_external | Authority_agent_session)
    | None ),
    (Some _ | None) ->
      peer_role (Peer_unresolved speaker_id)

(* The server writes one [system] row for each step of an approval. Its text is
   empty and the step is in [approval_lifecycle]. *)
let decode_system_role json =
  let* step = optional_object_field json "approval_lifecycle" in
  match step with
  | None -> Ok Role_system
  | Some step ->
      let* phase =
        decode_enum ~field:"phase"
          Keeper_approval_lifecycle.approval_lifecycle_phase_of_label step
      in
      let* decided_by =
        decode_optional_enum ~field:"decided_by"
          Keeper_approval_lifecycle.decision_source_of_string step
      in
      let* tool_name = optional_nonblank_string step "tool_name" in
      let* held_tool = optional_nonblank_string step "held_tool" in
      let* call_summary = optional_nonblank_string step "call_summary" in
      Ok (Role_approval { tool_name; held_tool; phase; decided_by; call_summary })

let decode_chat_role json =
  let* raw = required_string_field json "role" in
  match raw with
  | "operator" -> Ok Role_user
  | "user" -> decode_user_role json
  | "assistant" | "keeper" -> Ok Role_assistant
  | "system" -> decode_system_role json
  | "tool" -> Ok Role_tool
  | "request_failure" -> Ok Role_request_failure
  | other -> Error (Printf.sprintf "unknown role value %S" other)

let extract_history_thinking (json : Yojson.Safe.t) : history_thinking option =
  let nonblank_opt = function
    | Some (`String s) ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed
    | Some _ | None -> None
  in
  let push_unique rev_acc s =
    if List.exists (String.equal s) rev_acc then rev_acc else s :: rev_acc
  in
  match json with
  | `Assoc fields ->
      let rev_parts = ref [] in
      let redacted = ref false in
      let push s = rev_parts := push_unique !rev_parts s in
      (match nonblank_opt (List.assoc_opt "thinking" fields) with
      | Some s -> push s
      | None -> (
          match nonblank_opt (List.assoc_opt "reasoning" fields) with
          | Some s -> push s
          | None -> (
              match nonblank_opt (List.assoc_opt "reasoning_content" fields) with
              | Some s -> push s
              | None -> ())));
      (match List.assoc_opt "blocks" fields with
      | Some (`List blocks) ->
          List.iter
            (function
              | `Assoc bfields -> (
                  match List.assoc_opt "t" bfields with
                  | Some (`String "thinking") -> (
                      match List.assoc_opt "redacted" bfields with
                      | Some (`Bool true) -> redacted := true
                      | Some (`Bool false) | None -> (
                          match nonblank_opt (List.assoc_opt "content" bfields) with
                          | Some s -> push s
                          | None -> ())
                      | Some _ -> ())
                  | Some (`String "trace") -> (
                      match List.assoc_opt "trace" bfields with
                      | Some (`List steps) ->
                          List.iter
                            (function
                              | `Assoc sfields -> (
                                  match List.assoc_opt "kind" sfields with
                                  | Some (`String "think") -> (
                                      match List.assoc_opt "content_withheld" sfields with
                                      | Some (`Bool true) -> redacted := true
                                      | Some (`Bool false) | None -> (
                                          match nonblank_opt (List.assoc_opt "text" sfields) with
                                          | Some s -> push s
                                          | None -> ())
                                      | Some _ -> ())
                                  | Some (`String "reason") -> (
                                      match
                                        nonblank_opt (List.assoc_opt "text" sfields),
                                        nonblank_opt (List.assoc_opt "detail" sfields)
                                      with
                                      | Some t, Some d -> push (t ^ "\n" ^ d)
                                      | Some t, None -> push t
                                      | None, Some d -> push d
                                      | None, None -> ())
                                  | Some _ | None -> ())
                              | _ -> ())
                            steps
                      | Some _ | None -> ())
                  | Some _ | None -> ())
              | _ -> ())
            blocks
      | Some _ | None -> ());
      (match List.rev !rev_parts with
      | [] -> if !redacted then Some Thinking_redacted else None
      | xs ->
          let joined = String.concat "\n\n" xs in
          if !redacted then Some (Thinking_partial joined)
          else Some (Thinking_visible joined))
  | _ -> None

let is_valid_media_or_attachment_path path =
  match Wire_attachment.served_path path with
  | Some (Wire_attachment.Attachment_id id) -> not (String.equal id "")
  | Some (Wire_attachment.Media_token token) ->
      Wire_common.is_lowercase_sha256_hex token
      || String.starts_with ~prefix:"att_" token
  | None -> false

let decode_retained_images json =
  let seen = Hashtbl.create 8 in
  let rev_acc = ref [] in
  let add (img : retained_image) =
    let key =
      match img.attachment_id with
      | Some id when not (String.equal id "") -> "id:" ^ id
      | Some _ | None -> "url:" ^ img.media_path
    in
    if not (Hashtbl.mem seen key) then begin
      Hashtbl.replace seen key ();
      rev_acc := img :: !rev_acc
    end
  in
  (* 1. Top-level canonical attachments[] (user, tool, assistant rows). *)
  (match member "attachments" json with
   | `List items ->
       List.iter
         (fun item ->
           match Wire_attachment.decode_attachment_ref item with
           | Ok att when is_valid_media_or_attachment_path att.url ->
               add (retained_image_of_attachment att)
           | Ok _ | Error _ -> ())
         items
   | _ -> ());
  (* 2. Structured blocks[] (t = "attachment" or t = "image"). *)
  (match member "blocks" json with
   | `List blocks ->
       List.iter
         (fun block ->
           match member "t" block with
           | `String "attachment" -> (
               match Wire_attachment.decode_attachment_ref block with
               | Ok att when is_valid_media_or_attachment_path att.url ->
                   let caption =
                     match member "cap" block with
                     | `String cap when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _ -> None
                   in
                   add (retained_image_of_attachment ?caption att)
               | Ok _ | Error _ -> ())
           | `String "image" -> (
               let path_opt =
                 match member "src" block, member "url" block with
                 | `String s, _ when is_valid_media_or_attachment_path s -> Some s
                 | _, `String u when is_valid_media_or_attachment_path u -> Some u
                 | _ -> (
                     match member "attachment_id" block with
                     | `String id when not (String.equal (String.trim id) "") ->
                         Some (Wire_attachment.attachment_path id)
                     | _ -> None)
               in
               match path_opt with
               | None -> ()
               | Some media_path ->
                   let caption =
                     match member "cap" block, member "caption" block with
                     | `String cap, _ when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _, `String cap when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _ -> None
                   in
                   let mime_type =
                     match member "mimeType" block, member "mime_type" block with
                     | `String m, _ when not (String.equal (String.trim m) "") ->
                         Some (String.trim m)
                     | _, `String m when not (String.equal (String.trim m) "") ->
                         Some (String.trim m)
                     | _ -> None
                   in
                   let attachment_id =
                     match member "attachment_id" block, member "id" block with
                     | `String id, _ when not (String.equal (String.trim id) "") ->
                         Some (String.trim id)
                     | _, `String id when not (String.equal (String.trim id) "") ->
                         Some (String.trim id)
                     | _ -> None
                   in
                   let opt_int k =
                     match member k block with `Int n when n > 0 -> Some n | _ -> None
                   in
                   let filename =
                     match member "filename" block with
                     | `String f when not (String.equal (String.trim f) "") ->
                         Some (String.trim f)
                     | _ -> None
                   in
                   add
                     {
                       media_path;
                       caption;
                       mime_type;
                       attachment_id;
                       width = opt_int "width";
                       height = opt_int "height";
                       bytes = opt_int "bytes";
                       filename;
                       kind = Wire_attachment.Kind_image;
                     })
           | _ -> ())
         blocks
   | _ -> ());
  List.rev !rev_acc

let trace_tool_status_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "pending" -> Some Trace_tool_pending
  | "ok" -> Some Trace_tool_ok
  | "err" | "error" -> Some Trace_tool_err
  | _ -> None

let extract_trace_tools (json : Yojson.Safe.t) : trace_tool_step list =
  let nonblank_opt = function
    | Some (`String s) ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed
    | Some _ | None -> None
  in
  let payload_opt = function
    | None | Some `Null -> None
    | Some (`String s) ->
        if String.equal (String.trim s) "" then None else Some s
    | Some other -> Some (Yojson.Safe.to_string other)
  in
  let first_some a b = match a with Some _ as x -> x | None -> b in
  match json with
  | `Assoc fields -> (
      match List.assoc_opt "blocks" fields with
      | Some (`List blocks) ->
          let rev_steps = ref [] in
          List.iter
            (function
              | `Assoc bfields -> (
                  match List.assoc_opt "t" bfields with
                  | Some (`String "trace") -> (
                      match List.assoc_opt "trace" bfields with
                      | Some (`List steps) ->
                          List.iter
                            (function
                              | `Assoc sfields -> (
                                  match List.assoc_opt "kind" sfields with
                                  | Some (`String "tool") -> (
                                      match nonblank_opt (List.assoc_opt "name" sfields) with
                                      | None -> ()
                                      | Some name ->
                                          let tool_call_id =
                                            first_some
                                              (nonblank_opt (List.assoc_opt "tool_call_id" sfields))
                                              (nonblank_opt (List.assoc_opt "toolCallId" sfields))
                                          in
                                          let execution_id =
                                            first_some
                                              (nonblank_opt (List.assoc_opt "execution_id" sfields))
                                              (nonblank_opt (List.assoc_opt "executionId" sfields))
                                          in
                                          let status =
                                            Option.bind
                                              (nonblank_opt (List.assoc_opt "status" sfields))
                                              trace_tool_status_of_string
                                          in
                                          let dur = nonblank_opt (List.assoc_opt "dur" sfields) in
                                          let args = payload_opt (List.assoc_opt "args" sfields) in
                                          let result = payload_opt (List.assoc_opt "result" sfields) in
                                          rev_steps :=
                                            {
                                              name;
                                              tool_call_id;
                                              execution_id;
                                              status;
                                              dur;
                                              args;
                                              result;
                                            }
                                            :: !rev_steps)
                                  | Some _ | None -> ())
                              | _ -> ())
                            steps
                      | Some _ | None -> ())
                  | Some _ | None -> ())
              | _ -> ())
            blocks;
          List.rev !rev_steps
      | Some _ | None -> [])
  | _ -> []

let reconcile_history_trace_tools (messages : chat_message list) : chat_message list =
  let first_some a b = match a with Some _ as x -> x | None -> b in
  let merge_status a b =
    match (a, b) with
    | ( Some Trace_tool_ok
      , (Some (Trace_tool_ok | Trace_tool_err | Trace_tool_pending) | None) ) ->
        Some Trace_tool_ok
    | ( Some Trace_tool_err
      , (Some (Trace_tool_ok | Trace_tool_err | Trace_tool_pending) | None) ) ->
        Some Trace_tool_err
    | (Some Trace_tool_pending | None), Some Trace_tool_ok ->
        Some Trace_tool_ok
    | (Some Trace_tool_pending | None), Some Trace_tool_err ->
        Some Trace_tool_err
    | Some Trace_tool_pending, (Some Trace_tool_pending | None)
    | None, Some Trace_tool_pending ->
        Some Trace_tool_pending
    | None, None -> None
  in
  let merge_step (a : trace_tool_step) (b : trace_tool_step) : trace_tool_step =
    {
      name = if String.equal (String.trim a.name) "" then b.name else a.name;
      tool_call_id = first_some a.tool_call_id b.tool_call_id;
      execution_id = first_some a.execution_id b.execution_id;
      status = merge_status a.status b.status;
      dur = first_some a.dur b.dur;
      args = first_some a.args b.args;
      result = first_some a.result b.result;
    }
  in
  let role_tool_eids : (string, unit) Hashtbl.t = Hashtbl.create 16 in
  let trace_by_eid : (string, trace_tool_step) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (msg : chat_message) ->
      (match msg.role, msg.execution_id with
      | Role_tool, Some eid -> Hashtbl.replace role_tool_eids eid ()
      | ( Role_tool
        | Role_user
        | Role_peer _
        | Role_assistant
        | Role_system
        | Role_approval _
        | Role_request_failure )
        , (Some _ | None) ->
          ());
      List.iter
        (fun (step : trace_tool_step) ->
          match step.execution_id with
          | None -> ()
          | Some eid ->
              let merged =
                match Hashtbl.find_opt trace_by_eid eid with
                | Some prev -> merge_step prev step
                | None -> step
              in
              Hashtbl.replace trace_by_eid eid merged)
        msg.trace_tools)
    messages;
  let emitted_trace_eids : (string, unit) Hashtbl.t = Hashtbl.create 16 in
  let filter_trace_steps steps =
    List.filter_map
      (fun (step : trace_tool_step) ->
        match step.execution_id with
        | None -> Some step
        | Some eid ->
            if Hashtbl.mem role_tool_eids eid || Hashtbl.mem emitted_trace_eids eid then
              None
            else begin
              Hashtbl.replace emitted_trace_eids eid ();
              Some (Option.value ~default:step (Hashtbl.find_opt trace_by_eid eid))
            end)
      steps
  in
  List.map
    (fun (msg : chat_message) ->
      match msg.role with
      | Role_tool ->
          let enriched =
            match Option.bind msg.execution_id (Hashtbl.find_opt trace_by_eid) with
            | None -> msg
            | Some step ->
                let tool_call_name =
                  first_some msg.tool_call_name
                    (if String.equal (String.trim step.name) "" then None
                     else Some step.name)
                in
                let tool_call_id = first_some msg.tool_call_id step.tool_call_id in
                let content =
                  if String.equal (String.trim msg.content) "" then
                    Option.value ~default:"" step.args
                  else msg.content
                in
                let tool_meta =
                  let prev_status, prev_dur, prev_result =
                    match msg.tool_meta with
                    | Some m -> (m.status, m.dur, m.result)
                    | None -> (None, None, None)
                  in
                  let status = first_some prev_status step.status in
                  let dur = first_some prev_dur step.dur in
                  let result = first_some prev_result step.result in
                  if Option.is_some status || Option.is_some dur || Option.is_some result
                  then Some { status; dur; result }
                  else None
                in
                { msg with tool_call_name; tool_call_id; content; tool_meta }
          in
          { enriched with trace_tools = filter_trace_steps enriched.trace_tools }
      | Role_user | Role_peer _ | Role_assistant | Role_system | Role_approval _
      | Role_request_failure ->
          { msg with trace_tools = filter_trace_steps msg.trace_tools })
    messages

let decode_chat_message json =
  let* id = required_nonblank_string json "id" in
  let* role = decode_chat_role json in
  let* content = required_string_field json "content" in
  let* ts_unix = required_finite_float json "ts" in
  let* turn_ref = optional_nonblank_string json "turn_ref" in
  let* model_used = optional_nonblank_string json "model_used" in
  let* tool_call_id = optional_nonblank_string json "tool_call_id" in
  let* tool_call_name = optional_nonblank_string json "tool_call_name" in
  let* execution_id = optional_nonblank_string json "execution_id" in
  let* provenance =
    match json with
    | `Assoc fields -> Keeper_chat_delivery_identity.delivery_provenance_of_fields fields
    | value -> field_type_error "chat message" "an object" value
  in
  let* failure_kind = optional_nonblank_string json "failure_kind" in
  let thinking = extract_history_thinking json in
  let trace_tools = extract_trace_tools json in
  Ok
    {
      id;
      role;
      content;
      ts_unix;
      turn_ref;
      model_used;
      tool_call_id;
      tool_call_name;
      execution_id;
      provenance;
      failure_kind;
      thinking;
      retained_images = decode_retained_images json;
      tool_meta = None;
      trace_tools;
    }

let decode_chat_history = function
  | `List items ->
      let* messages = decode_list "chat_history" decode_chat_message items in
      Ok (reconcile_history_trace_tools messages)
  | bad -> field_type_error "chat_history" "a JSON array" bad

let decode_chat_history_page json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "messages" in
  let* raw_messages = decode_list "messages" decode_chat_message items in
  let messages = reconcile_history_trace_tools raw_messages in
  let* has_more = required_bool_field body "has_more" in
  let* next_cursor = optional_nonblank_string body "next_cursor" in
  Ok { messages; has_more; next_cursor }

let operation_slot (row : chat_message) =
  let open Keeper_chat_delivery_identity in
  match row.provenance with
  | Some { delivery_key = Operation id; transcript_slot } ->
      Some (Request_id.to_string id, transcript_slot)
  | Some { delivery_key = (Operation_checkpoint _ | Operation_native _
                         | Workspace_message _ | Connector_message _ | Approval_lifecycle _
                         | Autonomous_turn _ | Operator_reply _); _ } | None -> None

let accepted_input_operation row =
  match operation_slot row with
  | Some (id, slot) when row.role = Role_user &&
      Keeper_chat_delivery_identity.transcript_slot_equal slot Accepted_user -> Some id
  | None | Some _ -> None

let terminal_operation row =
  let open Keeper_chat_delivery_identity in
  match operation_slot row with
  | Some (id, slot) when
      ((row.role = Role_assistant || row.role = Role_request_failure)
         && transcript_slot_equal slot Terminal_result) ||
      (row.role = Role_request_failure && transcript_slot_equal slot Settled_failure) ->
      Some id
  | None | Some _ -> None

let waiting_words_operation (row : chat_message) =
  let open Keeper_chat_delivery_identity in
  match row.provenance with
  | Some { delivery_key = Operation_native { operation_id; continuation_id = _ }; transcript_slot } ->
      if row.role = Role_assistant && transcript_slot_equal transcript_slot Terminal_result
      then Some (Request_id.to_string operation_id)
      else None
  | Some { delivery_key = (Operation _ | Operation_checkpoint _
                         | Workspace_message _ | Connector_message _ | Approval_lifecycle _
                         | Autonomous_turn _ | Operator_reply _); _ } | None -> None

let tool_operation (row : chat_message) =
  let open Keeper_chat_delivery_identity in
  match row.provenance with
  | Some { delivery_key; transcript_slot = (Tool_call _ | Tool_delivery _) } -> (
      match delivery_key with
      | Operation id
      | Operation_checkpoint { operation_id = id; _ }
      | Operation_native { operation_id = id; _ } ->
          Some (Request_id.to_string id)
      | Workspace_message _ | Connector_message _
      | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ ->
          None)
  | Some { transcript_slot = (Accepted_user | Terminal_result | Settled_failure
                            | Approval_request | Approval_resolution | Approval_replay
                            | Approval_replay_correction | Approval_continuation
                            | Autonomous_input_binding _); _ }
  | None ->
      None
