type user_media_block = Keeper_multimodal_input.user_media_block = {
  attachment_id : string;
  name : string;
  mime_type : string;
  size : int option;
}

type user_image_reference = Keeper_multimodal_input.user_image_reference = {
  value : string;
  mime_type : string option;
}

type user_image_source = Keeper_multimodal_input.user_image_source =
  | Attached of user_media_block
  | Url_ref of user_image_reference
  | File_id_ref of user_image_reference

type user_input_block = Keeper_multimodal_input.user_input_block =
  | User_text of string
  | User_image of user_image_source
  | User_document of user_media_block
  | User_audio of user_media_block
  | User_attachment of user_media_block

type admission_intent = Queue_only | Interactive of {
  control_token : string; target : Keeper_owner_registry.interactive_target option }

type request_sender =
  | Route_speaker
  | Sender_keeper of Keeper_identity.Keeper_id.t
  | Agent_session of string

type keeper_chat_stream_request = {
  admission_intent : admission_intent;
  request_id : Keeper_owner.Chat_operation.Operation_id.t;
  name : string;
  message : string;
  user_blocks : user_input_block list;
  turn_instructions : string option;
  surface_context : Yojson.Safe.t option;
  channel : string;
  channel_user_id : string;
  channel_user_name : string;
  channel_workspace_id : string;
  sender : request_sender;
  attachments : Keeper_chat_store.attachment list;
  direct_message : Keeper_invocation_contract.direct_message;
  since_seq : Server_keeper_chat_replay.resume;
      (** Where a re-POST of the same [request_id] asks the replay to start:
          at the journal seq of the last frame the client received, that
          event included, or the whole turn — which is also what an absent
          field, a first submit, says. When the owner already holds the
          operation the handler replays the journal from there before the
          live sink attaches. *)
}

let keeper_chat_stream_error_json message =
  `Assoc
    [
      ( "error",
        `Assoc [ ("message", `String message) ] );
    ]

(* Co-view context formatting is owned by the single SSOT
   [Keeper_turn.surface_context_to_instructions], shared with the
   masc_keeper_msg MCP tool path so the HTTP copilot route and the tool path
   cannot drift (and so both accept the dashboard's `List of {k,v} fields
   shape). [format_surface_context] keeps the string-returning shape that
   [turn_instructions_for_request] consumes. *)
let surface_context_to_instructions = Keeper_turn.surface_context_to_instructions

let format_surface_context ctx =
  (* NDT-OK: sound-partial; the shared formatter returns [None] for absent
     co-view instructions, while this HTTP helper preserves its legacy
     string-returning boundary for [turn_instructions_for_request]. *)
  Option.value ~default:"" (surface_context_to_instructions ctx)

let has_connector_context (payload : keeper_chat_stream_request) =
  payload.channel <> "" && payload.channel_workspace_id <> ""

let has_external_speaker (payload : keeper_chat_stream_request) =
  String.trim payload.channel_user_id <> ""

let gate_address_of_request payload =
  let field key value =
    let value = String.trim value in
    if value = "" then [] else [ (key, value) ]
  in
  field "connector" payload.channel
  @ field "workspace_id" payload.channel_workspace_id

let message_for_request payload =
  if has_external_speaker payload then
    Gate_keeper_backend.contextualize_message
      ~channel:payload.channel
      ~channel_user_id:payload.channel_user_id
      ~channel_user_name:payload.channel_user_name
      ~channel_workspace_id:payload.channel_workspace_id
      ~metadata:[]
      ~quoted:[]
      ~content:payload.message
  else
    payload.message

let chat_surface_of_request payload =
  if has_connector_context payload then
    Surface_ref.Gate
      { label = payload.channel; address = gate_address_of_request payload }
  else Surface_ref.Dashboard { session_id = None }

(* Who sent a durable operation, read from its typed source. Only
   [Keeper_tool_surface_ops.submit_agent_operation] writes the Agent surface,
   and it writes a sender Keeper exactly for a Keeper's own turn, so the Agent
   surface without one is a [Named_caller]: an MCP client or an HTTP tool
   route. Its [submitted_by] is the name it gave. The Agent surface never
   carries a connector speaker ([Keeper_chat_operation_payload] refuses one). *)
let request_sender_of_source (source : Keeper_chat_operation_payload.decoded_source) =
  match source.sender_keeper with
  | Some keeper_id -> Sender_keeper keeper_id
  | None ->
    (match source.surface with
     | Surface_ref.Agent -> Agent_session source.submitted_by
     | Surface_ref.Dashboard _
     | Surface_ref.Discord _
     | Surface_ref.Slack _
     | Surface_ref.Webhook _
     | Surface_ref.Broadcast
     | Surface_ref.Gate _ -> Route_speaker)
;;

(* [Owner] is what is left once the request names neither a sender nor a
   connector speaker. It is not an authentication fact. A Keeper's
   masc_keeper_msg / delegate and an agent session's arrive on the agent
   channel with no connector speaker, so without [sender] they would land
   here as the operator. *)
let chat_speaker_of_request payload =
  match payload.sender with
  | Sender_keeper keeper_id -> Keeper_chat_store.keeper_speaker keeper_id
  | Agent_session name -> Keeper_chat_store.agent_session_speaker name
  | Route_speaker ->
    if has_external_speaker payload then
      { Keeper_chat_store.speaker_id = Some payload.channel_user_id;
        speaker_name =
          (let name = String.trim payload.channel_user_name in
           if name = "" then None else Some name);
        speaker_authority = Keeper_chat_store.External }
    else
      { Keeper_chat_store.speaker_id = None;
        speaker_name = None;
        speaker_authority = Keeper_chat_store.Owner }

(* Who started the turn decides whether a held tool call has someone to
   answer it. With no gate, a call the approval policy would ask about runs,
   as it does in an autonomous cycle.
   - The operator: the request is the operator's own, and the operator
     answers on its stream or from the list of open waits.
   - A person on a connector: the operator answers from the list of open
     waits, and a call nobody answers is denied, so that person's word alone
     does not run a held call.
   - An agent session: as a person on a connector, the operator answers from
     the list of open waits, and a call nobody answers is denied.
   - A Keeper: the request is Keeper work, as an autonomous cycle is, so it
     gets no gate either. With one, nobody answered: every held call waited
     out the timeout and was then denied. *)
let approval_gate_for_speaker (speaker : Keeper_chat_store.speaker) ~create =
  match speaker.speaker_authority with
  | Keeper_chat_store.Owner -> Some (create ())
  | Keeper_chat_store.External -> Some (create ())
  | Keeper_chat_store.Agent_session -> Some (create ())
  | Keeper_chat_store.Keeper -> None

(* The same four cases as [chat_speaker_of_request], as the typed speaker the
   turn stamps on the User message it creates, and a guest beside them. The
   Librarian reads the conversation, not the chat store, so the speaker has
   to travel with the message. [chat_writer] is the judgment the turn's
   owner and principal read too: a writer it names a guest speaks as one,
   and is never the owner, whatever the route's account field holds. *)
let input_person_of_parts ~chat_writer ~sender ~channel ~channel_user_id ~channel_user_name =
  let account () =
    { Keeper_input_speaker.channel =
        (let ch = String.trim channel in
         if ch = "" then "gate" else ch)
    ; user_id = (if String.trim channel_user_id = "" then None else Some channel_user_id)
    ; user_name =
        (let name = String.trim channel_user_name in
         if name = "" then None else Some name)
    }
  in
  match sender, (chat_writer : Keeper_chat_writer.t) with
  | Sender_keeper keeper_id, _ -> Keeper_input_speaker.Keeper keeper_id
  | Agent_session name, _ -> Keeper_input_speaker.Agent_session name
  | Route_speaker, Slack_turn_admission_laws.Guest -> Keeper_input_speaker.Guest (account ())
  | ( Route_speaker
    , ( Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t)
      | Slack_turn_admission_laws.Refused
      | Slack_turn_admission_laws.Zone_unreadable
      | Slack_turn_admission_laws.Links_off
      | Slack_turn_admission_laws.No_environment
      | Slack_turn_admission_laws.Not_slack ) ) ->
    if String.trim channel_user_id <> ""
    then Keeper_input_speaker.External (account ())
    else Keeper_input_speaker.Owner

let input_speaker_of_request ~chat_writer payload =
  Keeper_input_speaker.Person
    (input_person_of_parts
       ~chat_writer
       ~sender:payload.sender
       ~channel:payload.channel
       ~channel_user_id:payload.channel_user_id
       ~channel_user_name:payload.channel_user_name)

let combined_turn_instructions ~turn_instructions ~surface_context =
  let ctx_text =
    match surface_context with
    | Some ctx -> format_surface_context ctx
    | None -> ""
  in
  match turn_instructions with
  | None -> if ctx_text = "" then None else Some ctx_text
  | Some ti ->
      if ctx_text = "" then Some ti
      else Some (ti ^ "\n\n" ^ ctx_text)

let turn_instructions_for_request payload =
  combined_turn_instructions
    ~turn_instructions:payload.turn_instructions
    ~surface_context:payload.surface_context

let direct_message_of_request payload = payload.direct_message

let parse_keeper_chat_stream_request ?base_path ~media_store body_str =
  try
    let open Result.Syntax in
    let json = Yojson.Safe.from_string body_str in
    let* fields =
      match json with
      | `Assoc fields ->
        let allowed =
          [ "request_id"
          ; "name"
          ; "message"
          ; "user_blocks"
          ; "turn_instructions"
          ; "surface_context"
          ; "channel"
          ; "channel_user_id"
          ; "channel_user_name"
          ; "channel_workspace_id"
          ; "attachments"
          ; "since_seq"
          ; "admission_intent"
          ]
        in
        let keys = List.map fst fields in
        if List.length keys <> List.length (List.sort_uniq String.compare keys)
        then Error "request body must contain unique fields"
        else
          (match List.find_opt (fun key -> not (List.mem key allowed)) keys with
           | None -> Ok fields
           | Some key ->
             Error
               (Printf.sprintf
                  "request body field %s is undeclared; accepted fields: %s"
                  key
                  (String.concat ", " allowed)))
      | _ -> Error "request body must be a JSON object"
    in
    let required_string key =
      match List.assoc_opt key fields with
      | Some (`String value) -> Ok value
      | Some _ -> Error (key ^ " must be a string")
      | None -> Error (key ^ " is required")
    in
    let optional_string key =
      match List.assoc_opt key fields with
      | None -> Ok ""
      | Some (`String value) -> Ok value
      | Some _ -> Error (key ^ " must be a string")
    in
    let* admission_intent = match List.assoc_opt "admission_intent" fields with
      | None -> Ok Queue_only
      | Some (`Assoc values) ->
        let keys = List.map fst values in
        if List.sort String.compare keys <> List.sort String.compare ["kind"; "control_token"; "interrupt_token"; "operation_id"] then
          Error "admission_intent requires exactly kind, control_token, interrupt_token, operation_id"
        else
        let optional key = match List.assoc_opt key values with
          | Some `Null -> Ok None
          | Some (`String value) when String.trim value <> "" -> Ok (Some value)
          | None | Some _ -> Error ("admission_intent." ^ key ^ " must be nonempty string or null") in
        let* control_token = match List.assoc_opt "kind" values, List.assoc_opt "control_token" values with
          | Some (`String "interactive"), Some (`String token) when String.trim token <> "" -> Ok token
          | _ -> Error "invalid interactive admission kind or control_token" in
        let* turn = match optional "interrupt_token" with
          | Ok None -> Ok None
          | Ok (Some token) -> Result.map Option.some (Keeper_interrupt_token.of_string token)
          | Error error -> Error error in
        let* operation = optional "operation_id" in
        let* target = match turn, operation with
          | None, None -> Ok None
          | Some token, None -> Ok (Some (Keeper_owner_registry.Observed_turn_token token))
          | None, Some id -> Keeper_chat_operation.Operation_id.of_string id
              |> Result.map (fun id -> Some (Keeper_owner_registry.Direct_operation_id id))
          | Some _, Some _ -> Error "interactive admission must name at most one exact interrupt target" in
        Ok (Interactive {control_token; target})
      | Some _ -> Error "admission_intent must be an object" in
    let* request_id = required_string "request_id" in
    let* request_id = Keeper_owner.Chat_operation.Operation_id.of_string request_id in
    let* name = required_string "name" |> Result.map String.trim in
    let* raw_message = optional_string "message" in
    let* channel = optional_string "channel" |> Result.map String.trim in
    let* channel_user_id =
      optional_string "channel_user_id" |> Result.map String.trim
    in
    let* channel_user_name =
      optional_string "channel_user_name" |> Result.map String.trim
    in
    let* channel_workspace_id =
      optional_string "channel_workspace_id" |> Result.map String.trim
    in
    let* turn_instructions =
      match List.assoc_opt "turn_instructions" fields with
      | None -> Ok None
      | Some (`String value) ->
        let value = String.trim value in
        Ok (if String.equal value "" then None else Some value)
      | Some _ -> Error "turn_instructions must be a string"
    in
    let* surface_context =
      match List.assoc_opt "surface_context" fields with
      | None | Some `Null -> Ok None
      | Some (`Assoc _ as context) -> Ok (Some context)
      | Some _ -> Error "surface_context must be an object"
    in
    let* since_seq =
      (* The wire's absence rule lives in
         [Server_keeper_chat_replay.resume_of_wire]: no [since_seq] is the
         whole turn, [n >= 0] is the seq of the last frame already received.
         Anything else, [null] included, is not a position. *)
      let rejected =
        Error
          "since_seq must be an integer >= 0, the seq of the last frame \
           already received; omit it for the whole turn"
      in
      let* raw =
        match List.assoc_opt "since_seq" fields with
        | None -> Ok None
        | Some (`Int raw) -> Ok (Some raw)
        | Some _ -> rejected
      in
      match Server_keeper_chat_replay.resume_of_wire raw with
      | Some resume -> Ok resume
      | None -> rejected
    in
    let* attachments = Keeper_multimodal_input.parse_attachments json in
    let* user_blocks = Keeper_multimodal_input.parse_user_blocks json in
    let user_blocks =
      Keeper_multimodal_input.normalize_user_blocks ~attachments user_blocks
    in
    let* attachments =
      match base_path with
      | Some bp ->
        Keeper_multimodal_input.hydrate_attachments
          ~base_path:bp
          ~attachments
          user_blocks
      | None -> Ok attachments
    in
    let message =
      if String.equal (String.trim raw_message) ""
      then Keeper_multimodal_input.fallback_message ~attachments user_blocks
      else raw_message
    in
    let has_connector_context =
      channel <> "" || channel_user_id <> ""
      || channel_user_name <> "" || channel_workspace_id <> ""
    in
    if has_connector_context && (channel = "" || channel_workspace_id = "")
    then
      Error
        "channel and channel_workspace_id are required when connector context is supplied"
    else
      let invocation_prompt =
        if channel <> "" && channel_workspace_id <> "" && channel_user_id <> ""
        then
          Gate_keeper_backend.contextualize_message
            ~channel
            ~channel_user_id
            ~channel_user_name
            ~channel_workspace_id
            ~metadata:[]
            ~quoted:[]
            ~content:message
        else message
      in
      let combined_turn_instructions =
        combined_turn_instructions ~turn_instructions ~surface_context
      in
      let* direct_message =
        Keeper_invocation_contract.direct_message
          ?base_path
          ~media_store
          ~keeper_name:name
          ~prompt:invocation_prompt
          ~direct_reply:true
          ?turn_instructions:combined_turn_instructions
          ~channel
          ~user_blocks
          ~attachments
          ()
        |> Result.map_error Keeper_invocation_contract.request_error_to_string
      in
      Ok
        { admission_intent
        ; request_id
        ; name
        ; message
        ; user_blocks
        ; turn_instructions
        ; surface_context
        ; channel
        ; channel_user_id
        ; channel_user_name
        ; channel_workspace_id
          (* Only a durable operation source names a sender; see
             [operation_payload_of_json]. *)
        ; sender = Route_speaker
        ; attachments
        ; direct_message
        ; since_seq
        }
  with Yojson.Json_error e ->
    Error ("invalid json: " ^ e)
