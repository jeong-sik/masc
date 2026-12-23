
open Server_auth

(* Progressive-render hard-wrap width (characters) for streamed keeper replies —
   a UI readability chunk width, NOT an SSE/transport line-length limit. *)
let keeper_reply_chunk_hard_wrap_chars = 180

(* Bounded producer-consumer capacity for the worker-event stream; [Eio.Stream.add]
   blocks (backpressure) when the consumer lags. *)
let worker_events_buffer_size = 512

(* Request IDs are unique inside one runtime root's Keeper operation store.
   These process-wide registries share the owner's canonical base authority. *)
type operation_stream_key =
  { base_path : string; keeper_name : string; operation_id : string }

let operation_stream_key ~base_path ~keeper_name ~operation_id =
  { base_path = Keeper_registry_types.canonical_base_path_exn base_path
  ; keeper_name
  ; operation_id
  }


let ag_ui_terminal_event (event : Ag_ui.event) =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Run_finished _ | Run_error _ -> true
  | Run_started _ | Text_message_start _ | Text_message_content _
  | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
  | Messages_snapshot _ | Custom _ -> false

type operation_live_sink = position:Chat_frame_position.t option -> Ag_ui.event -> unit

let operation_live_sinks :
  (operation_stream_key, (int * operation_live_sink) list) Hashtbl.t =
  Hashtbl.create 16
;;

let operation_live_sinks_mu = Stdlib.Mutex.create ()
let next_operation_live_sink_id = Atomic.make 0

let register_operation_live_sink ~base_path ~keeper_name ~operation_id sink =
  let key = operation_stream_key ~base_path ~keeper_name ~operation_id in
  let sink_id = Atomic.fetch_and_add next_operation_live_sink_id 1 in
  Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
    let current =
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> []
      | Some sinks -> sinks
    in
    Hashtbl.replace operation_live_sinks key ((sink_id, sink) :: current));
  fun () ->
    Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> ()
      | Some sinks ->
        let remaining = List.filter (fun (id, _) -> id <> sink_id) sinks in
        if remaining = []
        then Hashtbl.remove operation_live_sinks key
        else Hashtbl.replace operation_live_sinks key remaining)
;;

let publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position event =
  let key = operation_stream_key ~base_path ~keeper_name ~operation_id in
  let sinks =
    Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> []
      | Some sinks -> sinks)
  in
  List.iter
    (fun (_, sink) ->
       try sink ~position event with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn
           "keeper_stream: operation live sink failed base=%s keeper=%s operation_id=%s error=%s"
           key.base_path key.keeper_name key.operation_id
           (Printexc.to_string exn))
    sinks
;;

(* SSE reconnect backoff (ms) primed on the dashboard keeper-chat streams. Shared
   with {!Server_routes_http_routes_dashboard} (via [open]) so the two dashboard
   priming sites cannot silently diverge. Intentionally distinct from
   {!Server_mcp_transport_http_headers.sse_retry_ms} (3000, the MCP transport). *)
let sse_dashboard_retry_backoff_ms = 1500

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

(* No cumulative timeout or work budget for keeper_msg. Keeper calls AGENT_CORE with
   unbounded turn/idle sentinels; turn, token, and cost usage are observations,
   not lifecycle authority. Explicit cancellation plus provider/tool progress
   boundaries settle real liveness failures without discarding the request or
   its terminal receipt. *)

(** Build a compact error-detail string for audit/telemetry, mirroring the
    MCP tool path.  Keeps long error bodies from dominating log/JSONL rows
    while preserving a diagnostic preview. *)
let keeper_tool_failure_error_detail ~duration_ms ~error_body =
  let error_preview_max = 200 in
  let truncated =
    String_util.utf8_safe ~max_bytes:(error_preview_max + 3) ~suffix:"..." error_body
    |> String_util.to_string
  in
  Printf.sprintf "duration_ms=%d|detail=%s" duration_ms truncated

(** Structured details for the dashboard [tool_call_failure] log event.
    Includes the typed [failure_class] and a bounded error preview. The full
    provider/tool body can be large or sensitive, so log rows carry size and
    truncation metadata instead of the raw body. *)
let keeper_tool_failure_log_details ~tool_name ~agent_name ~duration_ms
    ~streaming ~error_body ~failure_class =
  let preview =
    String_util.utf8_safe ~max_bytes:200 ~suffix:"..." error_body
  in
  `Assoc
    [
      ("event_family", `String "tool_call_failure");
      ( "failure_class",
        `String (Tool_result.tool_failure_class_to_string failure_class) );
      ("tool_name", `String tool_name);
      ("agent_name", `String agent_name);
      ("duration_ms", `Int duration_ms);
      ("streaming", `Bool streaming);
      ("error_body_preview", `String (String_util.to_string preview));
      ("error_body_truncated", `Bool (String_util.was_truncated preview));
      ("error_body_bytes", `Int (String.length error_body));
    ]

let keeper_stream_disposition_of_result :
  Tool_result.result ->
  (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition =
  function
  | Tool_result.Completed _ -> Tool_result.Completed ()
  | Tool_result.Deferred _ -> Tool_result.Deferred ()
  | Tool_result.Failed { class_; _ } -> Tool_result.Failed class_

let keeper_stream_success = function
  | Tool_result.Completed () | Tool_result.Deferred () -> true
  | Tool_result.Failed _ -> false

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

type operation_payload =
  { payload : keeper_chat_stream_request
  ; source : Keeper_chat_operation_payload.decoded_source
  ; entry : Keeper_input_entry.t  (* This operation as one tagged input. *)
  ; input_writers : Outside_text_writer.identity list
      (* Whose words the turn's rendered input carries
         ({!Keeper_input_entry.writers}). *)
  ; input_marker : Keeper_input_marker.t
      (* The mark the rendered input's host lines open with. *)
  ; passive_quote : Keeper_chat_store.passive_quote option
      (* What the prompt quotes from the conversation's passive rows; the
         turn's user row records it. *)
  ; chat_writer : Keeper_chat_writer.t
      (* The judgment this operation's speaker was built from. *)
  }

(* One member of a batch as the batch's turn reads it. [supplied_text] is
   the member's own text when its blocks carry it, so its chat row is not
   shown to the model a second time. *)
type batch_member_input =
  { member_operation : Keeper_chat_operation.Operation_id.t
  ; supplied_text : string option
  ; entry : Keeper_input_entry.t
  }

let operation_input_of_payload payload =
  Keeper_chat_operation_payload.input_to_json
    ~message:payload.message
    ~user_blocks:payload.user_blocks
    ~turn_instructions:payload.turn_instructions
    ~surface_context:payload.surface_context
    ~attachments:payload.attachments
;;

type dashboard_person =
  | Person_keeper_caller of Keeper_chat_operation_payload.person_caller
  | Writer of Authz_types.User_id.t
  | No_person

(* A person Keeper's turn works for its owner, and its turn admission reads
   the caller the operation keeps; nothing else names one for a dashboard
   message. So the route admits the person here, before anything is queued,
   with the scope of the PAT they came with
   ([Runtime_account_access.admit_by_engine_name]): a person who is not the
   owner, or an owner who may not run it now, is refused at submit. An
   Operator Keeper's message keeps the person as its writer instead (RFC
   a-turn-that-read-others-text-asks-before-acting-outward §3.1). A Keeper
   the zone does not name, or a zone that cannot be read, is refused when
   the turn opens, so its message only names the writer. *)
let dashboard_person ~keeper_name ~(principal : Authz_types.Principal.t) ~pat_binding sender =
  match sender, principal with
  | Route_speaker, Authz_types.Principal.Human user_id ->
    (match Runtime_account_access.engine_keeper_admission keeper_name with
     | Runtime_account_access.Active_person_keeper _ | Runtime_account_access.Owner_disabled _ ->
       Keeper_chat_operation_payload.admit_person_caller ~engine_name:keeper_name ~user_id
         ~channel:Authz_types.Channel.Direct ~pat:pat_binding
       |> Result.map (fun caller -> Person_keeper_caller caller)
     | Runtime_account_access.Registered_operator_keeper
     | Runtime_account_access.Unregistered_keeper
     | Runtime_account_access.Authz_uncertain -> Ok (Writer user_id))
  | Route_speaker, Authz_types.Principal.Service (_ : Authz_types.Service_id.t)
  | ( (Sender_keeper (_ : Keeper_identity.Keeper_id.t) | Agent_session (_ : string))
    , (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ) -> Ok No_person
;;

let source_encoder_of_person = function
  | Person_keeper_caller caller ->
    Keeper_chat_operation_payload.source_to_json_with_person_caller
      ~person_caller:(Some caller)
  | Writer person ->
    Keeper_chat_operation_payload.source_to_json_with_dashboard_sender
      ~dashboard_sender:(Some person)
  | No_person ->
    Keeper_chat_operation_payload.source_to_json_with_dashboard_sender ~dashboard_sender:None
;;

let operation_source_of_payload
      ~thread_id
      ~principal
      ~person
      ~user_row_origin
      payload
  =
  let open Result.Syntax in
  let* continuation_channel =
    if has_external_speaker payload
    then Error "connector operations must enter through the typed connector ingress"
    else Keeper_continuation_channel.dashboard ~thread_id
  in
  (* The chat route writes a Dashboard or Gate source. A sender Keeper there
     is refused by [source_to_json]; an agent session has no field there at
     all, since only the Agent surface names one. *)
  let* sender_keeper =
    match payload.sender with
    | Route_speaker -> Ok None
    | Sender_keeper keeper_id -> Ok (Some keeper_id)
    | Agent_session _ ->
      Error "an agent session submits through the Keeper tool surface, not the chat route"
  in
  source_encoder_of_person person
    ~submitted_by:(Auth_gate.actor_of_principal principal)
    ~thread_id
    ~continuation_channel
    ~surface:(chat_surface_of_request payload)
    ~channel:payload.channel
    ~channel_user_id:payload.channel_user_id
    ~channel_user_name:payload.channel_user_name
    ~channel_workspace_id:payload.channel_workspace_id
    ~conversation_id:None
    ~external_message_id:None
    ~workspace_id:None
    ~extra_mentions:[]
    ~sender_keeper
    ~user_row_origin
;;

(* Bad input and temporary failures reading a valid input have different
   outcomes. A pending Slack registration is not an invalid writer. *)
type operation_payload_error =
  | Operation_input_invalid of string
  | Operation_source_unavailable of string

let operation_payload_error_to_string = function
  | Operation_input_invalid detail | Operation_source_unavailable detail -> detail
;;

let operation_payload_failure = function
  | Operation_input_invalid detail -> Keeper_chat_operation.Invalid_input, detail
  | Operation_source_unavailable detail -> Keeper_chat_operation.Store_unavailable, detail
;;

(* Judge the queued writer exactly once, after any pending verification
   and before either path persists user rows. *)
let operation_chat_writer ~clock ~keeper_name source =
  let open Result.Syntax in
  let* decoded =
    Keeper_chat_operation_payload.source_of_json source
    |> Result.map_error (fun detail -> Operation_input_invalid detail)
  in
  let route = decoded.Keeper_chat_operation_payload.continuation_channel in
  let+ writer =
    Keeper_chat_writer.for_queued_turn ~clock ~keeper_name route
    |> Result.map_error (fun error -> Operation_source_unavailable (Slack_app.token_error_to_string error))
  in
  route, writer
;;

let connector_input ~base_path ~clock ~keeper_name ~operation_id
      (source : Keeper_chat_operation_payload.decoded_source)
      (input : Keeper_chat_operation_payload.decoded_input) =
  let open Result.Syntax in
  let store_error summary detail =
    Log.Keeper.warn ~keeper_name "connector replay: %s (%s)" summary
      (Keeper_request_failure.sanitize_person_text detail);
    summary
  in
  (* Each file gets the block its kind reads as: an image as an image, a
     document or text as a document, the way a dashboard upload arrives. *)
  let with_files ~message files =
    let user_blocks = Keeper_multimodal_input.normalize_user_blocks ~attachments:files [] in
    (* A file-only message must supply the same caption before and after
       the user-row writer records the fallback. *)
    let message =
      if String.trim message = ""
      then Keeper_multimodal_input.fallback_message ~attachments:files user_blocks
      else message
    in
    { input with message; user_blocks; attachments = files }
  in
  match source.connector_attachments with
  | [] -> Ok (input, false)
  | _ :: _ ->
    let* request_id = Keeper_chat_delivery_identity.Request_id.of_string
        (Keeper_chat_operation.Operation_id.to_string operation_id) in
    let delivery_key = Keeper_chat_delivery_identity.Operation request_id in
    let* row_id =
      Keeper_chat_store.accepted_user_row_id ~base_dir:base_path ~keeper_name ~delivery_key
      |> Result.map_error (store_error "The accepted connector message cannot be located")
    in
    (match row_id with
     | None ->
       let discord_files, discord_warnings =
         if not (List.exists
                   (function
                     | Keeper_chat_operation_payload.Discord_file _ -> true
                     | Keeper_chat_operation_payload.Slack_file _ -> false)
                   source.connector_attachments)
         then ([], [])
         else
           let media =
             Server_discord_inbound_media.load ~base_path ~clock ~keeper_name source
           in
           let warnings = List.map Server_discord_inbound_media.warning media.failures in
           (media.files, warnings)
       in
       let slack = Server_slack_inbound_files.load ~base_path ~clock ~keeper_name source in
       let slack_warnings =
         List.map
           (fun ((file : Keeper_chat_operation_payload.slack_file), failure) ->
              Printf.sprintf "[Slack file %s (%s) not read: %s]" file.file_id
                (Option.value file.name ~default:"unnamed")
                (Server_slack_inbound_files.reason failure))
           slack.failures
       in
       let warnings = discord_warnings @ slack_warnings in
       let message = String.concat "\n" (input.message :: warnings) in
       let message, files =
         Keeper_chat_store.project_user_input ~base_dir:base_path ~keeper_name
           ~content:message ~attachments:(discord_files @ slack.files)
       in
       Ok (with_files ~message files, false)
     | Some row_id ->
       Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
         let* captures =
           Keeper_chat_store.load_captured_result ~base_dir:base_path ~keeper_name
             ~select:(fun row -> row.id = row_id)
           |> Result.map_error (fun error ->
                (* A decoder detail can quote the stored message. *)
                let detail =
                  match error.Keeper_chat_store.cause with
                  | Invalid_surface _ -> "invalid surface"
                  | Unknown_speaker_authority _ -> "unknown speaker authority"
                  | Missing_speaker_authority -> "missing speaker authority"
                  | Invalid_row_contract _ -> "invalid row"
                  | Unreadable_file detail -> detail
                in
                store_error "The accepted connector message cannot be read" detail)
         in
         let* row =
           match captures with
           | [ capture ] ->
             let row = Keeper_chat_store.captured_row_message capture in
             let same_delivery =
               Option.exists (fun (p : Keeper_chat_delivery_identity.delivery_provenance) ->
                 Keeper_chat_delivery_identity.delivery_key_equal p.delivery_key delivery_key
                 && Keeper_chat_delivery_identity.transcript_slot_equal p.transcript_slot Accepted_user)
                 row.delivery_provenance
             in
             if same_delivery && row.role = Keeper_chat_store.Role.User
                && row.external_message_id = source.external_message_id
                && row.surface = Some source.surface then Ok row
             else Error "Accepted connector attachment row differs from the original message"
           | _ -> Error "Accepted connector attachment row is missing or ambiguous"
         in
         let blob_store = Tool_blob_store.create ~base_path in
         let att_store = Attachment_store.create ~base_path in
         let attachments = Option.value row.attachments ~default:[] in
         let* () = Server_connector_file.validate_replay
             ~admitted:source.connector_attachments attachments in
         let rec rehydrate acc = function
           | [] -> Ok (List.rev acc)
           | (file : Keeper_chat_store.attachment) :: rest ->
             if Result.is_ok (Attachment_store.parse_id file.id) then (
               let* restored =
                 Keeper_chat_attachment.restore ~store:att_store ~keeper:keeper_name file
               in
               rehydrate (restored :: acc) rest
             ) else (
               (* Before the attachment store, Discord images used their
                  platform ID plus a retained Tool_blob. No other type can
                  be satisfied from this legacy representation. *)
               let* reference =
                 match Tool_output.decode_from_agent_core file.data with
                 | Tool_output.Decoded reference -> Ok reference
                 | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
                   Error "Accepted Discord file has no retained payload reference"
               in
               let* bytes =
                 Tool_blob_store.fetch_bounded blob_store ~sha256:reference.sha256 ~max_bytes:reference.bytes
                 |> Result.map_error (fun error ->
                      store_error "The accepted Discord image cannot be read"
                        (Tool_blob_store.fetch_error_to_string error))
               in
               match bytes with
               | Some data -> rehydrate ({ file with data } :: acc) rest
               | None -> Error "Accepted Discord file payload is missing")
         in
         let* files = rehydrate [] attachments in
         Ok (with_files ~message:row.content files, true)))
;;

(* A passive quote counts as read once the ledger holds its operation as
   succeeded. An operation the ledger does not hold has not succeeded. *)
let operation_succeeded ~base_path ~keeper_name request_id =
  let open Result.Syntax in
  let* operation_id =
    Keeper_chat_operation.Operation_id.of_string
      (Keeper_chat_delivery_identity.Request_id.to_string request_id)
  in
  match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
  | Error error -> Error (Keeper_owner_registry.command_error_to_string error)
  | Ok None -> Ok false
  | Ok (Some operation) ->
    Ok
      (Server_discord_turn_context.counts_as_read
         operation.Keeper_chat_operation.state)
;;

let operation_payload_of_json ?base_path ?connector_source ?batch
    ~media_store ~keeper_name ~operation_id ~input_marker ~chat_writer ~received_at ~source
    ~input () =
  let open Result.Syntax in
  let resolved_base_path =
    match base_path, connector_source with
    | Some bp, _ -> Some bp
    | None, Some (bp, _) -> Some bp
    | None, None -> None
  in
  let invalid result = Result.map_error (fun detail -> Operation_input_invalid detail) result in
  let* source = invalid (Keeper_chat_operation_payload.source_of_json source) in
  let* input = invalid (Keeper_chat_operation_payload.input_of_json input) in
  let* () =
    match source.connector_attachments, input.user_blocks, input.attachments with
    | [], _, _ | _ :: _, [], [] -> Ok ()
    | _ :: _, _, _ ->
      Error (Operation_input_invalid "Connector files require a caption-only operation input")
  in
  let* input, accepted_user_exists =
    match connector_source with
    | Some (base_path, clock) ->
      connector_input ~base_path ~clock ~keeper_name ~operation_id source input
      |> Result.map_error (fun detail -> Operation_source_unavailable detail)
    | None when source.connector_attachments = [] -> Ok (input, false)
    | None -> Error (Operation_input_invalid "Connector files require an individual operation")
  in
  let source =
    if accepted_user_exists then
      { source with user_row_origin = Keeper_chat_store.Already_persisted_upstream }
    else source
  in
  let raw_message = input.message in
  let message =
    if String.equal (String.trim raw_message) ""
    then
      Keeper_multimodal_input.fallback_message
        ~attachments:input.attachments
        input.user_blocks
    else raw_message
  in
  let* passive =
    match connector_source with
    | Some (base_path, _) when String.trim source.channel_user_id <> "" ->
      let* request_id =
        invalid
          (Keeper_chat_delivery_identity.Request_id.of_string
             (Keeper_chat_operation.Operation_id.to_string operation_id))
      in
      Ok
        (Server_discord_turn_context.passive
           ~base_path
           ~keeper_name
           ~succeeded:(operation_succeeded ~base_path ~keeper_name)
           ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
           source)
    | Some _ | None -> Ok Server_discord_turn_context.No_passive_rows
  in
  (match passive with
   | Server_discord_turn_context.Passive_unread detail ->
     Log.Server.warn
       "discord passive rows were not quoted (keeper=%s): %s"
       keeper_name
       detail
   | Server_discord_turn_context.No_passive_rows
   | Server_discord_turn_context.Passive_rows _ -> ());
  (* A connector message shows the channel's reply guidance once for the
     turn and what it answers in front of its text. Who wrote it and where
     it came in are on its tag. *)
  let connector =
    if String.trim source.channel_user_id = ""
    then None
    else
      let metadata, quoted =
        match connector_source with
        | None -> [], []
        | Some (base_path, clock) ->
          (match
             Server_discord_turn_context.load ~base_path ~clock ~keeper_name source
           with
           | None -> [], []
           | Some context ->
             ( context.location
             , Option.fold
                 ~none:[]
                 ~some:(fun (message_id, message) ->
                   Server_discord_turn_context.message_lines ~message_id message)
                 context.message ))
      in
      Some
        (Gate_keeper_backend.connector_turn_context
           ~channel:source.channel
           ~metadata
           ~quoted:(quoted @ Server_discord_turn_context.passive_lines passive))
  in
  let turn_instructions =
    combined_turn_instructions
      ~turn_instructions:input.turn_instructions
      ~surface_context:input.surface_context
  in
  let sender = request_sender_of_source source in
  let speaker =
    input_person_of_parts
      ~chat_writer
      ~sender
      ~channel:source.channel
      ~channel_user_id:source.channel_user_id
      ~channel_user_name:source.channel_user_name
  in
  let entry =
    { Keeper_input_entry.speaker = Keeper_input_speaker.Person speaker
    ; writer =
        Keeper_input_entry.speaker_writer
          ~accounts_off:Keeper_turn_principal.accounts_off
          ~dashboard_sender:(Keeper_chat_operation_payload.dashboard_writer source)
          ~surface:source.surface
          ~reply_to:source.continuation_channel
          speaker
    ; surface = source.surface
    ; received_at
    ; reply_to = source.continuation_channel
    ; quoted =
        Option.fold ~none:[] ~some:(fun (c : Gate_keeper_backend.connector_turn_context) -> c.quoted)
          connector
    ; blocks =
        (if String.equal (String.trim raw_message) ""
         then input.user_blocks
         else
           Keeper_chat_operation_batch.member_blocks
             ~message:raw_message
             ~user_blocks:input.user_blocks)
    }
  in
  (* The tag always gives the rendered input text, so the prompt check can
     no longer see an empty input. An input with no words, blocks or
     attachments has an empty fallback message and is refused here. *)
  let* () =
    if String.equal message ""
    then
      Error
        (Operation_input_invalid
           (Keeper_invocation_contract.request_error_to_string Keeper_invocation_contract.Empty_prompt))
    else Ok ()
  in
  (* A batch renders every member from its own frozen input; the head's
     combined input still names the batch's attachments. What the head read
     for its connector message (the message it answers, the room's passive
     lines) goes on the head member. *)
  let entries, input_operations =
    match batch with
    | None ->
      ( [ entry ]
      , if Keeper_chat_operation_batch.supplies_message ~message ~user_blocks:input.user_blocks
        then [ operation_id, message ]
        else [] )
    | Some members ->
      ( List.map
          (fun (member : batch_member_input) ->
             if Keeper_chat_operation.Operation_id.equal member.member_operation operation_id
             then { member.entry with quoted = entry.quoted }
             else member.entry)
          members
      , List.filter_map
          (fun (member : batch_member_input) ->
             Option.map (fun text -> member.member_operation, text) member.supplied_text)
          members )
  in
  let prompt, model_blocks =
    Keeper_input_entry.render ~marker:input_marker
      ?host_preface:
        (Option.map (fun (c : Gate_keeper_backend.connector_turn_context) -> c.guidance) connector)
      entries
    |> Keeper_input_entry.prompt_and_blocks
  in
  let* direct_message =
    Keeper_invocation_contract.direct_message
      ?base_path:resolved_base_path
      ~input_operations
      ~media_store
      ~keeper_name
      ~prompt
      ~direct_reply:true
      ?turn_instructions
      ~channel:source.channel
      ~user_blocks:model_blocks
      ~attachments:input.attachments
      ()
    |> Result.map_error (function
      | Keeper_invocation_contract.Media_store_unavailable _ as error ->
        Operation_source_unavailable (Keeper_invocation_contract.request_error_to_string error)
      | ( Keeper_invocation_contract.Invalid_target _ | Empty_prompt | Invalid_multimodal_input _
        | Invalid_wire_value _ ) as error ->
        Operation_input_invalid (Keeper_invocation_contract.request_error_to_string error))
  in
  let payload =
    { request_id = operation_id
    ; name = keeper_name
    ; message
    ; user_blocks = input.user_blocks
    ; turn_instructions = input.turn_instructions
    ; surface_context = input.surface_context
    ; channel = source.channel
    ; channel_user_id = source.channel_user_id
    ; channel_user_name = source.channel_user_name
    ; channel_workspace_id = source.channel_workspace_id
    ; sender
    ; attachments = input.attachments
    ; direct_message
      (* Rebuilt from the durable operation for execution, not received from
         a client: there is no reconnect, so the position is the one an
         absent field means. *)
    ; admission_intent = Queue_only
    ; since_seq = Server_keeper_chat_replay.Whole_turn
    }
  in
  Ok
    { payload
    ; source
    ; entry
    ; input_writers = Keeper_input_entry.writers entries
    ; input_marker
    ; passive_quote = Server_discord_turn_context.passive_quote passive
    ; chat_writer
    }
;;

let split_keeper_reply_chunks (text : string) : string list =
  let len = String.length text in
  if len = 0 then
    []
  else
    let whitespace = function
      | ' ' | '\n' | '\t' -> true
      | _ -> false
    in
    let chunks = ref [] in
    let start = ref 0 in
    let last_space = ref None in
    let push stop =
      if stop > !start then
        chunks := String.sub text !start (stop - !start) :: !chunks;
      start := stop;
      last_space := None
    in
    for i = 0 to len - 1 do
      let ch = text.[i] in
      if ch = ' ' then last_space := Some i;
      let next_is_boundary =
        i + 1 >= len || whitespace text.[i + 1]
      in
      let hard_wrap =
        i - !start >= keeper_reply_chunk_hard_wrap_chars
        &&
        match !last_space with
        | Some idx -> idx > !start
        | None -> false
      in
      let should_break =
        (match ch with
         | '.' | '!' | '?' -> next_is_boundary
         | '\n' -> i + 1 < len && text.[i + 1] = '\n'
         | _ -> false)
        || hard_wrap
      in
      if should_break then
        match !last_space with
        | Some idx when hard_wrap -> push (idx + 1)
        | _ -> push (i + 1)
    done;
    if !start < len then
      chunks := String.sub text !start (len - !start) :: !chunks;
    (* Every chunk is kept, whitespace-only ones included: [push] never makes
       an empty one, and the joined chunks must equal [text]. Dropping the
       "\n" chunk between "첫 문단입니다." and "\n둘째" turned a paragraph
       break into a line break, and Discord and Slack post the joined deltas
       as the reply. *)
    List.rev !chunks

(** Execute keeper dispatch with real-time streaming.
    Calls the private direct-delivery stream which forwards MODEL text deltas to [on_text_delta].
    Projects the typed keeper result into the local HTTP stream response pair.
    No external timeout — keeper internal limits control duration
    (aligned with MCP path, see mcp_server_eio_call_tool.ml:139-143). *)
type stream_dispatch =
  { body : string
  ; disposition : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition
  ; terminal_failure : (Keeper_request_failure.t * Ids.Turn_ref.t option) option
  ; reply_capture : Keeper_reply_capture.t option
  }

let execute_keeper_stream_tool_streaming
      ~sw
      ~clock
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ~operation_id
      ~admission_token
      state
      ~agent_name
      ~message
      ~input_speaker
      ~chat_writer
      ~input_writers
      ~input_marker
      ~continuation_channel
      ~on_text_delta
  =
  let workspace_scope = Mcp_server.workspace_scope state in
  let config = workspace_scope.config in
  let timer = Keeper_timing.start () in
  let ({ body; disposition; _ } as dispatched) =
    (* Every failure here is a typed value first; its summary is what the
       string-shaped stream and row API still take. *)
    let failed failure_class cause =
      let failure = { Keeper_request_failure.cause } in
      { body = Keeper_request_failure.summary failure
      ; disposition = Tool_result.Failed failure_class
      ; terminal_failure = Some (failure, None)
      ; reply_capture = None
      }
    in
    try
      let keeper_ctx : _ Keeper_tool_surface.context =
        {
          config;
          agent_name;
          sw;
          clock;
          proc_mgr = state.Mcp_server.proc_mgr;
          net = state.Mcp_server.net;
          publication_recovery_provider =
            Mcp_server.publication_recovery_availability_provider state;
        }
      in
      let dispatched =
        Keeper_tool_surface.dispatch_keeper_msg_stream_admitted
          ~operation_id
          ~admission_token
          ~on_text_delta
          ?on_event
          ?on_tool_stream_observation
          ?on_tool_result_ready
          ?approval_gate
          keeper_ctx
          ~continuation_channel
          ~chat_writer
          ~message
          ~input_speaker
          ~input_writers
          ~input_marker
      in
      match dispatched with
      | Some (Keeper_turn.Turn_settled { result; reply_capture }) ->
          { body = Tool_result.message result
          ; disposition = keeper_stream_disposition_of_result result
          ; terminal_failure = None
          ; reply_capture
          }
      | Some (Keeper_turn.Turn_failed { result; failure; turn_ref }) ->
          (* The turn already decided why it failed, and the value crossed
             this boundary as a value. The stream renders it once here
             instead of each producer formatting its own sentence, while
             preserving the typed failure and turn_ref for row persistence. *)
          { body = Keeper_request_failure.summary failure
          ; disposition = keeper_stream_disposition_of_result result
          ; terminal_failure = Some (failure, turn_ref)
          ; reply_capture = None
          }
      | None -> failed Tool_result.Runtime_failure Keeper_request_failure.Dispatch_unavailable
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Workspace.Not_initialized ->
        failed Tool_result.Runtime_failure Keeper_request_failure.Server_not_initialized
    | exn when Keeper_registry_types.is_operator_interrupt exn ->
        (* #28810: operator-requested turn interrupt is a typed cancellation,
           not a crash. The guard covers every Eio delivery shape — bare,
           [Finally_raised], [Multiple] — while genuinely cancelled fibers
           re-raise above (#28868 review). *)
        Log.Mcp.info "tools/call interrupted by operator (stream)";
        failed Tool_result.Operator_cancelled Keeper_request_failure.Operator_cancelled
    | exn ->
        let err = Printexc.to_string exn in
        Log.Mcp.error "tools/call crashed (stream): %s" err;
        failed
          Tool_result.Runtime_failure
          (Keeper_request_failure.Raised
             { site = Keeper_request_failure.Stream_dispatch; exn = err })
  in
  let success = keeper_stream_success disposition in
  let duration_ms = Keeper_timing.elapsed_duration_ms timer in
      let error_detail =
        if success then None
        else Some (keeper_tool_failure_error_detail ~duration_ms ~error_body:body)
      in
      Audit_log.log_tool_call config
        ~agent_id:agent_name ~tool_name:"masc_keeper_msg" ~success
        ~error_msg:error_detail ();
      (match disposition with
       | Tool_result.Failed failure_class ->
         (* SSOT: the failure class owns its log level (Runtime_failure ->
            Error, the rest -> Warn). This site was the last Error hardcode;
            the MCP twin already routes through the helper (#28878 review). *)
         Log.Keeper.emit (Tool_result.log_level_of_failure_class failure_class)
           ~details:
             (keeper_tool_failure_log_details ~tool_name:"masc_keeper_msg"
                ~agent_name ~duration_ms ~streaming:true ~error_body:body
                ~failure_class)
           "keeper tool call failed: masc_keeper_msg"
       | Tool_result.Completed () | Tool_result.Deferred () -> ());
      (match state.Mcp_server.fs with
       | Some fs ->
           (try
              let telemetry_error_kind =
                if success then None
                else Telemetry_eio.error_kind_of_string "tool_failure"
              in
              let telemetry_failure_class =
                match disposition with
                | Tool_result.Failed failure_class -> Some failure_class
                | Tool_result.Completed () | Tool_result.Deferred () -> None
              in
              Telemetry_eio.track_tool_called ~fs config
                ~tool_name:"masc_keeper_msg" ~agent_id:agent_name ~success
                ~duration_ms
                ~source:(Tool_registry.string_of_source Agent_internal)
                ?failure_class:telemetry_failure_class
                ?error_kind:telemetry_error_kind ?error_message:error_detail ()
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn ->
              Log.Misc.error "telemetry tracking failed: %s"
                (Printexc.to_string exn))
       | None -> ());
      Tool_registry.record_call_if_known ~source:Agent_internal
        ~tool_name:"masc_keeper_msg"
        ~disposition
        ~duration_ms
        ();
      (* Carry the full disposition, not a collapsed bool: the queued-outcome
         consumer needs the failure class to keep an operator interrupt from
         being written as a crash (#28868 review P0). *)
      dispatched

type canonical_reply_payload_error =
  | Malformed_reply_json of { parser_detail : string }
  | Reply_payload_not_object
  | Missing_payload_field of string
  | Duplicate_payload_field of string
  | Invalid_payload_field_type of string
  | Unknown_turn_outcome
  | Invalid_turn_ref
  | Invalid_external_effect_target of string

type canonical_reply_payload =
  { payload_json : Yojson.Safe.t
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; external_effect_target : Keeper_surface_post.delivery_target option
  ; visible_reply : string
  ; poll_body : string
  }

let canonical_reply_payload_error_to_string = function
  | Malformed_reply_json _ -> "keeper reply payload is not valid JSON"
  | Reply_payload_not_object -> "keeper reply payload must be a JSON object"
  | Missing_payload_field field ->
    Printf.sprintf "keeper reply payload is missing required field %s" field
  | Duplicate_payload_field field ->
    Printf.sprintf "keeper reply payload contains duplicate field %s" field
  | Invalid_payload_field_type field ->
    Printf.sprintf "keeper reply payload field %s must be a string" field
  | Unknown_turn_outcome ->
    "keeper reply payload contains an unknown turn_outcome"
  | Invalid_turn_ref -> "keeper reply payload contains an invalid turn_ref"
  | Invalid_external_effect_target detail ->
    Printf.sprintf
      "keeper reply payload carries an invalid external_effect_target: %s"
      detail
;;

let required_unique_string_field field fields =
  match
    List.filter_map
      (fun (key, value) -> if String.equal key field then Some value else None)
      fields
  with
  | [] -> Error (Missing_payload_field field)
  | [ `String value ] -> Ok value
  | [ _ ] -> Error (Invalid_payload_field_type field)
  | _ -> Error (Duplicate_payload_field field)
;;

let assoc_replace key value fields =
  (key, value)
  :: List.filter (fun (field_key, _) -> not (String.equal field_key key)) fields
;;

(* This is the public HTTP/chat projection, not the provider response or replay
   policy. A settled terminal tool owns delivery; its receipt remains public,
   while the model's accompanying words remain in the source run diagnostics. *)
let public_reply_of_outcome ~turn_outcome ~reply =
  match (turn_outcome : Keeper_turn_outcome.t) with
  | Terminal_effect_settled -> None
  | Visible_reply | Continuation_checkpoint | Input_restart
  | Awaiting_gate_approval | No_visible_reply -> Some reply

let canonical_reply_payload_of_body ~redact_text body =
  let open Result.Syntax in
  let* fields =
    match Yojson.Safe.from_string body with
    | `Assoc fields -> Ok fields
    | _ -> Error Reply_payload_not_object
    | exception Yojson.Json_error parser_detail ->
      Error (Malformed_reply_json { parser_detail })
  in
  let* reply_raw = required_unique_string_field "reply" fields in
  let* outcome_label =
    required_unique_string_field Keeper_turn_outcome.wire_key fields
  in
  let* turn_outcome =
    match Keeper_turn_outcome.of_label outcome_label with
    | Some outcome -> Ok outcome
    | None -> Error Unknown_turn_outcome
  in
  let* turn_ref_raw =
    required_unique_string_field Keeper_turn_outcome.turn_ref_wire_key fields
  in
  let* turn_ref =
    match Ids.Turn_ref.of_string turn_ref_raw with
    | Some turn_ref -> Ok turn_ref
    | None -> Error Invalid_turn_ref
  in
  let* external_effect_target =
    (* A surface post can finish before the operation yields. Its delivery
       receipt remains evidence without overriding the continuation boundary
       or making the durable direct operation successful. *)
    let receipt_required, receipt_allowed =
      match turn_outcome with
      | Keeper_turn_outcome.Terminal_effect_settled -> true, true
      | Keeper_turn_outcome.Continuation_checkpoint -> false, true
      | Keeper_turn_outcome.Input_restart
      | Keeper_turn_outcome.Visible_reply
      | Keeper_turn_outcome.Awaiting_gate_approval
      | Keeper_turn_outcome.No_visible_reply -> false, false
    in
    let values_of key =
      List.filter_map
        (fun (field, value) ->
           if String.equal field key then Some value else None)
        fields
    in
    match values_of Keeper_surface_post.delivery_target_wire_key with
    | [] ->
      if receipt_required
      then
        Error
          (Missing_payload_field Keeper_surface_post.delivery_target_wire_key)
      else Ok None
    | [ value ] ->
      if not receipt_allowed
      then
        Error
          (Invalid_external_effect_target
             (Printf.sprintf
                "present on turn_outcome %s"
                (Keeper_turn_outcome.to_label turn_outcome)))
      else (
        match Keeper_surface_post.delivery_target_of_yojson value with
        | Ok target -> Ok (Some target)
        | Error detail -> Error (Invalid_external_effect_target detail))
    | _ ->
      Error
        (Duplicate_payload_field Keeper_surface_post.delivery_target_wire_key)
  in
  let visible_reply =
    match public_reply_of_outcome ~turn_outcome ~reply:reply_raw with
    | None -> "" (* The public wire requires a reply string beside its typed outcome. *)
    | Some reply -> redact_text reply
  in
  let payload_json =
    `Assoc (assoc_replace "reply" (`String visible_reply) fields)
  in
  Ok
    { payload_json
    ; turn_outcome
    ; turn_ref
    ; external_effect_target
    ; visible_reply
    ; poll_body = Yojson.Safe.to_string payload_json
    }
;;

(* Which part of the reply contract the projection refused. The detail keeps
   the producer's own sentence; this says what the screen can match on. *)
let reply_contract_field_of_payload_error
  : canonical_reply_payload_error -> Keeper_request_failure.reply_contract_field
  = function
  | Malformed_reply_json _
  | Reply_payload_not_object
  | Missing_payload_field _
  | Duplicate_payload_field _
  | Invalid_payload_field_type _ -> Keeper_request_failure.Reply_payload
  | Unknown_turn_outcome -> Keeper_request_failure.Turn_outcome
  | Invalid_turn_ref -> Keeper_request_failure.Turn_ref
  | Invalid_external_effect_target _ -> Keeper_request_failure.External_effect_target
;;

let persisted_error_reply err =
  let detail =
    match Keeper_request_failure.sanitize_person_text (String.trim err) with
    | "" -> "unknown error"
    | trimmed -> trimmed
  in
  "Keeper request failed: " ^ detail

let turn_ref_of_body_opt body =
  try
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
      (match List.filter (fun (key, _) -> String.equal key "turn_ref") fields with
       | [ (_, `String raw) ] -> Ids.Turn_ref.of_string raw
       | _ -> None)
    | _ -> None
  with
  | Yojson.Json_error _ -> None

(* The two answers this returns are causes, not sentences: the contract
   refused the payload, or the turn produced nothing to show. *)
let direct_reply_terminal_error ?(has_visible_blocks = false) payload_json_opt visible_reply
  : Keeper_request_failure.cause option
  =
  let empty_direct_reply =
    Keeper_request_failure.No_visible_reply
      { stage = Keeper_request_failure.Terminal_projection
      ; had_blocks = has_visible_blocks
      }
  in
  match Keeper_turn_outcome.of_reply_payload payload_json_opt with
  | Error error ->
    Some
      (Keeper_request_failure.Reply_contract_rejected
         { field = Keeper_request_failure.Turn_outcome
         ; detail =
             "Keeper reply contract error: "
             ^ Keeper_turn_outcome.decode_error_to_string error
         })
  | Ok turn_outcome ->
    (match
       turn_outcome, String_util.trim_nonempty visible_reply, has_visible_blocks
     with
     | Keeper_turn_outcome.Continuation_checkpoint, _, _ -> None
     | Keeper_turn_outcome.Input_restart, _, _ -> None
     | Keeper_turn_outcome.Terminal_effect_settled, _, _ -> None
     | Keeper_turn_outcome.Awaiting_gate_approval, _, _ -> None
     | Keeper_turn_outcome.No_visible_reply, _, true -> None
     | Keeper_turn_outcome.Visible_reply, None, true -> None
     | Keeper_turn_outcome.No_visible_reply, _, false -> Some empty_direct_reply
     | Keeper_turn_outcome.Visible_reply, None, false -> Some empty_direct_reply
     | Keeper_turn_outcome.Visible_reply, Some _, _ -> None)

let persisted_reply_blocks ~reply ~turn_outcome media_blocks =
  match turn_outcome, media_blocks with
  | Keeper_turn_outcome.Continuation_checkpoint, Some media_blocks ->
    Some
      (Keeper_chat_blocks.Status
         { kind = Keeper_chat_blocks.Continuation_checkpoint }
       :: media_blocks)
  | Keeper_turn_outcome.Continuation_checkpoint, None ->
    Some
      [ Keeper_chat_blocks.Status
          { kind = Keeper_chat_blocks.Continuation_checkpoint }
      ]
  | Keeper_turn_outcome.Awaiting_gate_approval, Some media_blocks ->
    Some
      (Keeper_chat_blocks.Status
         { kind = Keeper_chat_blocks.Awaiting_gate_approval }
       :: media_blocks)
  | Keeper_turn_outcome.Awaiting_gate_approval, None ->
    Some
      [ Keeper_chat_blocks.Status
          { kind = Keeper_chat_blocks.Awaiting_gate_approval }
      ]
  | Keeper_turn_outcome.Visible_reply, Some media_blocks ->
    Some (Keeper_chat_blocks.parse_text_to_blocks reply @ media_blocks)
  | Keeper_turn_outcome.Visible_reply, None -> None
  | ( Keeper_turn_outcome.Input_restart
    | Keeper_turn_outcome.Terminal_effect_settled
    | Keeper_turn_outcome.No_visible_reply ), media_blocks -> media_blocks

(* Only a canonical reply can supply a confirmed delivery target. An
   unsuccessful later projection cannot undo the work it acknowledged. *)
let projection_failure_issue (reply : canonical_reply_payload) =
  let evidence = match reply.external_effect_target with
    | Some _ -> Connector_laws.Committed
    | None -> Connector_laws.Uncertain
  in
  Connector_laws.notice Unspecified evidence

type keeper_stream_terminal_status =
  | Stream_done of canonical_reply_payload
  | Stream_error of Keeper_chat_notice.t
  | Stream_rejected of Keeper_chat_notice.t

type keeper_request_terminal_status =
  | Request_stream of keeper_stream_terminal_status

let keeper_stream_terminal_status_to_string = function
  | Stream_done _ -> "done"
  | Stream_error _ -> "error"
  | Stream_rejected _ -> "rejected"
;;

let keeper_request_terminal_status_to_string = function
  | Request_stream status -> keeper_stream_terminal_status_to_string status
;;

let keeper_request_terminal_status_is_routine = function
  | Request_stream (Stream_done _) -> true
  | Request_stream (Stream_error _ | Stream_rejected _) -> false
;;

(* Events [push_worker_event] adds to the [worker_events] queue for
   [consume_worker_events] to read in order. A terminal result is staged with
   [stage_completion] and a client disconnect is signalled with
   [signal_client_disconnected]; neither is queued. *)
type keeper_stream_worker_event =
  | Stream_runtime_attempt_started of
      Keeper_chat_events.runtime_attempt_scope_disposition
      * string
      * int
  | Stream_event of int * Agent_core.Types.sse_event
  | Stream_native_tool_progress of int * int * string option * Runtime_native_tools.progress
  | Stream_native_tool_completion of int * int * string option * Runtime_native_tools.completion
  | Stream_chat_event of Keeper_chat_events.keeper_chat_event

and keeper_stream_completion =
  | Completion_terminal of
      { status : keeper_stream_terminal_status
      ; body : string
      ; queued_outcome : queued_turn_outcome option
      }

and queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | No_visible_reply
  | Missing_turn_ref
  | Transcript_persist_failed
  | Stream_projection_failed

and queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Failed of
      { kind : queued_turn_failure_kind
      ; detail : string
      }

type turn_submission =
  | Owner_operation of
      { operation_id : Keeper_owner.Chat_operation.Operation_id.t
      ; admission_token : Keeper_turn_dispatch_authority.token
      ; execution_sw : Eio.Switch.t
      ; surface : Surface_ref.t
      ; speaker : Keeper_chat_store.speaker
      ; conversation_id : string option
      ; external_message_id : string option
      ; workspace_id : string option
      ; extra_mentions : Keeper_identity.Keeper_id.t list
      ; passive_quote : Keeper_chat_store.passive_quote option
      ; dashboard_sender : Authz_types.User_id.t option
      ; input_writers : Outside_text_writer.identity list
          (* Whose words the turn's rendered input carries. The turn adds
             them to its session record before it runs. *)
      ; input_marker : Keeper_input_marker.t
          (* The mark the rendered input's host lines open with. The turn
             names it in the Admitted Request Source. *)
      ; chat_writer : Keeper_chat_writer.t
          (* The judgment the turn's input speaker was built from. The turn
             owner and the principal read the same one. *)
      }

let queued_turn_failure_kind_to_string = function
  | Turn_failed -> "turn_failed"
  | Turn_cancelled -> "turn_cancelled"
  | No_visible_reply -> "no_visible_reply"
  | Missing_turn_ref -> "missing_turn_ref"
  | Transcript_persist_failed -> "transcript_persist_failed"
  | Stream_projection_failed -> "stream_projection_failed"

(* Total mapping into the closed operation-ledger vocabulary; the queued kind's
   full name still travels in the failure detail. *)
let chat_operation_failure_kind_of_queued = function
  | Turn_failed -> Keeper_chat_operation.Turn_exception
  | Turn_cancelled -> Keeper_chat_operation.Turn_cancelled
  | No_visible_reply | Missing_turn_ref -> Keeper_chat_operation.Turn_invariant
  | Transcript_persist_failed | Stream_projection_failed ->
    Keeper_chat_operation.Delivery_failed

let queued_delivery_outcome_of_turn_ref = function
  | Some turn_ref ->
      Delivered { outcome_ref = Ids.Turn_ref.to_string turn_ref }
  | None ->
      Failed
        { kind = Missing_turn_ref
        ; detail =
            "queued turn persisted a reply but the reply payload had no valid turn_ref"
        }

let committed_delivery_outcome ~turn_ref = function
  | Error persist_error -> Error persist_error
  | Ok () -> Ok (queued_delivery_outcome_of_turn_ref turn_ref)

let empty_reply_delivery_plan ~has_visible_blocks ~has_tool_calls =
  if has_visible_blocks
  then `Visible_blocks
  else if has_tool_calls
  then `Tool_calls_only
  else `Failure

(* A settled terminal tool already owns the delivery. Its tool record is
   persisted without a second assistant row, even when the source run contains
   diagnostic prose. Pending control boundaries still preserve their words.
   An input restart has no words to keep: the operation runs again from its
   input, and the row that answers is the next attempt's. *)
let control_turn_delivery ~turn_outcome ~spoken =
  match (turn_outcome : Keeper_turn_outcome.t), spoken with
  | (Continuation_checkpoint | Awaiting_gate_approval), spoken ->
    `Assistant_row (Option.value spoken ~default:"")
  | (Terminal_effect_settled | Input_restart), _ -> `Tool_calls_only
  | (Visible_reply | No_visible_reply), spoken ->
    (* Reached by their own arms, which carry the same answer for words. *)
    `Assistant_row (Option.value spoken ~default:"")

type keeper_stream_bridge_state = Keeper_chat_agent_core_stream_bridge.state

type translated_keeper_stream_event =
  Keeper_chat_agent_core_stream_bridge.translated_event =
  { bridge_state : keeper_stream_bridge_state
  ; chat_events : Keeper_chat_events.keeper_chat_event list
  }

let empty_keeper_stream_bridge_state ~generation () = Keeper_chat_agent_core_stream_bridge.empty_state ~generation ()
let translate_agent_core_stream_event = Keeper_chat_agent_core_stream_bridge.translate

(* Provider events that already passed the request's
   [Keeper_stream_text_redaction.Scoped] redactor, each under the stream scope
   it names, through the bridge and onto the chat bus in order. *)
let publish_stream_events ~redact_text ~base_dir ~publish bridge_state scoped_events =
  List.fold_left
    (fun bridge_state (stream_scope, evt) ->
       let translated =
         translate_agent_core_stream_event ~redact_text ~base_dir ~stream_scope
           bridge_state evt
       in
       List.iter publish translated.chat_events;
       translated.bridge_state)
    bridge_state scoped_events

(* The stored attachments the asker sent: each request attachment's own id,
   or the attachment route its data points at. Attachment blocks are already
   among the request attachments after hydration, and an image URL block is
   an http(s) location, never a stored attachment. Text is never searched
   for ids. *)
let canonical_user_attachment_ids (payload : keeper_chat_stream_request) =
  List.fold_left
    (fun ids (att : Keeper_chat_store.attachment) ->
       let named =
         match Attachment_store.id_of_reference att.id with
         | Some _ as id -> id
         | None -> Attachment_store.id_of_reference att.data
       in
       match named with
       | Some id when not (List.mem id ids) -> ids @ [ id ]
       | Some _ | None -> ids)
    [] payload.attachments

(* The attachments a tool call stored, as its committed row's typed
   [made_attachments] field names them. The call's output text is never
   scanned: an id a tool merely quoted is not a file it made. *)
let tool_result_attachment_ids ~dated_store_root ~keeper_name ~execution_id =
  Server_tool_made_attachments.by_execution ~dated_store_root ~keeper_name [ execution_id ]
    execution_id

(* The issue comes from this publisher, even when the journal failed to
   append its row. A prior segment's last event cannot identify this turn. *)
let publish_turn_failure events ~issue ~message outcome =
  Keeper_chat_events.publish events Text_message_end;
  Keeper_chat_events.publish events (Keeper_chat_events.event_error ~issue message);
  outcome, Some issue

(* [user_row_origin] and [submission] are required labelled arguments. Every
   caller presents the typed transcript provenance and execution ownership
   selected at its persistence boundary; this function never infers either
   from a connector label or message content. *)
let process_single_turn_with_outcome_ref ~on_turn_ref ~batch_binding ~user_row_origin ~submission
    ~state ~clock ~thread_id ~continuation_channel ~closed
    ~client_disconnects
    ~payload ~run_id ~message_id ~agent_name
    ~(events : Keeper_chat_events.t) =
  let record_turn_ref turn_ref =
    Option.iter (fun f -> f turn_ref) on_turn_ref
  in
  let base_path = (Mcp_server.workspace_config state).base_path in
  let redaction =
    Keeper_secret_redaction.snapshot ~base_path ~keeper_name:payload.name
  in
  let redact_text = Keeper_secret_redaction.redact_text redaction in
  let task_source = match submission with
    | Owner_operation {operation_id; _} -> Keeper_native_task_journal.Operation operation_id in
  let child_journal = Keeper_child_content_journal.create ~base_path
      ~keeper_name:payload.name ~source:task_source ~redact_text in
  let task_journal = Keeper_native_task_journal.create ~base_path
      ~keeper_name:payload.name ~source:task_source ~redact_text in
  let content_generation = Keeper_chat_events.publish_with_sequence events
    (Run_started { run_id; thread_id }) in
  Option.iter (fun (operation_id, execution_id) ->
    Keeper_chat_events.publish events (Batch_bound {operation_id; execution_id})) batch_binding;
  List.iter
    (fun attachment_id ->
       Keeper_chat_events.publish events
         (Attachment_emitted
            { attachment_id
            ; role = Keeper_chat_events.Attachment_user
            ; tool_call_id = None
            ; caption = None
            }))
    (canonical_user_attachment_ids payload);
  Keeper_chat_events.publish events
    (Text_message_start { message_id; role = Assistant });
  let completed_stream_lifecycle =
    [ Keeper_chat_store.Run_started
    ; Keeper_chat_store.Text_message_start
    ; Keeper_chat_store.Text_message_end
    ; Keeper_chat_store.Run_finished
    ]
  in
  let errored_stream_lifecycle =
    [ Keeper_chat_store.Run_started
    ; Keeper_chat_store.Text_message_start
    ; Keeper_chat_store.Text_message_end
    ; Keeper_chat_store.Run_error
    ]
  in
  let direct_message = direct_message_of_request payload in
  (* Stream model text deltas live with per-delta redaction. The typed AGENT_CORE
     bridge owns per-provider-message state so only the final provider
     message controls terminal resend suppression; canonical terminal content
     always comes from the assembled AGENT_CORE response carried by [body]. *)
  let worker_events = Eio.Stream.create worker_events_buffer_size in
  let worker_completion, worker_completion_resolver = Eio.Promise.create () in
  let client_disconnect, client_disconnect_resolver = Eio.Promise.create () in
  let terminal_delivery_mu = Eio.Mutex.create () in
  let staged_completion = ref None in
  let terminal_pushed = Atomic.make false in
  let client_disconnected = Atomic.make false in
  let stream_projection_done, stream_projection_done_resolver =
    Eio.Promise.create ()
  in
  let signal_stream_projection_done () =
    (* fire-and-forget: completion is idempotent and may race disconnect cleanup. *)
    ignore (Eio.Promise.try_resolve stream_projection_done_resolver () : bool)
  in
  (* Hands [completion] to the queue reader by resolving [worker_completion].
     Only the first call takes effect. *)
  let publish_completion completion =
    Eio.Mutex.use_rw ~protect:true terminal_delivery_mu (fun () ->
      if not (Atomic.get terminal_pushed)
      then (
        Atomic.set terminal_pushed true;
        ignore
          (Eio.Promise.try_resolve worker_completion_resolver completion : bool)))
  in
  (* Keeps [completion] for [publish_inline_completion] to publish when the
     turn ends. The queue reader sees nothing until then, and a later call
     replaces an earlier one. *)
  let stage_completion completion =
    Eio.Mutex.use_rw ~protect:true terminal_delivery_mu (fun () ->
      if not (Atomic.get terminal_pushed) then staged_completion := Some completion)
  in
  let await_projection_cutoff () =
    let cutoff =
      Eio.Fiber.first
        ~combine:(fun left right ->
          match left, right with
          | `Terminal, _ | _, `Terminal -> `Terminal
          | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
        (fun () ->
           let (_ : keeper_stream_completion) = Eio.Promise.await worker_completion in
           `Terminal)
        (fun () ->
           Eio.Promise.await client_disconnect;
           `Client_disconnected)
    in
    (cutoff :> [ `Added | `Client_disconnected | `Terminal ])
  in
  let observe_stream_event_cutoff reason =
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string StreamProjectionEventCutoff)
      ~labels:[ "reason", reason ]
      ()
  in
  let signal_client_disconnected () =
    Atomic.set client_disconnected true;
    let (_ : bool) = Eio.Promise.try_resolve client_disconnect_resolver () in
    ()
  in
  let push_worker_event (event : keeper_stream_worker_event) =
    if !closed
    then observe_stream_event_cutoff "writer_closed"
    else if Atomic.get terminal_pushed
    then observe_stream_event_cutoff "terminal"
    else if Atomic.get client_disconnected
    then observe_stream_event_cutoff "client_disconnected"
    else (
      match
        Eio.Fiber.first
          ~combine:(fun left right ->
            match left, right with
            | `Added, _ | _, `Added -> `Added
            | `Terminal, _ | _, `Terminal -> `Terminal
            | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
          (fun () ->
             Eio.Stream.add worker_events event;
             `Added)
          await_projection_cutoff
      with
      | `Added -> ()
      | `Terminal -> observe_stream_event_cutoff "terminal"
      | `Client_disconnected ->
        observe_stream_event_cutoff "client_disconnected")
  in
  (* The typed surface is the write-side truth; the label
     [chat_source] is its derivation, used for metric labels. *)
  let chat_surface =
    match submission with
    | Owner_operation { surface; _ } -> surface
  in
  let chat_source = Surface_ref.lane_label chat_surface in
  (* Authority derives from the arrival route. A non-empty
     [channel_user_id] means an arbitrary external person on that channel;
     a channel label without a user id (e.g. dashboard Copilot Dock) is
     still an authenticated dashboard operator, so it keeps Owner authority
     while recording the Gate surface label. *)
  let chat_speaker : Keeper_chat_store.speaker =
    match submission with
    | Owner_operation { speaker; _ } -> speaker
  in
  let operation_delivery_coordinates =
    match submission with
    | Owner_operation { conversation_id; external_message_id; workspace_id; _ } ->
      conversation_id, external_message_id, workspace_id
  in
  let operation_extra_mentions =
    match submission with
    | Owner_operation { extra_mentions; _ } -> extra_mentions
  in
  let operation_passive_quote =
    match submission with
    | Owner_operation { passive_quote; _ } -> passive_quote
  in
  let operation_dashboard_sender =
    match submission with
    | Owner_operation { dashboard_sender; _ } -> dashboard_sender
  in
  let queue_operation_id () =
    match submission with
    | Owner_operation { operation_id; _ } ->
      Keeper_chat_delivery_identity.Request_id.of_string
        (Keeper_owner.Chat_operation.Operation_id.to_string operation_id)
  in
  let queue_delivery_key () =
    queue_operation_id ()
    |> Result.map (fun operation_id ->
      Keeper_chat_delivery_identity.Operation operation_id)
  in
  let pending_direct_continuation () =
    match submission with
    | Owner_operation {operation_id; _} ->
      Keeper_direct_gate_continuation.pending ~base_path ~keeper_name:payload.name ~operation_id
  in
  (* Capture this attempt's incoming identity before dispatch consumes it. *)
  let resumed_from = pending_direct_continuation () |> Result.map (function
      | Some (Keeper_direct_gate_continuation.Bound_checkpoint reference) ->
        Some (Keeper_semantic_execution.Agent_core reference)
      | Some (Keeper_direct_gate_continuation.Bound_official_client checkpoint) ->
        Some (Keeper_semantic_execution.Official_client checkpoint)
      | Some (Keeper_direct_gate_continuation.Input_wait _)
      | Some (Keeper_direct_gate_continuation.Input_restart _)
      | Some Keeper_direct_gate_continuation.Checkpoint_reconciliation | None -> None) in
  let persist_operation_attempt ~settlement ?(tool_calls=[]) ?blocks ?turn_ref
      ?reply_capture ?stream_lifecycle () =
    let open Result.Syntax in
    let* resumed_from = resumed_from in
    let* operation_id = match submission with
      | Owner_operation {operation_id; _} ->
        Keeper_chat_delivery_identity.Request_id.of_string
          (Keeper_chat_operation.Operation_id.to_string operation_id) in
    let conversation_id, _, _ = operation_delivery_coordinates in
    Server_keeper_operation_transcript.persist ~base_dir:base_path
      ~keeper_name:payload.name ~operation_id ~resumed_from ~settlement ~tool_calls
      ~surface:chat_surface ?conversation_id ?blocks ?turn_ref ?reply_capture ?stream_lifecycle ()
  in
  let append_queued_user_row_once () =
    let open Result.Syntax in
    let* delivery_key = queue_delivery_key () in
    let conversation_id, external_message_id, workspace_id =
      operation_delivery_coordinates
    in
    match user_row_origin with
    | Keeper_chat_store.Needs_append ->
      Keeper_chat_store.append_user_message_once
        ~base_dir:base_path
        ~keeper_name:payload.name
        ~delivery_key
        ~content:payload.message
        ~attachments:payload.attachments
        ~surface:chat_surface
        ~speaker:chat_speaker
        ?conversation_id
        ?external_message_id
        ?workspace_id
        ?sender_workspace_id:(Keeper_continuation_channel.slack_sender_team_id continuation_channel)
        ?dashboard_sender:operation_dashboard_sender
        ?passive_quote:operation_passive_quote
        ~mention_policy:(Keeper_chat_operation_payload.mention_policy chat_surface)
        ~extra_mentions:operation_extra_mentions
        ()
      |> Result.map (fun _ -> ())
    | Keeper_chat_store.Already_persisted_upstream -> Ok ()
  in
  let append_queued_assistant_once ~content ?(tool_calls = []) ?blocks ?turn_ref
      ?reply_capture () =
    persist_operation_attempt
      ~settlement:(Server_keeper_operation_transcript.Reply content)
      ~tool_calls ?blocks ?turn_ref ?reply_capture ~stream_lifecycle:completed_stream_lifecycle ()
  in
  let append_queued_request_failure_once ?(tool_calls = []) ?blocks ?turn_ref
      ?failure_kind content =
    persist_operation_attempt
      ~settlement:(Server_keeper_operation_transcript.Request_failed { content; failure_kind })
      ~tool_calls ?blocks ?turn_ref ~stream_lifecycle:errored_stream_lifecycle ()
  in
  let append_queued_tool_calls_once ?turn_ref tool_calls =
    persist_operation_attempt ~settlement:Server_keeper_operation_transcript.Runtime_deferred
      ~tool_calls ?turn_ref ()
  in
  (* Collect generated media from the same stream so the assistant
     turn can persist it as reload-visible chat blocks. The bridge surfaces this
     media live over SSE; the persist site records it durably (see the persist arm
     below). Content-addressed, so the two persists reuse one file. *)
  let worker_media_accum = Keeper_stream_media_accum.create () in
  (* The same stream carries this turn's tool calls. Without collecting them the
     persist site below has nothing to pass as [?tool_calls], so history rows
     hold no tool rows and a reload loses the tool timeline the live stream
     showed. *)
  let worker_tool_accum = Keeper_stream_tool_accum.create () in
  let publish_tool_stream_protocol_error ?quarantined_occurrence kind detail =
    push_worker_event
      (Stream_chat_event
         (Keeper_chat_events.Agent_core_stream_protocol_error
            { kind
            ; quarantined_occurrence
            ; index = None
            ; tool_call_id = None
            ; event_type = None
            ; reason = Some detail
            ; raw_bytes = None
            }))
  in
  let on_event evt =
    Keeper_stream_tool_accum.on_event worker_tool_accum evt;
    let stream_scope =
      Keeper_stream_tool_accum.current_stream_scope worker_tool_accum
    in
    Keeper_stream_media_accum.on_event ~stream_scope worker_media_accum evt;
    push_worker_event (Stream_event (stream_scope, evt));
    (* The live bridge consumes the same raw event next and is the sole SSE
       protocol-error producer. Drain the durable collector's matching audit
       records without publishing a duplicate assistant diagnostic. *)
    let _drained_protocol_errors =
      Keeper_stream_tool_accum.take_protocol_errors worker_tool_accum
    in
    ()
  in
  let publish_tool_result_attachments ~tool_call_id ~execution_id =
    let dated_store_root =
      Workspace.dated_store_root (Mcp_server.workspace_config state)
    in
    List.iter
      (fun attachment_id ->
         push_worker_event
           (Stream_chat_event
              (Keeper_chat_events.Attachment_emitted
                 { attachment_id
                 ; role = Keeper_chat_events.Attachment_tool
                 ; tool_call_id
                 ; caption = None
                 })))
      (tool_result_attachment_ids ~dated_store_root
         ~keeper_name:payload.name ~execution_id)
  in
  let on_tool_stream_observation observation =
    let result =
      match observation with
      | Keeper_hooks_agent_core.Provider_retry_observed {attempt; retry} ->
        push_worker_event
          (Stream_chat_event (Keeper_chat_events.Provider_retry_observed {attempt; retry}));
        Ok ()
      | Keeper_hooks_agent_core.Runtime_attempt_started
          { runtime_id; lane_attempt_index; _ } ->
        Keeper_stream_media_accum.start_runtime_attempt worker_media_accum;
        let previous_scope =
          Keeper_stream_tool_accum.start_runtime_attempt worker_tool_accum
        in
        push_worker_event
          (Stream_runtime_attempt_started
             (previous_scope, runtime_id, lane_attempt_index));
        Ok ()
      | Keeper_hooks_agent_core.Turn_collected { turn; tool_source_map } ->
        Keeper_stream_tool_accum.seal_turn worker_tool_accum ~turn
          ~tool_source_map
        |> Result.map (List.iter (fun event -> push_worker_event (Stream_chat_event event)))
      | Keeper_hooks_agent_core.Turn_restored { turn; response; tool_source_map } ->
        Keeper_stream_tool_accum.seal_restored_turn worker_tool_accum ~turn
          ~response ~tool_source_map
      | Keeper_hooks_agent_core.Child_content_observed {attempt; observation} ->
          (* Received child snapshots commit independently of worker queue,
             client disconnect and root lifecycle closure. No chat-bus publish. *)
          Eio.Cancel.protect (fun () ->
            Keeper_child_content_journal.observe child_journal ~attempt observation
            |> Keeper_child_content_journal.report ~keeper_name:payload.name);
          Ok ()
      | Keeper_hooks_agent_core.Native_task_observed {attempt; bound} ->
          (* Independent receiver journal, including after root stream closure.
             Persistence failure is not a tool occurrence mapping failure.
             The provider-emitted task event must reach the journal and the
             health report even when an operator cancellation lands mid-append. *)
          Eio.Cancel.protect (fun () ->
            Keeper_native_task_journal.observe task_journal ~attempt bound
            |> Keeper_native_task_journal.report ~keeper_name:payload.name);
          Ok ()
      | Keeper_hooks_agent_core.Native_tool_progress {block_index; tool_call_id; progress} ->
        push_worker_event (Stream_native_tool_progress
          (Keeper_stream_tool_accum.current_stream_scope worker_tool_accum, block_index, tool_call_id, progress));
        Ok ()
      | Keeper_hooks_agent_core.Native_tool_completion {block_index; tool_call_id; completion} ->
        push_worker_event (Stream_native_tool_completion
          (Keeper_stream_tool_accum.current_stream_scope worker_tool_accum, block_index, tool_call_id, completion));
        Ok ()
      | Keeper_hooks_agent_core.Official_tool_result { block_index; tool_call_id; execution_id } ->
        (match Keeper_stream_tool_accum.record_official_execution_id worker_tool_accum
                 ~block_index ~tool_call_id ~execution_id with
         | Error _ as error -> error
         | Ok occurrence ->
           let tool_call_id_opt =
             if String.trim tool_call_id = "" then None else Some tool_call_id
           in
           push_worker_event (Stream_chat_event (Keeper_chat_events.Tool_result_ready
             { occurrence; tool_call_id = Some tool_call_id; execution_id; is_error = None }));
           publish_tool_result_attachments ~tool_call_id:tool_call_id_opt ~execution_id;
           Ok ())
      | Keeper_hooks_agent_core.Turn_closed_without_sources { turn } ->
        Keeper_stream_tool_accum.close_turn_without_sources worker_tool_accum ~turn
    in
    match result with
    | Ok () -> ()
    | Error detail ->
      Log.Keeper.warn ~keeper_name:payload.name
        "keeper chat tool stream occurrence mapping was rejected: %s"
        detail;
      publish_tool_stream_protocol_error
        Keeper_chat_events.Tool_occurrence_mapping_invalid
        detail;
      (* [Turn_collected] and [Turn_restored] are the final exact
         pre-execution authority. A bad mapping must fail the AfterTurn hook
         before stage_output can dispatch a side effect; warning-only would execute an occurrence the stream
         cannot identify. Official-client [Turn_closed_without_sources] runs
         after its own tool loop, but a contradictory close is still a turn
         protocol failure rather than a state to normalize. *)
      failwith ("tool stream occurrence mapping rejected: " ^ detail)
  in
  let on_tool_result_ready ~tool_call_id ~turn ~planned_index ~execution_id ~is_error =
    match
      Keeper_stream_tool_accum.record_execution_id worker_tool_accum
        ~tool_call_id ~turn ~planned_index ~execution_id
    with
    | Ok occurrence ->
      let tool_call_id =
        if String.trim tool_call_id = "" then None else Some tool_call_id
      in
      push_worker_event
        (Stream_chat_event
           (Keeper_chat_events.Tool_result_ready
              { occurrence; tool_call_id; execution_id; is_error }));
      publish_tool_result_attachments ~tool_call_id ~execution_id
    | Error detail ->
      (* The runtime-aware wrapper invokes this callback only for the exact
         Agent Core candidate attempt whose pre-execution sidecar can satisfy
         the coordinate contract. Official producers use their explicit block
         receipt observation instead. Once an Agent Core tool log committed, a failed
         occurrence join must abort the turn; publishing a diagnostic and
         returning would let chat persistence claim terminal success without
         its canonical execution. *)
      Log.Keeper.warn ~keeper_name:payload.name
        "keeper chat tool execution identity was not joined: %s"
        detail;
      publish_tool_stream_protocol_error
        Keeper_chat_events.Tool_occurrence_mapping_invalid
        detail;
      failwith ("tool execution occurrence join rejected: " ^ detail)
  in
  let approval_gate =
    approval_gate_for_speaker chat_speaker ~create:(fun () ->
      Keeper_tool_approval_gate.create
        ~origin:(Keeper_tool_approval_gate.origin_of_channel ~keeper_name:payload.name continuation_channel)
        ~registry:(Keeper_tool_approval_registry.shared ())
        ~late_approvals:(Keeper_late_approval.shared ())
        ~publish:(fun event -> push_worker_event (Stream_chat_event event))
        ~redact_text:(Keeper_secret_redaction.redact_approval_text redaction)
        ~clock
        ~base_path
        ~keeper_name:payload.name
        ~timeout_sec:(Keeper_config.keeper_tool_approval_timeout_sec_opt ()))
  in
  let accumulated_media_blocks () =
    match
      Keeper_stream_media_accum.to_chat_blocks ~base_dir:base_path
        worker_media_accum
    with
    | [] -> None
    | media_blocks -> Some media_blocks
  in
  (* [err] is [Keeper_request_failure.summary] of the cause its producer
     built. The row carries that text. *)
  let publish_tool_transcript_bindings tool_calls =
    let open Result.Syntax in
    let* resumed_from = resumed_from in
    let* operation_id = queue_operation_id () in
    let* events =
      Server_keeper_operation_transcript.committed_tool_events ~operation_id ~resumed_from tool_calls
    in
    List.iter (fun event -> push_worker_event (Stream_chat_event event)) events;
    Ok ()
  in
  let persist_failure_reply ?failure_kind ?blocks ?turn_ref err =
    (* The failure marker is typed, not an utterance: it renders for the
       operator but does not advance the lane watermark, so the user
       message it failed to answer stays pending for the keeper's next
       turn — and the keeper never reads the error as its own words. Any
       completed media block was already delivered live, so a failure must
       retain it for reload just as a successful terminal does. *)
    Option.iter record_turn_ref turn_ref;
    let blocks =
      match blocks with
      | Some _ -> blocks
      | None -> accumulated_media_blocks ()
    in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ChatTransportFailures)
      ~labels:[ ("keeper", payload.name); ("source", chat_source) ]
    ();
    let content = persisted_error_reply err in
    let tool_calls =
      Keeper_stream_tool_accum.to_tool_calls_for_failure worker_tool_accum
    in
    let persisted =
      append_queued_request_failure_once ~tool_calls ?blocks ?turn_ref ?failure_kind content
    in
    Result.bind persisted (fun () -> publish_tool_transcript_bindings tool_calls)
  in
  (* A turn that the Owner stops, or that an operator interrupt or an
     exception ends, leaves [run_turn] without [persist_failure_reply]: the
     Owner writes its own failure row. The tools it already ran keep their
     rows by the rule a failed turn uses: sealed calls stay, the unsealed
     provider scope is quarantined. *)
  let persist_ran_tool_calls () =
    let tool_calls =
      Keeper_stream_tool_accum.to_tool_calls_for_failure worker_tool_accum
    in
    Result.map (fun () -> tool_calls) (append_queued_tool_calls_once tool_calls)
  in
  let persist_failed_outcome detail =
    Failed
      { kind = Transcript_persist_failed
      ; detail = Keeper_request_failure.sanitize_person_text detail
      }
  in
  let ended_turn_outcome kind detail =
    match Result.bind (persist_ran_tool_calls ()) publish_tool_transcript_bindings with
    | Ok () -> Failed { kind; detail }
    | Error persist_error -> persist_failed_outcome persist_error
  in
  let run_turn request_sw =
    let start_time = Tool_timing.start () in
        let finish_projection_failure ?turn_ref kind (failure : Keeper_request_failure.t) =
          let detail = Keeper_request_failure.summary failure in
          let failure_kind = Keeper_request_failure.failure_kind failure in
          let persisted = persist_failure_reply ~failure_kind ?turn_ref detail in
          let queued_outcome =
            match persisted with
            | Ok () -> Some (Failed { kind; detail })
            | Error persist_error -> Some (persist_failed_outcome persist_error)
          in
          stage_completion
            (Completion_terminal
               { status = Stream_error (Keeper_chat_notice.of_request failure); body = detail; queued_outcome });
          Tool_result.error
            ~failure_class:Tool_result.Runtime_failure
            ~tool_name:"masc_keeper_msg"
            ~start_time
            detail
        in
        let operation_id, admission_token, input_writers, input_marker, chat_writer =
          match submission with
          | Owner_operation
              { operation_id; admission_token; input_writers; input_marker; chat_writer; _ } ->
            operation_id, admission_token, input_writers, input_marker, chat_writer
        in
        let payload_identity =
          let direct_target =
            Keeper_invocation_contract.direct_message_target_name direct_message
          in
          if String.equal payload.name direct_target && String.trim payload.name <> ""
          then Ok ()
          else
            Error
              { Keeper_request_failure.cause =
                  Keeper_request_failure.Chat_identity_mismatch
              }
        in
        (* Whether a keeper can take a turn lives in the registry, not on
           disk. [ensure_keeper_exists] downstream reads meta, which an
           unregistered keeper still has, so the user row committed first and
           the turn then failed on the registry miss — and the raw
           [keeper_turn_resources_unavailable] payload was what the person saw
           in their own chat, stored durably beside their message (#25529).
           A missing process-local entry covers both the brief pre-autoboot
           window and a stopped keeper, so the response names only that
           observed fact and offers both retry and start. *)
        let keeper_is_registered =
          if Keeper_registry.is_registered ~base_path payload.name
          then Ok ()
          else
            Error
              { Keeper_request_failure.cause =
                  Keeper_request_failure.Keeper_not_registered { keeper = payload.name }
              }
        in
        let operation_prepare =
          Result.bind keeper_is_registered (fun () ->
            Result.bind payload_identity (fun () ->
              append_queued_user_row_once ()
              |> Result.map_error (fun detail ->
                   { Keeper_request_failure.cause =
                       Keeper_request_failure.User_row_unpersisted { detail }
                   })))
        in
        let dispatch_result =
          match operation_prepare with
          | Error _ as error -> error
          | Ok () ->
           (try
            let result =
              execute_keeper_stream_tool_streaming
                ~sw:request_sw
                ~clock
                state ~agent_name ~message:direct_message
                ~input_speaker:(input_speaker_of_request ~chat_writer payload) ~chat_writer
                ~input_writers ~input_marker ~on_event
                ~on_tool_stream_observation
                ~on_tool_result_ready
                ?approval_gate
                ~continuation_channel ~on_text_delta:(fun _ -> ())
                ~operation_id ~admission_token
            in
            Ok result
          with
          | Eio.Cancel.Cancelled _ as e -> raise e
          | exn ->
              let exn_repr = Printexc.to_string exn in
              Log.Keeper.warn "keeper_stream: streaming dispatch raised: %s" exn_repr;
              (* A second non-streaming dispatch is a distinct asynchronous
                 turn whose submission acknowledgement returns before its
                 events. Retrying here can duplicate provider/tool effects,
                 while the outer transcript has already consumed its
                 accumulator. Terminalize the original streaming attempt;
                 [persist_failure_reply] retains sealed call evidence and media
                 already completed, while quarantining the failed unsealed
                 provider scope. *)
              Error
                { Keeper_request_failure.cause =
                    Keeper_request_failure.Raised
                      { site = Keeper_request_failure.Stream_streaming_call
                      ; exn = exn_repr
                      }
                })
        in
        match dispatch_result with
        | Ok { disposition = (Tool_result.Completed () | Tool_result.Deferred ())
             ; body; reply_capture; _ } ->
          (match canonical_reply_payload_of_body ~redact_text body with
           | Error error ->
             let detail = canonical_reply_payload_error_to_string error in
             let internal_detail =
               match error with
               | Malformed_reply_json { parser_detail } ->
                 redact_text parser_detail
               | Reply_payload_not_object
               | Missing_payload_field _
               | Duplicate_payload_field _
               | Invalid_payload_field_type _
               | Unknown_turn_outcome
               | Invalid_turn_ref
               | Invalid_external_effect_target _ -> detail
             in
             Log.Keeper.error
               "keeper_stream: canonical terminal projection rejected keeper=%s error=%s"
               payload.name
               internal_detail;
             let turn_ref = turn_ref_of_body_opt body in
             finish_projection_failure
               ?turn_ref
               Stream_projection_failed
               { Keeper_request_failure.cause =
                   Keeper_request_failure.Reply_contract_rejected
                     { field = reply_contract_field_of_payload_error error; detail }
               }
           | Ok canonical_reply ->
            let payload_json_opt = Some canonical_reply.payload_json in
            let body = canonical_reply.poll_body in
            let turn_ref = Some canonical_reply.turn_ref in
            Option.iter record_turn_ref turn_ref;
            let visible_reply = canonical_reply.visible_reply in
            (* Attach any generated media (accumulated from
               this turn's stream) as reload-visible chat blocks so a dashboard
               reload shows media-only replies too, not just text-bearing
               replies. *)
            let blocks =
              persisted_reply_blocks ~reply:visible_reply
                ~turn_outcome:canonical_reply.turn_outcome
                (accumulated_media_blocks ())
            in
            let has_visible_blocks = Option.is_some blocks in
            (match
               direct_reply_terminal_error ~has_visible_blocks payload_json_opt
                 visible_reply
             with
             | Some cause ->
                 let failure = { Keeper_request_failure.cause } in
                 let err = Keeper_request_failure.summary failure in
                 let failure_kind = Keeper_request_failure.failure_kind failure in
                 let queued_outcome =
                   match persist_failure_reply ~failure_kind ?turn_ref err with
                   | Ok () -> Some (Failed { kind = Turn_failed; detail = err })
                   | Error persist_error ->
                     Some (persist_failed_outcome persist_error)
                 in
                 stage_completion
                   (Completion_terminal
                      { status = Stream_error (Keeper_chat_notice.of_request failure)
                      ; body = err
                      ; queued_outcome
                      });
                 Tool_result.error
                   ~failure_class:Tool_result.Runtime_failure
                   ~tool_name:"masc_keeper_msg"
                   ~start_time
                   err
             | None ->
                 let tool_calls =
                   Keeper_stream_tool_accum.to_tool_calls worker_tool_accum
                 in
                 let persist_assistant_reply ?reply_capture ~assistant_content () =
                   append_queued_assistant_once
                     ~content:assistant_content
                     ~tool_calls
                     ?blocks
                     ?turn_ref
                     ?reply_capture
                     ()
                 in
                 let persist_tool_calls_only () =
                   if tool_calls = []
                   then Ok ()
                   else append_queued_tool_calls_once ?turn_ref tool_calls
                 in
                 let delivered_after_persist persisted =
                   match
                     committed_delivery_outcome ~turn_ref persisted
                   with
                   | Ok queued_outcome ->
                       Result.map
                         (fun () -> Some queued_outcome)
                         (publish_tool_transcript_bindings tool_calls)
                   | Error _ as error -> error
                 in
                 let turn_outcome = canonical_reply.turn_outcome in
                 let delivery_result =
                   match pending_direct_continuation () with
                   | Error detail -> Error detail
                   | Ok (Some _) -> persist_tool_calls_only () |> delivered_after_persist
                   | Ok None ->
                   let spoken =
                     if String.trim visible_reply = "" then None else Some visible_reply
                   in
                   match turn_outcome, spoken with
                   | ( ( Keeper_turn_outcome.Continuation_checkpoint
                       | Keeper_turn_outcome.Input_restart
                       | Keeper_turn_outcome.Awaiting_gate_approval
                       | Keeper_turn_outcome.Terminal_effect_settled ) as
                       control_outcome )
                   , spoken -> (
                       (* [persisted_reply_blocks] always returns [Some _] for
                          [Continuation_checkpoint] (a typed status block), so
                          [has_visible_blocks] is always true for it: a
                          checkpoint turn always persists a delivered assistant
                          row plus the status block — including turns that also
                          produced tool calls and turns carrying a
                          direct-delivery checkpoint. There is no
                          tool-calls-only or user-only continuation path.

                          What the row carries is [control_turn_delivery]'s
                          answer, so the words survive here and in its tests
                          together. *)
                       match
                         control_turn_delivery ~turn_outcome:control_outcome
                           ~spoken
                       with
                       | `Assistant_row assistant_content ->
                           persist_assistant_reply ~assistant_content ()
                           |> delivered_after_persist
                       | `Tool_calls_only ->
                           Result.bind
                             (persist_tool_calls_only ())
                             (fun () ->
                                Result.map
                                  (fun () -> Some (queued_delivery_outcome_of_turn_ref turn_ref))
                                  (publish_tool_transcript_bindings tool_calls)))
                   | Keeper_turn_outcome.No_visible_reply, _
                   | Keeper_turn_outcome.Visible_reply, None ->
                       (match
                          empty_reply_delivery_plan ~has_visible_blocks
                            ~has_tool_calls:(tool_calls <> [])
                        with
                        | `Visible_blocks ->
                          persist_assistant_reply ~assistant_content:"" ()
                          |> delivered_after_persist
                        | `Tool_calls_only ->
                          Result.bind
                            (persist_tool_calls_only ())
                            (fun () ->
                               Result.map
                                 (fun () -> Some (queued_delivery_outcome_of_turn_ref turn_ref))
                                 (publish_tool_transcript_bindings tool_calls))
                        | `Failure ->
                          let failure =
                            { Keeper_request_failure.cause =
                                Keeper_request_failure.No_visible_reply
                                  { stage = Keeper_request_failure.Queued_delivery
                                  ; had_blocks = has_visible_blocks
                                  }
                            }
                          in
                          let detail = Keeper_request_failure.summary failure in
                          let failure_kind = Keeper_request_failure.failure_kind failure in
                          persist_failure_reply ~failure_kind ?turn_ref detail
                          |> Result.map (fun () ->
                                 Some (Failed { kind = No_visible_reply; detail })))
                   | Keeper_turn_outcome.Visible_reply, Some visible_reply ->
                       let turn_ref = canonical_reply.turn_ref in
                       let reply_capture =
                         match reply_capture with
                         | Some proof when Ids.Turn_ref.equal proof.turn_ref turn_ref -> proof
                         | Some _ ->
                           Log.Keeper.warn "Keeper reply capture turn differs from delivered turn";
                           { Keeper_reply_capture.turn_ref; availability = Unobserved }
                         | None ->
                           { Keeper_reply_capture.turn_ref; availability = Unobserved }
                       in
                       persist_assistant_reply ~reply_capture ~assistant_content:visible_reply ()
                       |> delivered_after_persist
                 in
                 (match delivery_result with
                  | Error persist_error ->
                      let persist_error =
                        Keeper_request_failure.sanitize_person_text persist_error
                      in
                      let queued_outcome =
                        Some (persist_failed_outcome persist_error)
                      in
                      stage_completion
                        (Completion_terminal
                           { status = Stream_error (projection_failure_issue canonical_reply)
                           ; body = persist_error
                           ; queued_outcome
                           });
                      Tool_result.error
                        ~failure_class:Tool_result.Runtime_failure
                        ~tool_name:"masc_keeper_msg"
                        ~start_time
                        persist_error
                  | Ok queued_outcome ->
                   (match queued_outcome with
                  | Some (Failed { kind; detail }) ->
                      let issue =
                        match kind with
                        | Turn_cancelled -> Keeper_chat_notice.interrupted
                        | Transcript_persist_failed -> Keeper_chat_notice.uncertain
                        | Turn_failed | No_visible_reply | Missing_turn_ref | Stream_projection_failed ->
                          Keeper_chat_notice.unspecified
                      in
                      stage_completion
                        (Completion_terminal
                           { status = Stream_error issue
                           ; body = detail
                           ; queued_outcome
                      });
                      Tool_result.error
                        ~failure_class:Tool_result.Runtime_failure
                        ~tool_name:"masc_keeper_msg"
                        ~start_time
                        detail
                  | Some (Delivered _) | None ->
                      stage_completion
                        (Completion_terminal
                           { status = Stream_done canonical_reply
                           ; body
                           ; queued_outcome
                           });
                      (match payload_json_opt with
                       | Some data ->
                           Tool_result.make_ok
                             ~tool_name:"masc_keeper_msg"
                             ~start_time
                             ~data
                             ()
                       | None ->
                           Tool_result.ok
                             ~tool_name:"masc_keeper_msg"
                             ~start_time
                             body)))))
        | Ok { disposition = Tool_result.Failed dispatch_failure_class
             ; body = err; terminal_failure; _ } ->
            let failure_kind, turn_ref, issue =
              match terminal_failure with
              | Some (failure, turn_ref) ->
                Keeper_request_failure.failure_kind failure, turn_ref, Keeper_chat_notice.of_request failure
              | None ->
                let fallback_kind, issue =
                  match dispatch_failure_class with
                  | Tool_result.Operator_cancelled ->
                    Keeper_request_failure.Failure_kind.Cancelled, Keeper_chat_notice.interrupted
                  | Tool_result.Dependency_unavailable
                  | Tool_result.Policy_rejection
                  | Tool_result.Runtime_failure
                  | Tool_result.Workflow_rejection ->
                    Keeper_request_failure.Failure_kind.No_answer, Keeper_chat_notice.unspecified
                in
                fallback_kind, None, issue
            in
            let persisted = persist_failure_reply ~failure_kind ?turn_ref err in
            let queued_outcome =
              match persisted with
              | Ok () ->
                (* #28810 / #28868 review P0: the dispatch classifies an
                   operator interrupt as [Operator_cancelled]; every other
                   failure class stays a crash-shaped [Turn_failed]. *)
                let kind =
                  match dispatch_failure_class with
                  | Tool_result.Operator_cancelled -> Turn_cancelled
                  | Tool_result.Dependency_unavailable
                  | Tool_result.Policy_rejection
                  | Tool_result.Runtime_failure
                  | Tool_result.Workflow_rejection -> Turn_failed
                in
                Some (Failed { kind; detail = err })
              | Error persist_error ->
                Some (persist_failed_outcome persist_error)
            in
            stage_completion
              (Completion_terminal
                 { status = Stream_error issue; body = err; queued_outcome });
            Tool_result.error
              ~failure_class:dispatch_failure_class
              ~tool_name:"masc_keeper_msg"
              ~start_time
              err
        | Error failure ->
            let err = Keeper_request_failure.summary failure in
            let failure_kind = Keeper_request_failure.failure_kind failure in
            let persisted = persist_failure_reply ~failure_kind err in
            let queued_outcome =
              match persisted with
              | Ok () -> Some (Failed { kind = Turn_failed; detail = err })
              | Error persist_error ->
                Some (persist_failed_outcome persist_error)
            in
            stage_completion
              (Completion_terminal
                 { status = Stream_error (Keeper_chat_notice.of_request failure); body = err; queued_outcome });
            Tool_result.error
              ~failure_class:Tool_result.Runtime_failure
              ~tool_name:"masc_keeper_msg"
              ~start_time
              err
  in
  let publish_inline_completion () =
    match !staged_completion with
    | Some completion -> publish_completion completion
    | None ->
      let detail =
        "queued Keeper turn ended without staging a terminal projection"
      in
      publish_completion
        (Completion_terminal
           { status = Stream_error Keeper_chat_notice.unspecified
           ; body = detail
           ; queued_outcome = Some (Failed { kind = Turn_failed; detail })
           })
  in
  let request_id =
    match submission with
    | Owner_operation { execution_sw; operation_id; _ } ->
      (try
         Eio.Fiber.fork ~sw:execution_sw (fun () ->
           (match Eio.Switch.run (fun request_sw -> run_turn request_sw) with
            | _ -> publish_inline_completion ()
            | exception (Eio.Cancel.Cancelled _ as exn) ->
              let bt = Printexc.get_raw_backtrace () in
              (* Cancellation is in flight, so the write runs protected and
                 its commit events are not published: [push_worker_event] can
                 wait for buffer space, and a stop must not wait on a reader.
                 A deadline would not shorten the stop: the store write runs
                 in a systhread that cancellation cannot end once submitted.
                 A failure of the write is logged here and never replaces the
                 cancellation this arm re-raises. *)
              let not_kept detail =
                Log.Keeper.error ~keeper_name:payload.name
                  "keeper_stream: tool rows of the cancelled turn were not kept: %s"
                  detail
              in
              (match Eio.Cancel.protect persist_ran_tool_calls with
               | Ok (_ : Keeper_chat_store.tool_call list) -> ()
               | Error detail -> not_kept detail
               | exception write_exn -> not_kept (Printexc.to_string write_exn));
              Printexc.raise_with_backtrace exn bt
            | exception exn when Keeper_registry_types.is_operator_interrupt exn ->
              (* Typed operator cancellation (#28810): the interrupt fails
                 the turn switch and the [Switch.run] boundary re-raises it
                 here — bare or combined ([Multiple]/[Finally_raised],
                 #28868 review). A cancelled turn, not a crash. *)
              let detail = Keeper_registry_types.operator_interrupt_detail in
              stage_completion
                (Completion_terminal
                   { status = Stream_error Keeper_chat_notice.interrupted
                   ; body = detail
                   ; queued_outcome = Some (ended_turn_outcome Turn_cancelled detail)
                   });
              publish_inline_completion ()
            | exception exn ->
              let detail =
                Keeper_request_failure.summary
                  { Keeper_request_failure.cause =
                      Keeper_request_failure.Raised
                        { site = Keeper_request_failure.Stream_turn_body
                        ; exn = Printexc.to_string exn
                        }
                  }
              in
              stage_completion
                (Completion_terminal
                   { status = Stream_error Keeper_chat_notice.unspecified
                   ; body = detail
                   ; queued_outcome = Some (ended_turn_outcome Turn_failed detail)
                   });
              publish_inline_completion ()));
         Some (Keeper_owner.Chat_operation.Operation_id.to_string operation_id)
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         let failure =
           { Keeper_request_failure.cause =
               Keeper_request_failure.Raised
                 { site = Keeper_request_failure.Stream_submit
                 ; exn = Printexc.to_string exn
                 }
           }
         in
         let body = Keeper_request_failure.summary failure in
         let failure_kind = Keeper_request_failure.failure_kind failure in
         let queued_outcome =
           match persist_failure_reply ~failure_kind body with
           | Ok () -> Some (Failed { kind = Turn_failed; detail = body })
           | Error persist_error ->
             Some (persist_failed_outcome persist_error)
         in
         publish_completion
           (Completion_terminal
              { status = Stream_rejected (Keeper_chat_notice.of_request failure)
              ; body
              ; queued_outcome
              });
         None)
  in
  (match client_disconnects, request_id with
   | None, _ | _, None -> ()
   | Some (disconnect_sw, disconnects), Some request_id ->
       Eio.Fiber.fork ~sw:disconnect_sw (fun () ->
         match
         Eio.Fiber.first
           ~combine:(fun left right ->
             match left, right with
             | `Projection_done, _ | _, `Projection_done -> `Projection_done
             | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
           (fun () ->
               Eio.Stream.take disconnects;
               `Client_disconnected)
             (fun () ->
               Eio.Promise.await stream_projection_done;
               `Projection_done)
         with
         | `Projection_done -> ()
         | `Client_disconnected ->
             if not (Atomic.get terminal_pushed) then begin
               Atomic.set client_disconnected true;
               Log.Keeper.info
                 "keeper_stream: client disconnected keeper=%s request_id=%s; request continues, replay with since_seq"
                 payload.name request_id;
               signal_client_disconnected ()
             end));
  let publish_terminal ~status ?(message = "") () =
    let message = redact_text message in
    let status_label = keeper_request_terminal_status_to_string status in
    if keeper_request_terminal_status_is_routine status
    then
      (match request_id with
       | Some request_id ->
         Log.Keeper.info
           "keeper_stream: request terminal keeper=%s request_id=%s status=%s"
           payload.name request_id status_label
       | None ->
         Log.Keeper.info
           "keeper_stream: request terminal before acceptance keeper=%s status=%s"
           payload.name status_label)
    else
      (match request_id with
       | Some request_id ->
         Log.Keeper.warn
           "keeper_stream: request terminal keeper=%s request_id=%s status=%s message=%s"
           payload.name request_id status_label message
       | None ->
         Log.Keeper.warn
           "keeper_stream: request rejected before acceptance keeper=%s status=%s message=%s"
           payload.name status_label message);
      ()
  in
  let next_worker_projection () =
    if Atomic.get client_disconnected
    then `Client_disconnected
    else (
      match Eio.Stream.take_nonblocking worker_events with
      | Some event -> `Worker_event event
      | None ->
        Eio.Fiber.first
          ~combine:(fun left right ->
            match left, right with
            | `Worker_event _, _ -> left
            | _, `Worker_event _ -> right
            | `Completion _, _ -> left
            | _, `Completion _ -> right
            | `Client_disconnected, `Client_disconnected -> `Client_disconnected)
          (fun () -> `Worker_event (Eio.Stream.take worker_events))
          (fun () ->
             let completion_or_disconnect =
               Eio.Fiber.first
                 ~combine:(fun left right ->
                   match left, right with
                   | `Completion _, _ -> left
                   | _, `Completion _ -> right
                   | `Client_disconnected, `Client_disconnected ->
                     `Client_disconnected)
                 (fun () -> `Completion (Eio.Promise.await worker_completion))
                 (fun () ->
                    Eio.Promise.await client_disconnect;
                    `Client_disconnected)
             in
             (completion_or_disconnect
              :> [ `Client_disconnected
                  | `Completion of keeper_stream_completion
                  | `Worker_event of keeper_stream_worker_event
                  ])))
  in
  let quarantine_failed_stream bridge_state reason =
    if not (Keeper_stream_tool_accum.current_scope_is_sealed worker_tool_accum)
    then (
      let failed =
        Keeper_chat_agent_core_stream_bridge.fail_stream bridge_state
          ~reason:(redact_text reason)
      in
      List.iter (Keeper_chat_events.publish events) failed.chat_events)
  in
  (* The bridge redacts one delta at a time, and a secret split between two
     deltas matched neither half, so the journal stored it and every adapter
     published it. Provider events reach the bridge through one stream
     redactor per request instead; it holds back an unfinished line and
     releases it under its own stream scope. *)
  let stream_text = Keeper_stream_text_redaction.Scoped.create redaction in
  let publish_stream_events =
    publish_stream_events ~redact_text ~base_dir:base_path
      ~publish:(Keeper_chat_events.publish events)
  in
  let publish_held_stream_text bridge_state =
    publish_stream_events bridge_state
      (Keeper_stream_text_redaction.Scoped.flush stream_text)
  in
  let rec consume_worker_events bridge_state =
    let projection = next_worker_projection () in
    (* Text the redactor still holds arrived before the request ended or its
       reader left, so it is published before either is handled. *)
    let bridge_state =
      match projection with
      | `Completion _ | `Client_disconnected -> publish_held_stream_text bridge_state
      | `Worker_event _ -> bridge_state
    in
    match projection with
    | `Client_disconnected -> None, None
    | `Worker_event (Stream_event (stream_scope, evt)) ->
        consume_worker_events
          (publish_stream_events bridge_state
             (Keeper_stream_text_redaction.Scoped.on_event stream_text
                ~stream_scope evt))
    | `Worker_event
        (Stream_runtime_attempt_started
           (previous_scope, runtime_id, attempt_index)) ->
        let translated =
          Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
            ~runtime_id ~attempt_index ~previous_scope
            (publish_held_stream_text bridge_state)
        in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_native_tool_progress (stream_scope, block_index, tool_call_id, progress)) ->
        (* Native side observations are not model-content boundaries. Publishing
           one must not finalize a possibly incomplete secret held by [stream_text]. *)
        let translated = Keeper_chat_agent_core_stream_bridge.progress_native_tool
          ~redact_text ~stream_scope ~block_index ~tool_call_id progress bridge_state in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_native_tool_completion (stream_scope, block_index, tool_call_id, completion)) ->
        let translated = Keeper_chat_agent_core_stream_bridge.finish_native_tool
          ~redact_text ~stream_scope ~block_index ~tool_call_id completion
          bridge_state in
        List.iter (Keeper_chat_events.publish events) translated.chat_events;
        consume_worker_events translated.bridge_state
    | `Worker_event (Stream_chat_event event) ->
        let bridge_state =
          match event with
          | Keeper_chat_events.Tool_result_ready { occurrence; _ } ->
            Keeper_chat_agent_core_stream_bridge.record_tool_result bridge_state occurrence
          | Keeper_chat_events.Text_message_end | Keeper_chat_events.Agent_core_stream_connected
          | Keeper_chat_events.Agent_core_stream_ping | Keeper_chat_events.Run_started _
          | Keeper_chat_events.Batch_bound _ | Keeper_chat_events.Text_message_start _
          | Keeper_chat_events.Text_delta _ | Keeper_chat_events.External_effect_completed _
          | Keeper_chat_events.Run_finished _ | Keeper_chat_events.Event_error _
          | Keeper_chat_events.Reply_details _ | Keeper_chat_events.Continuation_checkpoint _
          | Keeper_chat_events.Provider_retry_observed _
          | Keeper_chat_events.Agent_core_runtime_attempt_started _
          | Keeper_chat_events.Agent_core_stream_message_start _
          | Keeper_chat_events.Agent_core_stream_message_delta _
          | Keeper_chat_events.Agent_core_stream_message_stop _
          | Keeper_chat_events.Agent_core_content_block_start _
          | Keeper_chat_events.Agent_core_content_block_stop _
          | Keeper_chat_events.Model_content_activity _
          | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _)
          | Keeper_chat_events.Agent_core_thinking_signature_delta _
          | Keeper_chat_events.Agent_core_media_delta _
          | Keeper_chat_events.Agent_core_stream_protocol_error _
          | Keeper_chat_events.Tool_call_start _ | Keeper_chat_events.Tool_call_admitted _ | Keeper_chat_events.Tool_call_args _
          | Keeper_chat_events.Tool_call_args_snapshot _ | Keeper_chat_events.Tool_call_end _
          | Keeper_chat_events.Native_tool_start _ | Keeper_chat_events.Native_tool_end (_, _)
          | Keeper_chat_events.Native_tool_progress (_, _)
          | Keeper_chat_events.Tool_approval_requested _
          | Keeper_chat_events.Tool_approval_settled _
          | Keeper_chat_events.Tool_transcript_committed _ | Keeper_chat_events.Link_block _
          | Keeper_chat_events.Attachment_emitted _
          | Keeper_chat_events.Image_block _ | Keeper_chat_events.Status_block _
          | Keeper_chat_events.Audio_block _ | Keeper_chat_events.Tool_context_block _ -> bridge_state
        in
        Keeper_chat_events.publish events event;
        consume_worker_events bridge_state
    | `Completion
        (Completion_terminal
        { status = ((Stream_error issue | Stream_rejected issue) as status)
        ; body = err
        ; queued_outcome
        }) ->
        let err = redact_text err in
        quarantine_failed_stream bridge_state err;
        publish_terminal ~status:(Request_stream status) ~message:err ();
        publish_turn_failure events ~issue ~message:err queued_outcome
    | `Completion (Completion_terminal
        { status = (Stream_done canonical_reply as status); queued_outcome; _ }) -> (
        try
          let visible_reply = canonical_reply.visible_reply in
          let turn_outcome = canonical_reply.turn_outcome in
          let suppress_terminal_reply =
            match turn_outcome with
            | Keeper_turn_outcome.Continuation_checkpoint
            | Keeper_turn_outcome.Input_restart
            | Keeper_turn_outcome.Terminal_effect_settled
            | Keeper_turn_outcome.Awaiting_gate_approval
            | Keeper_turn_outcome.No_visible_reply ->
                true
            | Keeper_turn_outcome.Visible_reply -> false
          in
          if
            (not suppress_terminal_reply)
            && not
                 (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text
                    bridge_state)
          then
            split_keeper_reply_chunks visible_reply
            |> List.iter (fun chunk ->
                   Keeper_chat_events.publish events (Text_delta {text=chunk; response=Server_text}));
          Keeper_chat_events.publish events
            (Reply_details
               { reply = visible_reply
               ; turn_outcome
               ; turn_ref = canonical_reply.turn_ref
               ; terminal_stream_scope = Keeper_chat_agent_core_stream_bridge.terminal_text_scope bridge_state
               });
          (match canonical_reply.external_effect_target with
           | Some target ->
             Keeper_chat_events.publish events
               (External_effect_completed { target })
           | None -> ());
          if
            Keeper_turn_outcome.equal turn_outcome
              Keeper_turn_outcome.Awaiting_gate_approval
          then
            Keeper_chat_events.publish events
              (Status_block
                 { kind = Keeper_chat_blocks.Awaiting_gate_approval });
          if
            Keeper_turn_outcome.equal turn_outcome
              Keeper_turn_outcome.Continuation_checkpoint
          then
            begin
              Keeper_chat_events.publish events
                (Status_block
                   { kind = Keeper_chat_blocks.Continuation_checkpoint });
              Keeper_chat_events.publish events
                (Continuation_checkpoint
                   { message = visible_reply; request_id })
            end;
          publish_terminal ~status:(Request_stream status) ();
          Keeper_chat_events.publish events Text_message_end;
          Keeper_chat_events.publish events (Run_finished { run_id });
          queued_outcome, None
        with
        | Eio.Cancel.Cancelled _ as e -> raise e
        | exn ->
            let issue = projection_failure_issue canonical_reply in
            let message = redact_text (Printexc.to_string exn) in
            publish_terminal ~status:(Request_stream (Stream_error issue)) ~message ();
            publish_turn_failure events ~issue ~message
              (Some (Failed { kind = Stream_projection_failed; detail = message })))
  in
  match consume_worker_events (empty_keeper_stream_bridge_state ~generation:content_generation ()) with
  | outcome ->
      signal_stream_projection_done ();
      outcome
  | exception exn ->
      signal_stream_projection_done ();
      raise exn

let process_single_turn ~batch_binding ~user_row_origin ~submission
    ~state ~clock ~thread_id ~continuation_channel ~closed
    ~client_disconnects
    ~payload ~run_id ~message_id ~agent_name
    ~events =
  process_single_turn_with_outcome_ref
    ~on_turn_ref:None
    ~batch_binding
    ~user_row_origin
    ~submission
    ~state
    ~clock
    ~thread_id
    ~continuation_channel
    ~closed
    ~client_disconnects
    ~payload
    ~run_id
    ~message_id
    ~agent_name
    ~events
  |> fst

(* Durable queue state owns the yield. A display/transcript failure after a
   committed deferral cannot fail_running a Queued row; a stale binding on a
   still-Running row cannot hide a terminal checkpoint-admission failure. *)
let operation_execution_of_outcome_with_ref ~failure_outcome_ref ~failure_issue
    ~operation_state ~pending_continuation ~outcome ~delivery =
  (* A state read can itself fail after the turn published its terminal.
     Keep that publication alongside whichever failure the Owner accepts. *)
  let failed ?outcome_ref kind detail =
    Keeper_owner.Operation_failed { kind; detail; issue = failure_issue; outcome_ref } in
  match operation_state () with
  | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
  | Ok Keeper_chat_operation.Queued ->
    (match pending_continuation () with
     | Ok (Some _) -> Keeper_owner.Operation_deferred
     | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
     | Ok None -> failed Keeper_chat_operation.Turn_invariant
         "queued operation has no committed continuation")
  | Ok (Keeper_chat_operation.Running _) ->
    (match outcome with
     | Some (Failed { kind; detail }) ->
       failed ?outcome_ref:failure_outcome_ref (chat_operation_failure_kind_of_queued kind)
         (queued_turn_failure_kind_to_string kind ^ ": " ^ detail)
     | None -> failed ?outcome_ref:failure_outcome_ref Keeper_chat_operation.Turn_invariant
         "Owner operation returned no terminal turn outcome"
     | Some (Delivered { outcome_ref }) ->
       match delivery with
       | Ok () -> Keeper_owner.Operation_succeeded { outcome_ref }
       | Error detail -> failed ~outcome_ref Keeper_chat_operation.Delivery_failed detail)
  | Ok (Keeper_chat_operation.Succeeded _ | Keeper_chat_operation.Failed _ | Keeper_chat_operation.Cancelled _) ->
    failed Keeper_chat_operation.Turn_invariant "claimed operation was already terminal"

let operation_execution_of_outcome ~failure_issue ~operation_state ~pending_continuation ~outcome ~delivery =
  operation_execution_of_outcome_with_ref
    ~failure_outcome_ref:None ~failure_issue
    ~operation_state
    ~pending_continuation
    ~outcome
    ~delivery

(* The mark of the turn a head operation opens: the host key under the
   workspace's .masc folder, made the first time a turn needs it. *)
let input_marker_of_operation ~base_path operation_id =
  Keeper_input_marker.load_or_create ~dir:(Common.masc_dir_from_base_path ~base_path)
  |> Result.map (fun key -> Keeper_input_marker.of_operation key operation_id)
  |> Result.map_error Keeper_input_marker.error_to_string

(* [chat_writer] is the head's judgment. A batch holds only members whose
   sources match but for the message id ([Keeper_chat_operation_batch]),
   so every member has the head's writer and route, and the head's one
   read builds every member's speaker. *)
let persist_batch_user_rows ~base_dir ~keeper_name ~input_marker ~chat_writer members =
  let open Result.Syntax in
  match members with
  | [] | [_] -> Ok None
  | _ -> List.fold_left (fun result (operation : Keeper_chat_operation.t) ->
      let* included = result in
      let* input = match operation.input with Some input -> Ok input
        | None -> Error "active batch member has no original input" in
      let* decoded = operation_payload_of_json
        ~base_path:base_dir
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path:base_dir)
        ~keeper_name ~operation_id:operation.operation_id ~input_marker ~chat_writer
        ~received_at:operation.created_at
        ~source:operation.source ~input ()
        |> Result.map_error operation_payload_error_to_string in
      let source = decoded.source in
      (* Attribute text before combining the members. A different member
         can supply the same string while this one's blocks omit it. *)
      let supplied_text =
        if Keeper_chat_operation_batch.supplies_message
             ~message:decoded.payload.message ~user_blocks:decoded.payload.user_blocks
        then Some decoded.payload.message
        else None
      in
      let included =
        { member_operation = operation.operation_id; supplied_text; entry = decoded.entry }
        :: included
      in
      match source.user_row_origin with
      | Keeper_chat_store.Already_persisted_upstream -> Ok included
      | Needs_append ->
        let* request_id = Keeper_chat_delivery_identity.Request_id.of_string
          (Keeper_chat_operation.Operation_id.to_string operation.operation_id) in
        Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
          ~content:decoded.payload.message ~attachments:decoded.payload.attachments
          ~surface:source.surface ~speaker:(chat_speaker_of_request decoded.payload)
          ?conversation_id:source.conversation_id ?external_message_id:source.external_message_id
          ?workspace_id:source.workspace_id
          ?sender_workspace_id:
            (Keeper_continuation_channel.slack_sender_team_id source.continuation_channel)
          ?dashboard_sender:(Keeper_chat_operation_payload.dashboard_writer source)
          ~mention_policy:(Keeper_chat_operation_payload.mention_policy source.surface)
          ~extra_mentions:source.extra_mentions ()
        |> Result.map (fun _ -> included)) (Ok []) members
    |> Result.map (fun included -> Some (List.rev included))
;;

type operation_wire_projection_mode =
  | Adapter_projects
  | Recorder_projects
  | No_observer_projection

let operation_wire_projection_mode_of_channel = function
  | Keeper_continuation_channel.Dashboard _
  | Keeper_continuation_channel.Gate _ -> Adapter_projects
  | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Slack _
  | Keeper_continuation_channel.Telegram _
  | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Keeper _ -> Recorder_projects
  | Keeper_continuation_channel.Unrouted _ -> No_observer_projection

(* What [read] makes of an operation's journal, or [none] after a warning
   naming [reader] when the journal cannot be read or [read] raises. A
   missing journal is an operation with nothing journaled yet: [none], with
   no warning. Never raises but for cancellation. *)
let from_journal ~base_path ~keeper_name ~operation_id ~reader ~none read =
  let path =
    Keeper_chat_event_log.journal_path ~base_dir:base_path ~keeper_name ~operation_id
  in
  let skipped detail =
    Log.Keeper.warn "keeper chat %s skipped operation=%s: %s" reader operation_id detail;
    none
  in
  match Keeper_chat_event_log.read_journal_path_result path with
  | Error Keeper_chat_event_log.Journal_missing -> none
  | Error (Journal_unreadable detail | Journal_corrupt detail) -> skipped detail
  | Error (Journal_unsupported_version version) ->
      skipped (Keeper_chat_event_log.version_mismatch_to_string version)
  | Ok entries ->
    (match read entries with
     | value -> value
     | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
     | exception exn -> skipped (Printexc.to_string exn))
;;

(* The projection each member's live projection starts from for a turn
   whose first event is [first_seq]: its journal before it, folded as a
   replay folds it. A turn a restart cut left its items open; the new turn's
   Run_started then closes them live with the replay's frames and positions
   (RFC-agui-1-0-conformance D2 「끊긴 item」). Both live paths start here:
   the recorder's observer projection and the Dashboard and Gate adapter.
   The journal holds public content, which the live projections also
   project, so the fold redacts nothing more. *)
let resumed_projections ~base_path ~keeper_name ~first_seq member_ids =
  List.map
    (fun member_id ->
      ( member_id
      , from_journal ~base_path ~keeper_name
          ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id)
          ~reader:"live projection resume" ~none:Server_keeper_chat_agui_projection.initial
          (Server_keeper_chat_replay.projection_before ~redact_text:Fun.id ~seq:first_seq) ))
    member_ids

let project_and_emit_operation_member ~base_path ~keeper_name ~redact_text ~seq ~ts
    ~member_id projection event =
  let member_event =
    Keeper_chat_operation_batch.event_for_member ~operation_id:member_id event
  in
  let projection, frames =
    Server_keeper_chat_agui_projection.project
      ~base_path ~seq ~timestamp:ts ~redact_text projection member_event
  in
  let operation_id = Keeper_chat_operation.Operation_id.to_string member_id in
  List.iter (fun (position, event) ->
    Keeper_chat_broadcast.operation_event
      ~keeper_name ~operation_id ~position:(Some position) ~event;
    publish_operation_live_event
      ~base_path ~keeper_name ~operation_id ~position:(Some position) event)
    frames;
  projection

(* An event's frames go into every observer's queue without suspending, and a
   queue that holds [Sse.stream_capacity] of them disconnects its observer.
   Events come in batches of any size, so the fibers that empty those queues
   get a turn after each event. An observer they cannot keep up for is still
   disconnected. *)
let let_observers_take = Eio.Fiber.yield

let create_operation_event_bus ~sw ~base_path ~keeper_name ~continuation_channel
    ~first_seq ?now ~journals () =
  let journal_redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
  let journal_redact_text = Keeper_secret_redaction.redact_text journal_redaction in
  let projection_mode = operation_wire_projection_mode_of_channel continuation_channel in
  (* Only the bus's recorder touches this, one batch at a time, after every
     member journal holds the batch. *)
  let observer_projections =
    ref
      (match projection_mode with
       | Recorder_projects ->
         resumed_projections ~base_path ~keeper_name ~first_seq (List.map fst journals)
       | Adapter_projects | No_observer_projection -> [])
  in
  let emit_to_observers ~seq ~ts public_event =
    (* [public_event] is already redacted via [Keeper_chat_events.public_content],
       so projection keeps [Fun.id] and isolates each member so an observer
       projection failure cannot interrupt journaling or connector delivery. *)
    observer_projections :=
      List.map (fun (member_id, projection) ->
        match
          project_and_emit_operation_member ~base_path ~keeper_name
            ~redact_text:Fun.id ~seq ~ts ~member_id projection public_event
        with
        | next_projection -> member_id, next_projection
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn ->
          Log.Keeper.warn ~keeper_name
            "keeper_stream: observer projection failed operation=%s seq=%d: %s"
            (Keeper_chat_operation.Operation_id.to_string member_id)
            seq
            (Printexc.to_string exn);
          member_id, projection)
        !observer_projections
  in
  let with_event transform (published : Keeper_chat_events.published) =
    { published with event = transform published.event }
  in
  let record batch =
    let public_batch =
      List.map
        (with_event (fun event ->
           Keeper_chat_events.mask_approval_values journal_redaction event
           |> Keeper_chat_events.public_content ~redact_text:journal_redact_text))
        batch
    in
    List.iter (fun (operation_id, journal) ->
      Keeper_chat_event_log.append_batch journal
        (List.map
           (with_event (Keeper_chat_operation_batch.event_for_member ~operation_id))
           public_batch))
      journals;
    match projection_mode with
    | Adapter_projects | No_observer_projection -> ()
    | Recorder_projects ->
      List.iter
        (fun ({ seq; ts; event } : Keeper_chat_events.published) ->
           emit_to_observers ~seq ~ts event;
           let_observers_take ())
        public_batch
  in
  Keeper_chat_events.create ~first_seq ?now ~recorder:{ sw; record } ()

let operation_executor ~state ~clock ~turn_reactions : Keeper_owner.operation_executor =
  let base_path = (Mcp_server.workspace_config state).base_path in
  fun ~sw ~keeper_name ~claim ->
  let failed ?outcome_ref kind detail =
    Keeper_owner.Operation_failed { kind; detail; issue = None; outcome_ref }
  in
  let execute_admitted admission_token =
    match claim () with
    | Error error ->
      failed Keeper_chat_operation.Store_unavailable (Keeper_owner.error_to_string error)
    | Ok None ->
      failed
        Keeper_chat_operation.No_queued_operation
        "Owner FIFO head disappeared before claim"
    | Ok (Some operation) ->
      (match Keeper_owner_registry.batch_operations
        ~base_path:(Mcp_server.workspace_config state).base_path ~keeper_name operation.operation_id with
       | Error error -> failed Keeper_chat_operation.Store_unavailable
           (Keeper_owner_registry.command_error_to_string error)
       | Ok batch_members ->
      Server_slack_turn_reactions.project turn_reactions ~keeper_name batch_members;
      (* A turn without its mark does not run: its host lines could not be
         told from a writer's. *)
      (match input_marker_of_operation ~base_path operation.operation_id with
       | Error detail -> failed Keeper_chat_operation.Store_unavailable detail
       | Ok input_marker ->
      (* Who wrote the message is read once for this turn, from the head:
         it opens the turn and builds every member's speaker. *)
      (match operation_chat_writer ~clock ~keeper_name operation.source with
       | Error error ->
         let kind, detail = operation_payload_failure error in
         failed kind detail
       | Ok (route, chat_writer) ->
      let pending_continuation () =
        Keeper_direct_gate_continuation.pending
          ~base_path:(Mcp_server.workspace_config state).base_path
          ~keeper_name ~operation_id:operation.operation_id
      in
      (* Select the admitted writer's channel route before recording user text. *)
      (match
         Server_connector_path.open_turn ~config:(Mcp_server.workspace_config state)
           ~keeper_name ~route ~chat_writer ~pending_continuation batch_members
       with
       | Error (Server_connector_path.Writer_refused Invocation_not_allowed) ->
         failed Keeper_chat_operation.Invalid_input "the queued writer is no longer admitted"
       | Error (Server_connector_path.Writer_refused Authorization_uncertain) ->
         failed Keeper_chat_operation.Store_unavailable "could not establish the queued writer"
       | Error (Server_connector_path.No_connector_path detail) ->
         Server_slack_turn_reactions.tell turn_reactions ~keeper_name operation
           Server_connector_path.no_connector_path_notice;
         failed Keeper_chat_operation.Invalid_input detail
       | Error (Server_connector_path.Continuation_unread detail) ->
         failed Keeper_chat_operation.Store_unavailable detail
       | Ok () ->
      (match persist_batch_user_rows ~base_dir:(Mcp_server.workspace_config state).base_path ~keeper_name ~input_marker ~chat_writer batch_members with
       | Error detail -> failed Keeper_chat_operation.Delivery_failed detail
       | Ok batch_inputs ->
      let member_ids = List.map (fun (member : Keeper_chat_operation.t) -> member.operation_id) batch_members in
      (match operation.input with
       | None ->
         failed
           Keeper_chat_operation.Invalid_input
           "Running Keeper chat operation has no execution input"
       | Some input ->
         (match
            operation_payload_of_json ~connector_source:(base_path, clock)
              ?batch:batch_inputs
              ~received_at:operation.created_at
              ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
              ~keeper_name
              ~operation_id:operation.operation_id
              ~input_marker
              ~chat_writer
              ~source:operation.source
              ~input ()
          with
          | Error error ->
            let kind, detail = operation_payload_failure error in
            failed kind detail
          | Ok operation_payload ->
            let payload = operation_payload.payload in
            let operation_id =
              Keeper_owner.Chat_operation.Operation_id.to_string operation.operation_id
            in
            (* Every request keeps its request-bound live and replay journal.
               Dashboard and Gate project AG-UI frames on their adapter
               subscriber; connector and Keeper-delegate channels consume the
               bus for their own delivery and project observer AG-UI frames
               in the bus's recorder, right after each journal append. *)
            let journals = List.map (fun member_id ->
              member_id, Keeper_chat_event_log.open_journal
                ~base_dir:(Mcp_server.workspace_config state).base_path
                ~keeper_name ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id) ()) member_ids in
            let first_seq =
              let open Result.Syntax in
              let* pending = pending_continuation ()
                |> Result.map_error (fun detail -> Keeper_chat_event_log.Journal_unreadable detail) in
              List.fold_left (fun result (_, journal) ->
                let* highest = result in
                let* next = Keeper_chat_event_log.next_sequence ~require_existing:(Option.is_some pending) journal in
                Ok (max highest next)) (Ok 0) journals in
            (match first_seq with
             | Error Keeper_chat_event_log.Journal_missing ->
               failed Keeper_chat_operation.Store_unavailable "operation journal cursor disappeared"
             | Error (Journal_unreadable detail | Journal_corrupt detail) ->
               failed Keeper_chat_operation.Store_unavailable detail
             | Error (Journal_unsupported_version version) ->
               failed Keeper_chat_operation.Store_unavailable
                 (Keeper_chat_event_log.version_mismatch_to_string version)
             | Ok first_seq ->
            let events =
              create_operation_event_bus ~sw ~base_path ~keeper_name
                ~continuation_channel:operation_payload.source.continuation_channel
                ~first_seq ~journals ()
            in
            let closed = ref false in
            let handover = Server_keeper_chat_handover.create () in
            (* One adapter owns the turn. Buffer only its typed upload
               receipts and publish them with the frozen owner and segment. *)
            let uploads = ref [] in
            let on_upload group = uploads := group :: !uploads in
            let observe_reply ?(failed = fun _ -> External_activity.Unconfirmed) channel =
              let observe =
                External_activity_capture.chat ~base_path ~keeper:keeper_name
                  ?room:(External_activity_capture.room operation_payload.source.surface)
                  ~key:(External_activity_capture.reply_key ~operation_id ~first_seq) channel in
              fun ~answer result ->
                (* The operation writes its answer to the conversation once,
                   under this id and the answer's turn; the timeline reads the
                   text from there. A status sent while the operation waits is
                   not that answer, so it points at nothing. *)
                let source =
                  Option.map (fun turn ->
                    External_activity.Operation_reply
                      { operation_id; turn_ref = Ids.Turn_ref.to_string turn })
                    answer
                in
                observe ?source ~uploads:(List.rev !uploads)
                  (External_activity.Reply
                    (match result with Ok () -> Confirmed | Error error -> failed error))
            in
            let observe_connector_reply =
              observe_reply ~failed:(function
                | Connector_laws.Nothing_visible -> External_activity.Not_sent
                | Possibly_visible -> External_activity.Unconfirmed)
            in
            let settle_delivery = Server_keeper_chat_handover.settle handover in
            let no_terminal_before_close =
              "Keeper turn closed its event bus without a terminal event"
            in
            (* Whatever ends an adapter — a terminal event, a failure, or an
               operator interrupt — it declares its departure on the way out,
               and the bus stops suspending the publisher on a full window.
               That is what lets an adapter return as soon as it is done
               instead of reading events it does not want. [reader_gone]
               suspends nowhere, so the cancelled arm reaches it too. *)
            let fork_adapter run =
              Eio.Fiber.fork ~sw (fun () ->
                Fun.protect
                  ~finally:(fun () -> Keeper_chat_events.reader_gone events)
                  (fun () ->
                     match run () with
                     | () -> ()
                     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
                     | exception exn ->
                       settle_delivery (Error (Printexc.to_string exn))))
            in
            (match operation_payload.source.continuation_channel with
             | Keeper_continuation_channel.Dashboard _
             | Keeper_continuation_channel.Gate _ ->
               fork_adapter (fun () ->
                 let redaction =
                   Keeper_secret_redaction.snapshot
                     ~base_path:(Mcp_server.workspace_config state).base_path
                     ~keeper_name
                 in
                 let redact_text = Keeper_secret_redaction.redact_text redaction in
                 let rec loop ~terminal_seen projections =
                   match Keeper_chat_events.subscribe_published events with
                   | Keeper_chat_events.Closed ->
                     if not terminal_seen then settle_delivery (Error no_terminal_before_close)
                   | Keeper_chat_events.Next { Keeper_chat_events.seq; ts; event } ->
                   let event = Keeper_chat_events.mask_approval_values redaction event in
                   let projections = List.map (fun (member_id, projection) ->
                     member_id,
                     project_and_emit_operation_member ~base_path ~keeper_name
                       ~redact_text ~seq ~ts ~member_id projection event) projections in
                   let is_terminal = Keeper_chat_run_signal.is_terminal event in
                   if is_terminal && not terminal_seen then settle_delivery (Ok ());
                   let_observers_take ();
                   loop ~terminal_seen:(terminal_seen || is_terminal) projections
                 in
                 loop ~terminal_seen:false
                   (resumed_projections ~base_path ~keeper_name ~first_seq member_ids))
             | Keeper_continuation_channel.Discord
                 { channel_id; parent_channel_id; guild_id; reply_to_message_id; _ } ->
               (match Env_config_discord.bot_token_opt () with
                | Some token ->
                  fork_adapter (fun () ->
                    let config = Mcp_server.workspace_config state in
                    let release_reply =
                      Server_connector_path.release_draft
                        ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
                        ~config ~keeper_name ~chat_writer ~operation_id
                        ~message:payload.message
                        ~route:operation_payload.source.continuation_channel
                    in
                    Keeper_chat_discord.adapter_loop ?release_reply ~base_path ~keeper_name ~parent_channel_id ~guild_id
                      ~on_upload ~on_visible_reply:(observe_connector_reply (Discord { guild_id }))
                      ~clock
                      ~token
                      ~channel_id
                      ?reply_to_message_id
                      ~events
                      ~on_send_result:(fun result ->
                        settle_delivery
                          (Result.map_error
                             (fun error ->
                                Format.asprintf "%a" Keeper_chat_discord.pp_error error)
                             result))
                      ())
                | None ->
                  settle_delivery (Error "DISCORD_BOT_TOKEN is not configured");
                  Keeper_chat_events.reader_gone events)
             | Keeper_continuation_channel.Slack
                 { channel_id; thread_ts; team_id; user_id; direct_messages_team_id; registration; _ } ->
               (match
                  Server_slack_delivery_token.await ~clock ~keeper_name
                with
                | Ok token ->
                  let initial_session_title =
                    Keeper_chat_slack.initial_session_title_of_turn
                      ~direct_messages_team_id
                      ~thread_ts
                      ~external_message_id:operation_payload.source.external_message_id
                      ~prompt:payload.message
                  in
                  (* An admitted operation may outlive its installation
                     or its writer's grant. Read both again inside each
                     attempt, including a retry after a Slack pause. *)
                  let permitted check () =
                    Slack_apps.permits_delivery ~keeper_name ~token (fun ~app_workspace ->
                      check (Runtime_account_access.keeper_access_environment ())
                        ~keeper:keeper_name ~app_workspace:(Some app_workspace)
                        operation_payload.source.continuation_channel)
                  in
                  let release_reply =
                    let config = Mcp_server.workspace_config state in
                    Server_connector_path.release_answer
                      ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
                      ~config ~keeper_name ~chat_writer ~operation_id
                      ~message:payload.message
                      ~route:operation_payload.source.continuation_channel
                      ~tell:(Server_slack_turn_reactions.tell turn_reactions ~keeper_name operation)
                  in
                  (* The original writer determines delivery rights. The patch
                     can independently hold a draft for either kind of writer. *)
                  let authorize =
                    match chat_writer with
                    | Slack_turn_admission_laws.Allowed _ ->
                      permitted Slack_sender_access.may_post_reply
                    | Guest -> permitted Slack_sender_access.may_post_guest_reply
                    | Not_slack | Zone_unreadable | Links_off | Refused | No_environment ->
                      (fun () -> false)
                  in
                  (* Only a private, directly delivered owner reply can
                     even need to wait for a Slack approval card. *)
                  let approval_registration =
                    match chat_writer, direct_messages_team_id, release_reply with
                    | Slack_turn_admission_laws.Allowed _, Some _, None -> registration
                    | Allowed _, _, _ | (Guest | Not_slack | Zone_unreadable | Links_off
                                       | Refused | No_environment), _, _ -> None
                  in
                  let interactive_tool_approval () =
                    Option.is_none release_reply && permitted Slack_sender_access.may_post_approval ()
                  in
                  fork_adapter (fun () ->
                    Keeper_chat_slack.adapter_loop
                      ~authorize ~release_reply
                      ~on_upload ~on_visible_reply:(observe_connector_reply
                        (External_activity_capture.post_channel `Slack ~channel_id
                           (Some operation_payload.source.continuation_channel)))
                      ~clock
                      ~token
                      ~channel:channel_id
                      ?thread_ts
                      ?recipient:
                        (Keeper_chat_slack.stream_recipient ~direct_messages_team_id
                           ~team_id ~user_id)
                      ?initial_session_title
                      ?approval_registration
                      ~interactive_tool_approval
                      ?approval_ingress:(Server_slack_in_process_gateway.approval_ingress ())
                      ~keeper_name
                      ~mentionable:
                        (match release_reply with
                         | Some _ -> []
                         | None -> Keeper_surface_post.slack_mentionable
                           ~additional_user_ids:
                             (Keeper_external_attention.slack_attention_user_ids ~channel_id
                                (Keeper_external_attention.load_recent_events ~base_path ~keeper_name)
                              @ Keeper_surface_post.observed_slack_channel_users
                                  ~keeper_name ~channel_id)
                           ~channel_id ~thread_ts
                           ~asker:user_id
                           (Keeper_chat_store.load ~base_dir:base_path ~keeper_name))
                      ~extra_mentionable:(fun () ->
                        Keeper_surface_post.observed_slack_channel_users
                          ~keeper_name ~channel_id)
                      ~events
                      ~base_path
                      ~on_send_result:(fun result ->
                        settle_delivery
                          (Result.map_error
                             (fun error ->
                                Format.asprintf "%a" Keeper_chat_slack.pp_error error)
                             result))
                      ())
                | Error token_error ->
                  settle_delivery (Error (Slack_app.token_error_to_string token_error));
                  Keeper_chat_events.reader_gone events)
             (* The asker is another Keeper, so the answer goes onto its own
                event queue rather than to a screen. Unlike the connector
                adapters there is nothing to stream: [Reply_details] carries
                the finalized visible reply in one event, so this loop only
                remembers it and commits once the run ends. A failed commit
                settles as a delivery failure, which is what marks the
                operation [Delivery_failed] instead of acknowledging an answer
                the asker never got. *)
             (* Messages.app cannot edit a message once it is sent, so there
                is no partial delivery to project and nothing for a streaming
                adapter to do: the reply goes out once, whole, when the run
                ends. That is the Keeper arm's shape rather than the Discord
                and Slack ones, which is why iMessage has no
                [Keeper_chat_*] adapter module beside theirs. *)
             | Keeper_continuation_channel.Telegram {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;_} ->
               let observe = observe_reply Telegram ~answer:None in
               fork_adapter (fun () ->
                 let load_blocks turn_ref =
                   let select (row:Keeper_chat_store.chat_message) =
                     row.role = Keeper_chat_store.Role.Assistant
                     && Option.fold ~none:false ~some:(Ids.Turn_ref.equal turn_ref) row.turn_ref in
                   Keeper_chat_store.load_captured_result ~select
                     ~base_dir:(Mcp_server.workspace_config state).base_path ~keeper_name
                   |> Result.map_error Keeper_chat_store.strict_decode_error_to_string
                   |> fun result -> Result.bind result (fun rows ->
                     match List.map Keeper_chat_store.captured_row_message rows with
                     | [row] when Option.fold ~none:false
                         ~some:(Keeper_telegram_coordinates.matches_surface ~bot_user_id ~chat_id
                           ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id) row.surface
                         && row.conversation_id = operation_payload.source.conversation_id -> Ok row.blocks
                     | [_] -> Error "Telegram terminal assistant destination differs from operation"
                     | [] -> Error "Telegram terminal assistant row is not persisted"
                     | _::_ -> Error "Telegram terminal assistant row is ambiguous") in
                 settle_delivery (Keeper_chat_telegram.deliver ~events ~load_blocks ~send:(fun messages ->
                   let sent = Channel_gate_telegram_state.send_message ~clock ~bot_user_id ~chat_id
                     ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id ~html:true ~messages ()
                     |> Result.map_error (Format.asprintf "%a" Channel_gate_telegram_state.pp_send_error) in
                   observe sent;
                   sent)))
             | Keeper_continuation_channel.Imessage { chat_guid; _ } ->
               let observe = observe_reply Imessage ~answer:None in
               (match Channel_gate_imessage_state.reply_target ~chat_guid with
                | Error detail ->
                  settle_delivery (Error detail);
                  Keeper_chat_events.reader_gone events
                | Ok target_chat_guid ->
                  fork_adapter (fun () ->
                    let rec loop reply =
                      match Keeper_chat_run_signal.read events with
                      | Keeper_chat_run_signal.Closed ->
                        settle_delivery (Error no_terminal_before_close)
                      | Keeper_chat_run_signal.Reply details ->
                        loop (Keeper_chat_run_signal.visible_text details)
                      | Keeper_chat_run_signal.Finished ->
                        settle_delivery
                          (match reply with
                           (* A run that produced no visible reply has been
                              delivered in full; sending an empty iMessage
                              would be worse than sending none. *)
                           | None -> Ok ()
                           | Some reply ->
                             let sent = Channel_gate_imessage_state.send_message
                               ~chat_guid:target_chat_guid ~content:reply ()
                               |> Result.map_error Imessage_applescript.error_to_string in
                             observe sent;
                             sent)
                      | Keeper_chat_run_signal.Failed { message; _ } ->
                        settle_delivery (Error message)
                      | Keeper_chat_run_signal.Progress -> loop reply
                    in
                    loop None))
             | Keeper_continuation_channel.Keeper { keeper_name = asked_by } ->
               fork_adapter (fun () ->
                 (* The answer goes into the asker's queue on this disk. A stop
                    waits for that write, so the asker's queue and this
                    operation's record agree on whether it was answered. *)
                 let commit terminal =
                   Server_keeper_chat_handover.commit handover (fun () ->
                     List.fold_left (fun prior member_id ->
                       let delivered = Keeper_delegate_completion_wake.deliver
                         ~base_path:(Mcp_server.workspace_config state).base_path ~asked_by
                         ~operation_id:(Keeper_chat_operation.Operation_id.to_string member_id)
                         ~delegate:keeper_name ~terminal () in
                       match prior, delivered with
                       | Error _, _ -> prior
                       | Ok (), result -> result) (Ok ()) member_ids)
                 in
                 let rec loop reply =
                   match Keeper_chat_run_signal.read events with
                   | Keeper_chat_run_signal.Closed ->
                     settle_delivery (Error no_terminal_before_close)
                   | Keeper_chat_run_signal.Reply details ->
                     loop (Keeper_chat_run_signal.visible_text details)
                   | Keeper_chat_run_signal.Finished ->
                     (match pending_continuation () with
                      | Ok (Some _) -> settle_delivery (Ok ())
                      | Error detail -> settle_delivery (Error detail)
                      | Ok None -> commit
                          (match reply with
                           | Some reply -> Keeper_event_queue.Delegate_replied reply
                           | None -> Keeper_event_queue.Delegate_no_reply))
                   | Keeper_chat_run_signal.Failed { message; _ } ->
                     settle_delivery (Error message)
                   | Keeper_chat_run_signal.Progress -> loop reply
                 in
                 loop None)
             | Keeper_continuation_channel.Unrouted { reason } ->
               settle_delivery (Error ("unrouted Keeper chat operation: " ^ reason));
               Keeper_chat_events.reader_gone events);
            let agent_name =
              if has_external_speaker payload
              then
                Gate_keeper_backend.agent_name_for_channel_actor
                  ~channel:payload.channel
                  ~channel_workspace_id:payload.channel_workspace_id
                  ~channel_user_id:payload.channel_user_id
              else operation_payload.source.submitted_by
            in
            let recorded_turn_ref = ref None in
            let run_turn () =
              process_single_turn_with_outcome_ref
                ~on_turn_ref:(Some (fun tr -> recorded_turn_ref := Some tr))
                ~batch_binding:(Option.map (fun (member : Keeper_chat_operation.batch_membership) ->
                  operation.operation_id, member.execution_id) operation.batch_membership)
                ~user_row_origin:(match batch_members with
                  | [] | [_] -> operation_payload.source.user_row_origin
                  | _ -> Keeper_chat_store.Already_persisted_upstream)
                ~submission:
                  (Owner_operation
                     { operation_id = operation.operation_id
                     ; admission_token
                     ; execution_sw = sw
                     ; surface = operation_payload.source.surface
                     ; speaker = chat_speaker_of_request payload
                     ; conversation_id = operation_payload.source.conversation_id
                     ; external_message_id = operation_payload.source.external_message_id
                     ; workspace_id = operation_payload.source.workspace_id
                     ; extra_mentions = operation_payload.source.extra_mentions
                     ; passive_quote = operation_payload.passive_quote
                     ; dashboard_sender =
                         Keeper_chat_operation_payload.dashboard_writer
                           operation_payload.source
                     ; input_writers = operation_payload.input_writers
                     ; input_marker = operation_payload.input_marker
                     ; chat_writer = operation_payload.chat_writer
                     })
                ~state
                ~clock
                ~thread_id:operation_payload.source.thread_id
                ~continuation_channel:operation_payload.source.continuation_channel
                ~closed
                ~client_disconnects:None
                ~payload
                ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id)
                ~message_id:("keeper-operation-message-" ^ operation_id)
                ~agent_name
                ~events
            in
            (* The turn is the bus's only publisher; when it returns, by value
               or by exception, nothing can publish again, so the bus closes
               here and the adapter's read ends. A cancelled child cancels the
               adapter as well, so a cancelled close changes nothing. *)
            let outcome, failure_issue =
              match run_turn () with
              | outcome ->
                Keeper_chat_events.close events;
                outcome
              | exception exn ->
                let bt = Printexc.get_raw_backtrace () in
                (try Keeper_chat_events.close events with
                 | Eio.Cancel.Cancelled _ -> ());
                Printexc.raise_with_backtrace exn bt
            in
            let delivery = Server_keeper_chat_handover.await handover in
            let operation_state () =
              Keeper_owner_registry.operation_of_draining_child
                ~base_path:(Mcp_server.workspace_config state).base_path ~keeper_name
                operation.operation_id
              |> Result.map_error Keeper_owner_registry.command_error_to_string
              |> fun result -> Result.bind result (function Some operation -> Ok operation.Keeper_chat_operation.state
                | None -> Error "claimed operation disappeared before settlement") in
            operation_execution_of_outcome_with_ref
              ~failure_issue
              ~failure_outcome_ref:(Option.map Ids.Turn_ref.to_string !recorded_turn_ref)
              ~operation_state ~pending_continuation ~outcome ~delivery))))))))

  in
  match
    Keeper_turn_dispatch_authority.run execute_admitted
  with
  | execution -> execution
;;

let journal_replay_frames ~base_path ~keeper_name ~operation_id ~resume =
  from_journal ~base_path ~keeper_name ~operation_id
    ~reader:("replay since_seq=" ^ Server_keeper_chat_replay.resume_to_string resume)
    ~none:[]
    (fun entries ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      List.map
        (fun (entry : Keeper_chat_event_log.journaled_event) ->
           { entry with event = Keeper_chat_events.mask_approval_values redaction entry.event })
        entries
      |> Server_keeper_chat_replay.replay ~base_path
           ~redact_text:(Keeper_secret_redaction.redact_text redaction) ~resume)
;;

(* The end of the run an operation is, built from its record
   (RFC-agui-1-0-conformance D2 「run 의 끝」): RUN_FINISHED for Succeeded and
   Cancelled, RUN_ERROR with the record's public failure for Failed, stamped
   with the completion time. The record holds no seq, so the frame has no
   position. [None] while the operation can still run, deferred or not. *)
let settled_run_end ~keeper_name (operation : Keeper_chat_operation.t) =
  let run_finished ~completed_at outcome =
    Ag_ui.run_finished ~timestamp:completed_at ~thread_id:(Ag_ui.keeper_thread_id keeper_name)
      ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id) ~outcome ()
  in
  match operation.state with
  | Queued | Running _ -> None
  | Succeeded { completed_at; _ } -> Some (completed_at, run_finished ~completed_at Run_succeeded)
  | Cancelled { completed_at } -> Some (completed_at, run_finished ~completed_at Run_cancelled)
  | Failed { completed_at; failure } ->
    Some
      ( completed_at
      , Ag_ui.run_error ~timestamp:completed_at
          ~message:(Keeper_chat_operation.public_failure_detail failure)
          ~code:(Keeper_chat_operation.failure_kind_to_string failure.kind) () )

let operation_run_end ~keeper_name operation =
  Option.map snd (settled_run_end ~keeper_name operation)

(* The frames that end an operation's run (RFC-agui-1-0-conformance D2
   「끊긴 item」): the ends of the items its journal left open, then the run's
   end from the record, both stamped with the completion time. A turn whose
   process stopped wrote no end; the restart puts the operation back in the
   queue when its native call was active, and a cancel can settle it there
   with that turn's items open. [None] while the operation can still run. *)
type run_close = { item_ends : Ag_ui.event list; run_end : Ag_ui.event }

let operation_run_close ~base_path ~keeper_name (operation : Keeper_chat_operation.t) =
  Option.map
    (fun (completed_at, run_end) ->
      let item_ends =
        from_journal ~base_path ~keeper_name
          ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation.operation_id)
          ~reader:"run end item close" ~none:[]
          (fun entries ->
            let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
            Server_keeper_chat_replay.open_item_ends ~base_path
              ~redact_text:(Keeper_secret_redaction.redact_text redaction)
              ~timestamp:completed_at entries)
      in
      { item_ends; run_end })
    (settled_run_end ~keeper_name operation)

(* What the settlement adds to the wire of one operation, in order. A failure
   it wrote to the journal goes as the frames replay projects at that seq:
   the ends of the items the turn left open and masc.KEEPER_TURN_FAILED. Then
   the run's end from the record, whatever the journal and the failure
   projection did: the record is committed before this hook runs. *)
let publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq
    (operation : Keeper_chat_operation.t) =
  let operation_id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
  let publish position event =
    Keeper_chat_broadcast.operation_event ~keeper_name ~operation_id ~position ~event;
    publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position event
  in
  Option.iter (fun seq ->
    journal_replay_frames ~base_path ~keeper_name ~operation_id
      ~resume:(Server_keeper_chat_replay.From_seq seq)
    |> List.iter (fun ((position : Chat_frame_position.t), event) ->
      if Int.equal position.seq seq then publish (Some position) event))
    turn_failure_seq;
  Option.iter
    (fun { item_ends; run_end } ->
      let close = item_ends @ [ run_end ] in
      (* Every live sink takes the whole close before any observer does. A
         live push suspends nowhere (a Stdlib mutex, then a pump push within
         its reserved capacity), so no heartbeat end, which carries the same
         item ends, comes between an item's end and the run's end. Observer
         fan-out runs external callbacks and goes after. *)
      List.iter
        (publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position:None)
        close;
      List.iter
        (fun event ->
          Keeper_chat_broadcast.operation_event ~keeper_name ~operation_id ~position:None ~event)
        close)
    (operation_run_close ~base_path ~keeper_name operation)

(* The Owner supplies the committed batch. Looking it up through admission
   here would fail during shutdown and re-enter the actor while it is settling.
   Projection errors leave the immutable failure available for restart; the
   run's end still goes out, since the record already holds it. *)
let on_operation_execution_settled ~base_path ~keeper_name ~claimed_operation_id
    ~operations ~execution =
  match claimed_operation_id with
  | None -> ()
  | Some _ ->
    (* Logging is secondary to projecting the already committed outcome.
       The same failure explains every operation in this batch. *)
    let failure_detail =
      match execution with
      | Keeper_owner.Operation_succeeded _ | Keeper_owner.Operation_deferred -> None
      | Keeper_owner.Operation_failed { detail; _ } ->
        let masked () =
          let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
          Keeper_secret_redaction.redact_text redaction detail
        in
        match masked () with
        | safe -> Some safe
        | exception exn ->
          Llm_provider.Reserved_exn.reraise_if_reserved exn;
          Some "detail withheld because masking failed"
    in
    List.iter (fun (operation : Keeper_chat_operation.t) ->
      let operation_id =
        Keeper_chat_operation.Operation_id.to_string operation.operation_id
      in
      Option.iter (fun detail ->
        Log.Keeper.warn ~keeper_name "keeper_chat_error incident_id=%s detail=%s"
          operation_id detail) failure_detail;
      let log_pending error =
        Log.Keeper.error ~keeper_name
          "chat operation projection pending operation=%s: %s"
          operation_id
          (Keeper_chat_failure_projection.error_to_string error) in
      let turn_failure_seq =
        match Keeper_chat_failure_projection.persist ~base_path ~keeper_name operation with
        | Error error -> log_pending error; None
        | Ok Not_failed -> None
        | Ok (Projected { transcript; journal }) ->
          (match transcript with Ok () -> () | Error error -> log_pending error);
          (match journal with
           | Ok (Keeper_chat_event_log.Recorded_terminal_error { seq; _ }) -> Some seq
           (* The turn published this failure at its seq already. *)
           | Ok (Keeper_chat_event_log.Existing_terminal_error _) -> None
           | Error error -> log_pending error; None)
      in
      publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq operation)
      operations
;;

(* A queue cancel runs no turn, so it journals nothing and has no failure to
   project. A queued operation is fresh, a continuation whose last turn wrote
   its end (Run_finished or Event_error) before it went back, or one a
   restart put back while its native call was active, whose cut turn wrote
   no end. Each cancelled member's response and observers get the ends of the
   items its journal left open, then RUN_FINISHED with outcome cancelled
   (operation_run_close). *)
let on_queued_operation_cancelled ~base_path ~keeper_name ~operations =
  List.iter
    (publish_settled_operation ~base_path ~keeper_name ~turn_failure_seq:None)
    operations
;;

let operation_runner ~state ~clock ~turn_reactions : Keeper_owner.operation_runner =
  let base_path = (Mcp_server.workspace_config state).base_path in
  { ready =
      (fun ~keeper_name ->
         match Keeper_registry.get_with_health ~base_path keeper_name with
         | Some (_, Keeper_registry.Healthy) -> true
         | None | Some (_, Keeper_registry_types.Lifecycle_transaction_reserved _)
         | Some (_, Keeper_registry_types.Meta_validation_failed _)
         | Some (_, Keeper_registry_types.Required_field_missing _)
         | Some (_, Keeper_registry_types.Base_path_mismatch _)
         | Some (_, Keeper_registry_types.Name_mismatch _) -> false)
  ; execute = operation_executor ~state ~clock ~turn_reactions
  ; on_execution_settled =
      (fun ~keeper_name ~claimed_operation_id ~operations ~execution ->
         on_operation_execution_settled ~base_path ~keeper_name ~claimed_operation_id
           ~operations ~execution;
         Server_slack_turn_reactions.project ?settled:claimed_operation_id
           turn_reactions ~keeper_name operations)
  ; on_queued_operation_cancelled =
      (fun ~keeper_name ~operations ->
         on_queued_operation_cancelled ~base_path ~keeper_name ~operations;
         Server_slack_turn_reactions.project turn_reactions ~keeper_name operations)
  ; on_interrupted_by_restart =
      (fun ~keeper_name ~operations ->
         Server_slack_turn_reactions.project turn_reactions ~keeper_name operations)
  }
;;

let keeper_chat_stream_request_headers request =
  Httpun.Headers.of_list
    (Server_sse_headers.stream Revalidate
    @ admitted_cors_headers request)



(* Reconnect dedup: a live or buffered frame is dropped only
   when the replay already wrote that exact position. A "highest position
   written" mark would also drop a frame whose event's journal append failed
   (stage-1 fail-open): with seq 4 absent from the journal and 5 replayed, a
   mark of 5 loses 4, which only the live sink still holds. Membership loses
   nothing; such a frame may then arrive after a higher replayed position,
   which is the price of the fail-open journal, not of the reconnect. Frames
   without a position never went through the bus and always pass. *)
let live_event_is_new ~replayed = function
  | None -> true
  | Some position -> not (Hashtbl.mem replayed position)
;;

(* A heartbeat reads the operation record. A running or queued operation gets
   a comment; a settled one, the run's end the record builds. *)
let operation_heartbeat_decision ~run_close = function
  | None -> `Retain_idle_timeout
  | Some operation ->
    (match run_close operation with
     | None -> `Send_comment
     | Some close -> `Send_run_end close)
;;

(* Everything a reconnect replays, or nothing. Reads the journal, projects it
   with the keeper's current redaction snapshot, and keeps every failure
   inside this function — missing, unreadable, corrupt, or a journaled event
   the projection refuses (Ag_ui.run_error rejects an empty run_error
   message) — because the caller runs on the server-lifetime switch, where an
   escaped exception would take the server down. A missing journal is a
   queued operation with nothing journaled yet, so it is silent; the rest
   warn and the stream continues live-only, as before this feature. *)


let keeper_chat_max_queued_events = 4096

(* What the sending fiber takes from a Keeper chat stream's queue. The live
   sink puts [Live], the settle hook's run end among them. The sending fiber
   puts [Run_end] after the replay, so it comes after every live event that
   arrived during it; the heartbeat puts it when the record settled. The
   first end sent closes the stream, so a response carries one. *)
type chat_stream_item =
  | Live of Chat_frame_position.t option * Ag_ui.event
  | Run_end of run_close  (** The end the operation record and journal build. *)

let keeper_chat_step ~replayed : chat_stream_item -> Server_sse_pump.step = function
  | Live (position, event) ->
    if not (live_event_is_new ~replayed position)
    then Skip
    else
      let frame = Ag_ui.chat_event_to_sse ?position event in
      if ag_ui_terminal_event event then Send_last frame else Send frame
  | Run_end { item_ends; run_end } ->
    (* One write, so no other frame comes between an item's end and the
       run's end. *)
    Send_last (String.concat "" (List.map Ag_ui.chat_event_to_sse (item_ends @ [ run_end ])))
;;

(* The operation for the heartbeat, or [None] after a warning when the record
   cannot be read. *)
let read_operation ~base_path ~keeper_name ~operation_id request_id =
  match Keeper_owner_registry.exact_operation ~base_path ~keeper_name request_id with
  | Ok (Some operation) -> Some operation
  | Ok None -> None
  | Error error ->
    Log.Keeper.warn
      "keeper chat heartbeat could not read operation=%s: %s"
      operation_id
      (Keeper_owner_registry.command_error_to_string error);
    None
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.warn
      "keeper chat heartbeat operation read raised operation=%s: %s"
      operation_id
      (Printexc.to_string exn);
    None
;;

(* The response asks this once its stream was quiet for an interval. An
   operation the registry does not hold, as before its submit is accepted,
   reads as no record and gets [Quiet]. *)
let keeper_chat_idle ~operation ~run_close ~queue_run_end : Server_sse_response.idle =
  match operation_heartbeat_decision ~run_close (operation ()) with
  | `Send_comment ->
    (* A queued operation has no journal events until its Keeper gets the
       slot. The comment keeps the stream alive during that silence, so a
       healthy queue does not trip the TUI's per-chunk idle bound. It proves
       only transport liveness, not model progress. *)
    Keepalive
  | `Send_run_end run_end ->
    (* The record settled and this quiet stream did not carry the end: the
       settle hook ran before the client attached, or its frame is still
       behind. The end goes through the queue, behind the frames already in
       it, and the sending fiber closes the stream after it. *)
    queue_run_end run_end;
    Quiet
  | `Retain_idle_timeout ->
    (* The operation record cannot be read. A comment would hold the stream
       open with nothing able to end it if the operation settled without a
       wire terminal, so nothing is written and the TUI's idle bound stays
       in force. Cost: with no write, a departed client goes unnoticed
       until the record is readable again. *)
    Quiet
;;

(* What a Keeper chat stream writes after an accepted submit, in order: the
   head, the reconnect replay, then the live events through the pump.
   [run_end] is asked after the replay: the end the record held when the
   submit was accepted, which goes behind the live events queued meanwhile.
   [None] when the client was gone before the live part. *)
let serve_accepted_chat ~send ~closed ~queue ~head_frame ~replay ~run_end =
  match (send head_frame : Server_sse_response.outcome) with
  | Closed | Stalled -> None
  | Written ->
    (* Positions the replay wrote to this stream. Only this fiber reads and
       writes it. *)
    let replayed : (Chat_frame_position.t, unit) Hashtbl.t = Hashtbl.create 64 in
    let rec send_replay = function
      | [] -> true
      | (position, event) :: rest ->
        Hashtbl.replace replayed position ();
        (match (send (Ag_ui.chat_event_to_sse ~position event) : Server_sse_response.outcome) with
         | Written -> send_replay rest
         | Closed | Stalled -> false)
    in
    if not (send_replay (replay ()))
    then None
    else (
      Option.iter (fun close -> Server_sse_pump.Queue.push queue (Run_end close)) (run_end ());
      Some
        (Server_sse_pump.run ~source:(Server_sse_pump.Queue.source queue)
           ~step:(keeper_chat_step ~replayed) ~closed ~send))
;;

(* The acceptance state RUN_STARTED reports for an operation record. *)
let operation_run_state : Keeper_chat_operation.state -> Keeper_chat_wire.Keeper_chat_wire_t.operation_state
  = function
  | Keeper_owner.Chat_operation.Queued -> Queued
  | Running _ -> Running
  | Succeeded _ -> Succeeded
  | Failed _ -> Failed
  | Cancelled _ -> Cancelled
;;

(* The Owner of a Keeper that only an operator starts still takes a message
   and holds it queued, and no turn runs to say why: the sender saw neither a
   reply nor a reason, and the message ran whenever the Keeper was next
   started. A new message for such a Keeper is refused here and writes
   nothing. An operation the store already holds is served as before, so a
   client that sends its id again reads that operation back. *)
let admit_to_unstarted_keeper ~state ~base_path ~keeper_name operation_id =
  if not (Keeper_runtime.awaits_operator_start (Mcp_server.workspace_config state) keeper_name)
  then Ok ()
  else (
    match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
    | Ok (Some (_ : Keeper_chat_operation.t)) -> Ok ()
    | Ok None -> Error `Not_started
    | Error error -> Error (`Owner error))
;;

(* The person a stored operation was admitted with, as the encoder that wrote
   its source chose: the same choice rebuilds the same source, so the store
   reads the operation back by its digest. *)
let person_of_stored_source (source : Keeper_chat_operation_payload.decoded_source) =
  match source.person_caller with
  | Some caller -> Person_keeper_caller caller
  | None ->
    (match source.dashboard_sender with
     | Some writer -> Writer writer
     | None -> No_person)
;;

(* A message the store already holds is served as before, as
   [admit_to_unstarted_keeper] does: a client that sends its id again reads
   that operation back with the person it was admitted with, even if the
   owner's access changed since. Only a new message is refused. *)
let admit_dashboard_person ~base_path ~keeper_name ~principal ~pat_binding sender operation_id =
  match dashboard_person ~keeper_name ~principal ~pat_binding sender with
  | Ok person -> Ok person
  | Error refusal ->
    (match Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id with
     | Ok None -> Error (`Caller refusal)
     | Error error -> Error (`Owner error)
     | Ok (Some (operation : Keeper_chat_operation.t)) ->
       Keeper_chat_operation_payload.source_of_json operation.source
       |> Result.map person_of_stored_source
       |> Result.map_error (fun detail -> `Input detail))
;;

(* What the person a dashboard message names hears when the route does not
   admit them as a person Keeper's caller. The route's gate lets only the
   Keeper's owner through, so the refusal is about the owner's own Keeper:
   it has no Runtime, their access does not allow the turn now, or the
   access record could not be read. Nothing was queued for this attempt. *)
let denied_kind : Authz_decision.deny_reason -> Server_keeper_chat_public_error.kind = function
  | Authz_decision.Authorization_uncertain -> Access_unreadable
  | Authz_decision.Principal_inactive _
  | Authz_decision.Auth_binding_inactive
  | Authz_decision.Membership_inactive _
  | Authz_decision.Pat_expired
  | Authz_decision.Pat_scope_not_explicit
  | Authz_decision.Invocation_not_allowed
  | Authz_decision.Initiator_grant_not_current _
  | Authz_decision.Executor_grant_not_current _
  | Authz_decision.Runtime_unavailable _
  | Authz_decision.Provider_account_unavailable _
  | Authz_decision.Runtime_out_of_scope _
  | Authz_decision.Channel_out_of_scope _
  | Authz_decision.Effects_out_of_scope _
  | Authz_decision.Revocation_pending _
  | Authz_decision.Dependencies_not_cleared -> Turn_not_allowed
;;

let caller_refusal_kind : Runtime_account_access.refusal -> Server_keeper_chat_public_error.kind =
  function
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.No_authorized_runtime _) ->
    Keeper_no_runtime
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Denied reason) -> denied_kind reason
  | Runtime_account_access.Not_published
  | Runtime_account_access.Zone_uncertain _
  | Runtime_account_access.Turn_refused Authz_keeper_turn.Not_bootstrapped ->
    Access_unreadable
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Keeper_not_made _)
  | Runtime_account_access.No_operator
  | Runtime_account_access.No_operator_keeper _
  | Runtime_account_access.Operator_cannot_use_person_home
  | Runtime_account_access.Operator_cannot_use_person_runtime _
  | Runtime_account_access.Not_the_assigned_runtime _
  | Runtime_account_access.Runtime_lent
  | Runtime_account_access.Not_active _
  | Runtime_account_access.No_membership _
  | Runtime_account_access.Home_unresolved _
  | Runtime_account_access.Not_a_declared_home
  | Runtime_account_access.Not_the_account_home _
  | Runtime_account_access.Not_the_account_integration _
  | Runtime_account_access.Not_the_account_key _
  | Runtime_account_access.Account_key_unusable _
  | Runtime_account_access.Home_asks_for_environment _
  | Runtime_account_access.Account_unavailable _
  | Runtime_account_access.Account_unread _
  | Runtime_account_access.Host_account _ ->
    Turn_not_allowed
;;

(* The RUN_ERROR a refused submit answers with: the public failure, with the
   detail in the server log under the same incident id. *)
let submit_refusal_frame ~keeper_name ~operation_id refusal =
  let public =
    match refusal with
    | `Input detail ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id Invalid_input
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code detail;
      public
    | `Owner error ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id
          (Keeper_chat_public_error.of_command_error error)
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code
        (Keeper_owner_registry.command_error_to_string error);
      public
    | `Caller refusal ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id
          (caller_refusal_kind refusal)
      in
      Log.Keeper.warn "keeper_chat_submit incident_id=%s code=%s detail=%s"
        public.incident_id public.code
        (Runtime_account_access.refusal_to_string refusal);
      public
    | `Not_started ->
      let public =
        Server_keeper_chat_public_error.make ~incident_id:operation_id Keeper_not_started
      in
      Log.Keeper.info "keeper_chat_submit incident_id=%s code=%s keeper=%s"
        public.incident_id public.code keeper_name;
      public
  in
  Ag_ui.chat_event_to_sse
    (Ag_ui.run_error ~message:public.Server_keeper_chat_public_error.message ~code:public.code ())
;;

(* The retry frame goes first: it sets the client's reconnect delay, and the
   client hears from the stream before the submit returns. The submit runs
   while that frame waits for the socket: a closed stream cannot roll back a
   durable acceptance, and a client that left before the head went out
   leaves the frame waiting until the stall bound (Server_sse_response
   [Stalled]). The next frame is sent after both. *)
let send_retry_beside_submit ~send ~retry_frame submit =
  Eio.Fiber.pair (fun () -> send retry_frame) submit
;;

let handle_keeper_chat_stream ~sw ~clock ~principal ~pat_binding state request reqd payload =
  let operation_id =
    Keeper_owner.Chat_operation.Operation_id.to_string payload.request_id
  in
  (* The heartbeat puts the record's end here too, so the queue comes before
     the response. *)
  let queue =
    Server_sse_pump.Queue.create ~max_queued_events:keeper_chat_max_queued_events
  in
  let response =
    Server_sse_response.respond
      ~sw
      ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~idle:(fun () ->
        let base_path = (Mcp_server.workspace_config state).base_path in
        keeper_chat_idle
          ~operation:(fun () ->
            read_operation ~base_path ~keeper_name:payload.name ~operation_id payload.request_id)
          ~run_close:(operation_run_close ~base_path ~keeper_name:payload.name)
          ~queue_run_end:(fun close -> Server_sse_pump.Queue.push queue (Run_end close)))
      reqd
      (Httpun.Response.create ~headers:(keeper_chat_stream_request_headers request) `OK)
  in
  let thread_id = Ag_ui.keeper_thread_id payload.name in
  let send frame = Server_sse_response.send response frame in
  (* [sw] lives as long as the server, so a failure of this one stream is
     logged here instead of failing it. *)
  Eio.Fiber.fork ~sw (fun () ->
    match
    Eio.Switch.run (fun stream_sw ->
      Eio.Switch.on_release stream_sw (fun () -> Server_sse_response.close response);
      let base_path = (Mcp_server.workspace_config state).base_path in
      let interrupt_redaction =
        Keeper_secret_redaction.snapshot ~base_path ~keeper_name:payload.name
      in
      (* The sink is registered before the submit, so every event published
         for this operation from here on reaches this stream; what came before
         reaches it through the replay. Nothing between registering and
         putting the removal on the switch can be cancelled. A publisher still
         holding the removed sink only fills a queue nobody takes from. *)
      let unregister =
        register_operation_live_sink ~base_path ~keeper_name:payload.name ~operation_id
          (fun ~position event -> Server_sse_pump.Queue.push queue (Live (position, event)))
      in
      Eio.Switch.on_release stream_sw unregister;
      (* The response head: RUN_STARTED with how the submit was taken
         (RFC-agui-1-0-conformance D2 「응답 머리」). *)
      let head_frame (acceptance, interactive) =
        let operation = acceptance.Keeper_owner.operation in
        let state = operation_run_state operation.state in
        let interactive =
          Option.map (fun (receipt : Keeper_owner.interactive_receipt) ->
            let public_interrupt_error detail =
              let public = Server_keeper_chat_public_error.make
                  ~incident_id:operation_id Interrupt_failed in
              Log.Keeper.warn ~keeper_name:payload.name
                "keeper_chat_interrupt incident_id=%s code=%s detail=%s"
                public.incident_id public.code
                (Keeper_secret_redaction.redact_text interrupt_redaction detail);
              ({ message = public.message
               ; code = public.code
               ; incident_id = public.incident_id
               } : Keeper_chat_wire.Keeper_chat_wire_t.interrupt_error)
            in
            let skipped (reason : Keeper_chat_wire.Keeper_chat_wire_t.interrupt_skipped) =
              false, None, Some reason
            in
            let signalled, interrupt_error, interrupt_skipped =
              match receipt.interrupt with
              | None -> false, None, None
              | Some Operation_interrupt_signalled -> true, None, None
              | Some (Operation_interrupt_failed detail) ->
                false, Some (public_interrupt_error detail), None
              | Some (Operation_not_current _) -> skipped Not_current
              | Some Operation_settling -> skipped Settling
              | Some Operation_maintenance_running -> skipped Maintenance_running
              | Some Operation_slot_held_by_autonomous_turn -> skipped Held_by_autonomous_turn
            in
            { Keeper_chat_wire.Keeper_chat_wire_t.outcome =
                (match receipt.outcome with
                 | Applied -> Applied
                 | Stale_control -> Stale_control
                 | Paused -> Paused
                 | Replayed -> Replayed)
            ; chat_control_token = receipt.chat_control_token
            ; signalled
            ; resumed = receipt.resumed
            ; interrupt_error
            ; interrupt_skipped
            }) interactive
        in
        Ag_ui.chat_event_to_sse
          (Ag_ui.run_started ~thread_id
             ~run_id:(Keeper_chat_operation_batch.run_id operation.operation_id)
             ~acceptance:
               { operation_id; state; queued_count = acceptance.queued_count; interactive }
             ())
      in
      (* Replay before live: the journal from [since_seq] on goes out
         through the same pure projection the live adapter uses, with the ts
         the bus stamped, so the bytes equal the frames the client missed. *)
      let replay_frames (acceptance : Keeper_owner.operation_acceptance) =
        match acceptance.existing, payload.since_seq with
        | true, resume ->
          journal_replay_frames ~base_path ~keeper_name:payload.name ~operation_id ~resume
        | false, Server_keeper_chat_replay.From_seq _ ->
          (* The owner has never seen this operation, so there is no turn
             to catch up on. Replaying here would read whatever a previous
             life of this operation_id left in the journal file. *)
          Log.Keeper.warn
            "keeper chat since_seq=%s ignored: operation=%s is a first submit"
            (Server_keeper_chat_replay.resume_to_string payload.since_seq)
            operation_id;
          []
        | false, Server_keeper_chat_replay.Whole_turn ->
          (* A first submit: nothing journaled, nothing asked for. *)
          []
      in
      (* The submit happens whether or not the client is still there, and the
         frames are built (and their failures logged) either way. *)
      let retry, submitted =
        send_retry_beside_submit ~send
          ~retry_frame:(Sse_wire.retry_frame ~milliseconds:sse_dashboard_retry_backoff_ms)
        @@ fun () ->
        let open Result.Syntax in
        let* person =
          admit_dashboard_person ~base_path ~keeper_name:payload.name ~principal ~pat_binding
            payload.sender payload.request_id
        in
        let* source =
          operation_source_of_payload
            ~thread_id
            ~principal
            ~person
            ~user_row_origin:Keeper_chat_store.Needs_append
            payload
          |> Result.map_error (fun detail -> `Input detail)
        in
        let* () =
          admit_to_unstarted_keeper ~state ~base_path ~keeper_name:payload.name
            payload.request_id
        in
        (match payload.admission_intent with
         | Queue_only -> Keeper_owner_registry.submit_operation
             ~base_path ~keeper_name:payload.name ~operation_id:payload.request_id
             ~source ~input:(operation_input_of_payload payload)
             |> Result.map (fun acceptance -> acceptance, None)
         | Interactive {control_token; target} -> Keeper_owner_registry.submit_interactive_operation
             ~base_path ~keeper_name:payload.name ~operation_id:payload.request_id
             ~source ~input:(operation_input_of_payload payload) ~control_token ~target
             |> Result.map (fun (acceptance, receipt) -> acceptance, Some receipt))
        |> Result.map_error (fun error -> `Owner error)
      in
      let opening =
        match submitted with
        | Ok ((acceptance, _) as accepted) -> Ok (acceptance, head_frame accepted)
        | Error refusal ->
          Error (submit_refusal_frame ~keeper_name:payload.name ~operation_id refusal)
      in
      match retry, opening with
      | (Closed | Stalled), _ -> ()
      | Written, Error frame -> ignore (send frame : Server_sse_response.outcome)
      | Written, Ok (acceptance, frame) ->
        let operation = acceptance.operation in
        (match
           serve_accepted_chat ~send
             ~closed:(fun () -> Server_sse_response.await_closed response)
             ~queue ~head_frame:frame
             ~replay:(fun () -> replay_frames acceptance)
             ~run_end:(fun () ->
               operation_run_close ~base_path ~keeper_name:payload.name operation)
         with
         (* [Server_sse_response.send] logs a stalled frame with the request path. *)
         | None | Some (Client_gone | Stalled | Finished) -> ()
         | Some Source_stopped ->
           Log.Keeper.warn ~keeper_name:payload.name
             "keeper chat stream closed operation=%s: the client was %d events behind"
             operation_id keeper_chat_max_queued_events))
    with
    | () -> ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
      Log.Keeper.warn ~keeper_name:payload.name
        "keeper chat stream failed operation=%s: %s" operation_id (Printexc.to_string exn))

(** Build routes for MCP server *)

module For_testing = struct
  let build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    let open Result.Syntax in
    let* input_marker =
      input_marker_of_operation ~base_path operation_id
      |> Result.map_error (fun detail -> Operation_source_unavailable detail)
    in
    let* _, chat_writer = operation_chat_writer ~clock ~keeper_name source in
    operation_payload_of_json
      ~connector_source:(base_path, clock)
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~keeper_name
      ~operation_id
      ~input_marker
      ~chat_writer
      ~received_at
      ~source
      ~input
      ()
  ;;

  let connector_turn_payload ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input
    |> Result.map (fun built -> built.payload, built.source.user_row_origin)
    |> Result.map_error operation_payload_failure
  ;;

  let connector_turn_input ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input =
    build_connector_turn ~base_path ~clock ~keeper_name ~operation_id ~received_at ~source ~input
    |> Result.map (fun built ->
      ( Keeper_invocation_contract.direct_message_prompt built.payload.direct_message
      , built.passive_quote
      , built.input_writers
      , built.input_marker ))
    |> Result.map_error operation_payload_error_to_string
  ;;

  let operation_execution_of_outcome = operation_execution_of_outcome
  let parse_request = parse_keeper_chat_stream_request
  let live_event_is_new = live_event_is_new
  let journal_replay_frames = journal_replay_frames
  let operation_run_end = operation_run_end
  type nonrec chat_stream_item = chat_stream_item =
    | Live of Chat_frame_position.t option * Ag_ui.event
    | Run_end of run_close
  let keeper_chat_step = keeper_chat_step
  let serve_accepted_chat = serve_accepted_chat
  let send_retry_beside_submit = send_retry_beside_submit
  let has_connector_context = has_connector_context
  let has_external_speaker = has_external_speaker
  let message_for_request = message_for_request
  let chat_surface_of_request = chat_surface_of_request
  let chat_speaker_of_request = chat_speaker_of_request
  let approval_gate_for_speaker = approval_gate_for_speaker
  let input_speaker_of_request = input_speaker_of_request
  let turn_instructions_for_request = turn_instructions_for_request
  let direct_message_of_request = direct_message_of_request
  let canonical_reply_payload_of_body = canonical_reply_payload_of_body
  let projection_failure_issue = projection_failure_issue
  let publish_turn_failure = publish_turn_failure
  let direct_reply_terminal_error = direct_reply_terminal_error
  let persisted_reply_blocks = persisted_reply_blocks
  let queued_delivery_outcome_of_turn_ref =
    queued_delivery_outcome_of_turn_ref
  let committed_delivery_outcome = committed_delivery_outcome
  let empty_reply_delivery_plan = empty_reply_delivery_plan
  let control_turn_delivery = control_turn_delivery
  let surface_context_to_instructions = surface_context_to_instructions
  let keeper_tool_failure_log_details = keeper_tool_failure_log_details
  type nonrec operation_wire_projection_mode = operation_wire_projection_mode =
    | Adapter_projects
    | Recorder_projects
    | No_observer_projection
  let operation_wire_projection_mode_of_channel =
    operation_wire_projection_mode_of_channel
  let create_operation_event_bus = create_operation_event_bus
  let on_operation_execution_settled = on_operation_execution_settled
  let on_queued_operation_cancelled = on_queued_operation_cancelled
  let publish_operation_live_event = publish_operation_live_event
  let publish_stream_events = publish_stream_events
  let canonical_user_attachment_ids = canonical_user_attachment_ids
  let tool_result_attachment_ids = tool_result_attachment_ids
end
