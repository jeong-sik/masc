(** Gate_keeper_backend -- adapter between the Channel Gate and the keeper subsystem.
    See [gate_keeper_backend.mli] for the full contract. *)

type mention_source =
  | Message_body
  | Authored_text of string
  | Recorded_mentions of Keeper_identity.Keeper_id.t list

type connector_delivery =
  { continuation_channel : Keeper_continuation_channel.t
  ; surface : Surface_ref.t
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; mention_source : mention_source
  ; attachments : Keeper_chat_operation_payload.connector_attachment list
  ; fork_candidate : Keeper_fork_dialogue.address option
  }

let non_empty_opt value =
  match String.trim value with
  | "" -> None
  | trimmed -> Some trimmed

(* ── Dispatch ────────────────────────────────────────────────── *)

let normalized_context_value value =
  value
  |> String.to_seq
  |> Seq.map (function
       | '\n' | '\r' | '\t' -> ' '
       | ch -> ch)
  |> String.of_seq
  |> String.trim

(* A quoted line stays one line, so it cannot open a new envelope section.
   Every character a reader may take as a line break counts. *)
let normalized_context_line line = Keeper_line_break.replace ~replacement:" " line

let normalized_or_unknown value =
  match normalized_context_value value with
  | "" -> "unknown"
  | trimmed -> trimmed

(** Sanitize a value for use as a filesystem path component.
    Replaces everything outside [A-Za-z0-9_-] with '_' so that the resulting
    string cannot escape its intended parent directory via '/', '\\', or '..'
    sequences. Empty or fully-stripped values collapse to "unknown". *)
let filesystem_safe_or_unknown value =
  let normalized = normalized_context_value value in
  if normalized = "" then "unknown"
  else
    let buf = Buffer.create (String.length normalized) in
    String.iter
      (fun ch ->
        match ch with
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' ->
          Buffer.add_char buf ch
        | _ -> Buffer.add_char buf '_')
      normalized;
    let s = Buffer.contents buf in
    if s = "" || String.for_all (fun c -> c = '_') s then "unknown" else s

let agent_name_for_channel_actor ~channel ~channel_workspace_id ~channel_user_id =
  Printf.sprintf "gate:%s:%s:%s"
    (filesystem_safe_or_unknown channel)
    (filesystem_safe_or_unknown channel_workspace_id)
    (filesystem_safe_or_unknown channel_user_id)

(* What the channel keeps of this turn: the final response's text
   (docs/rfc/RFC-a-connector-reply-is-the-turns-answer.md). The words live in
   config/prompts/keeper.md. An unrendered section is logged and shows its key
   and why in its place, as the admitted request source does. *)
let context_paragraph key =
  match Prompt_registry.render_prompt_template key [] with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.warn "keeper context prompt %s did not render: %s" key detail;
    key ^ ": " ^ detail

let reply_delivery_paragraph () =
  context_paragraph Prompt_names.keeper_context_reply_delivery

(* Keep channel-specific controls and media instructions on their own route. *)
let surface_paragraphs ~channel =
  match Keeper_continuation_channel.kind_of_channel_word channel with
  | Keeper_continuation_channel.Kind_slack ->
    [ ""; context_paragraph Prompt_names.keeper_context_slack_drawing ]
  | Keeper_continuation_channel.Kind_discord ->
    [ ""; context_paragraph Prompt_names.keeper_context_discord_drawing ]
  | Keeper_continuation_channel.Kind_dashboard
  | Keeper_continuation_channel.Kind_telegram
  | Keeper_continuation_channel.Kind_imessage
  | Keeper_continuation_channel.Kind_keeper
  | Keeper_continuation_channel.Kind_gate_label _
  | Keeper_continuation_channel.Kind_blank -> []

type connector_turn_context = { guidance : string list; quoted : Keeper_input_entry.quoted list }

let connector_turn_context ~channel ~metadata ~quoted =
  (* A channel or thread name is its writer's to choose: each metadata entry
     stays one line, whatever line break the name carries. *)
  let metadata_lines =
    List.filter_map (fun (key, value) ->
      let key = normalized_context_value (normalized_context_line key) in
      let value = normalized_context_value (normalized_context_line value) in
      if key = "" || value = "" then None else Some (key ^ ": " ^ value)) metadata
  in
  let metadata_block = match metadata_lines with
    | [] -> []
    | lines -> ("[External channel metadata]" :: lines) @ [ "" ] in
  (* The paragraphs are the host's own words from config/prompts, so only
     they are cut into lines. *)
  let paragraphs = reply_delivery_paragraph () :: surface_paragraphs ~channel in
  { guidance = metadata_block @ List.concat_map Keeper_line_break.lines paragraphs
  ; quoted = List.map (Keeper_input_entry.map_quoted_text normalized_context_line) quoted
  }

let contextualize_message ~channel ~channel_user_id ~channel_user_name
    ~channel_workspace_id ~metadata ~quoted ~content =
  let safe_channel = normalized_or_unknown channel in
  let safe_user_id = normalized_or_unknown channel_user_id in
  let safe_user_name = normalized_or_unknown channel_user_name in
  let safe_workspace_id = normalized_or_unknown channel_workspace_id in
  let metadata_lines =
    metadata
    |> List.filter_map (fun (key, value) ->
           let key = normalized_context_value key in
           let value = normalized_context_value value in
           if key = "" || value = "" then None
           else Some (key ^ ": " ^ value))
  in
  let context_lines =
    [
      "[External channel context]";
      "channel: " ^ safe_channel;
      "workspace_id: " ^ safe_workspace_id;
      "user_id: " ^ safe_user_id;
      "user_name: " ^ safe_user_name;
    ]
  in
  let metadata_block =
    match metadata_lines with
    | [] -> []
    | lines -> "" :: "[External channel metadata]" :: lines
  in
  let quoted_block =
    match quoted with
    | [] -> []
    | lines -> "" :: List.map normalized_context_line lines
  in
  String.concat "\n"
    (context_lines
     @ metadata_block
     @ quoted_block
     @ [ ""; reply_delivery_paragraph () ]
     @ surface_paragraphs ~channel
     @ [ ""; "[User message]"; content ])

let metadata_value key metadata =
  match List.assoc_opt key metadata with
  | Some value ->
      let value = String.trim value in
      if value = "" then None else Some value
  | None -> None

let assoc_string_if_present key value =
  match non_empty_opt value with
  | None -> []
  | Some value -> [ (key, value) ]

let opt_assoc_string_if_present key = function
  | None -> []
  | Some value -> assoc_string_if_present key value

let gate_address ~channel ~channel_workspace_id ?conversation_id
    ?external_message_id () =
  assoc_string_if_present "connector" channel
  @ assoc_string_if_present "workspace_id" channel_workspace_id
  @ opt_assoc_string_if_present "conversation_id" conversation_id
  @ opt_assoc_string_if_present "external_message_id" external_message_id

let surface_for_channel_context ~channel ~channel_workspace_id ?conversation_id
    ?external_message_id () =
  let label =
    match non_empty_opt channel with
    | Some lane -> lane
    | None -> "gate"
  in
  Surface_ref.Gate
    { label
    ; address =
        gate_address ~channel ~channel_workspace_id ?conversation_id
          ?external_message_id ()
    }

let conversation_id_for_channel_context ~channel ~channel_workspace_id ~metadata =
  match metadata_value "conversation_id" metadata with
  | Some value -> Some value
  | None ->
    (match non_empty_opt channel, non_empty_opt channel_workspace_id with
     | Some lane, Some workspace_id ->
       Some (Printf.sprintf "gate:%s:workspace:%s" lane workspace_id)
     | _ -> None)

let external_message_id_for_channel_context ~idempotency_key ~metadata =
  match metadata_value "external_message_id" metadata with
  | Some value -> Some value
  | None -> non_empty_opt idempotency_key

let reconcile_delivery_metadata key expected metadata =
  let observed =
    List.filter_map
      (fun (candidate, value) ->
         if String.equal candidate key then Some value else None)
      metadata
  in
  match expected, observed with
  | None, [] -> Ok metadata
  | None, _ :: _ ->
    Error
      (Printf.sprintf
         "connector delivery omitted %s but metadata supplied an independent value"
         key)
  | Some expected, [] -> Ok (metadata @ [ (key, expected) ])
  | Some expected, [ observed ] when String.equal expected observed -> Ok metadata
  | Some expected, [ observed ] ->
    Error
      (Printf.sprintf
         "connector delivery %s conflicts with metadata (delivery=%S metadata=%S)"
         key
         expected
         observed)
  | Some _, _ :: _ :: _ ->
    Error (Printf.sprintf "connector metadata contains duplicate %s fields" key)
;;

(* The untyped gate-message [channel_workspace_id] string and the typed
   [delivery.workspace_id] describe the same workspace at two layers; the
   stringly layer encodes absence as "". Any disagreement between them is a
   wiring defect, so intake fails closed instead of silently picking one —
   the same discipline as {!reconcile_delivery_metadata}. *)
let reconcile_gate_workspace_id ~channel_workspace_id ~workspace_id =
  match non_empty_opt channel_workspace_id, workspace_id with
  | None, None -> Ok ()
  | Some gate, Some typed when String.equal gate typed -> Ok ()
  | Some gate, Some typed ->
    Error
      (Printf.sprintf
         "connector gate workspace_id conflicts with typed delivery \
          (gate=%S delivery=%S)"
         gate
         typed)
  | Some gate, None ->
    Error
      (Printf.sprintf
         "connector gate supplied workspace_id %S but the typed delivery \
          omitted it"
         gate)
  | None, Some typed ->
    Error
      (Printf.sprintf
         "connector typed delivery supplied workspace_id %S but the gate \
          context omitted it"
         typed)
;;

let extra_mentions_for_metadata ~keeper_name metadata =
  match metadata_value "mentions_bound_keeper" metadata with
  | Some "true" ->
    Option.to_list (Keeper_identity.Keeper_id.of_string keeper_name)
  | Some _ | None -> []

let surface_context_for_metadata ~channel metadata =
  match metadata_value "viewing_context" metadata with
  | None -> None
  | Some viewing_context ->
    let label =
      match non_empty_opt channel with
      | Some lane -> lane
      | None -> "connector"
    in
    Some
      (`Assoc
         [ "label", `String label
         ; "scene", `String "viewing_context"
         ; "fields", `Assoc [ "viewing_context", `String viewing_context ]
         ])

let operation_request_status = function
  | Keeper_chat_operation.Queued -> Gate_protocol.Queued
  | Running _ -> Gate_protocol.Running
  | Succeeded _ -> Gate_protocol.Done
  | Failed _ -> Gate_protocol.Failed
  | Cancelled _ -> Gate_protocol.Cancelled
;;

let fork_status (state:Keeper_fork_admission.state) =
  match state with
  | Queued -> Gate_protocol.Queued, "queued"
  | Running -> Gate_protocol.Running, "running"
  | Delivered -> Gate_protocol.Done, "delivered"
  | Failed -> Gate_protocol.Failed, "failed"
  | Cancelled -> Gate_protocol.Cancelled, "cancelled"
  (* Intake is confirmed. Only the external delivery is uncertain. *)
  | Unconfirmed -> Gate_protocol.Accepted, "delivery_unconfirmed"
;;

let receipt_fields = function
  | Keeper_owner.Ordinary_turn acceptance ->
    let operation = acceptance.operation in
    let id = Keeper_chat_operation.Operation_id.to_string operation.operation_id in
    operation_request_status operation.state, Keeper_chat_operation.state_to_string operation.state,
    [ "status_source", "keeper_chat_operation"
    ; "operation_id", id
    ; "queued_count", string_of_int acceptance.queued_count ]
  | Channel_fork receipt ->
    let status,phase = fork_status receipt.state in
    status,phase,
    [ "status_source", "keeper_fork"
    ; "fork_id", receipt.id
    ; "delivery_state", phase ]
;;

let receipt_metadata fields metadata =
  (* The gate owns the acknowledgement, including which journal the
     client can use. Input metadata cannot supply a second answer. *)
  let passthrough = function
    | ("status_source" | "fork_id" | "operation_id" | "queued_count" | "delivery_state"),_ -> false
    | _ -> true in
  fields @ List.filter passthrough metadata
;;

let submit_delivery ~base_path ~keeper_name ~operation_id ~source ~input
    ~delivery ~content ~surface_context =
  let open Result.Syntax in
  let submit = match delivery.continuation_channel with
    | Discord _ | Slack _ ->
      let candidate = match delivery.fork_candidate,delivery.attachments,surface_context with
        | Some address,[],None ->
          Keeper_fork_access.offer_dialogue ~base_path ~keeper:keeper_name ~address ~source ~message:content
        | None,_,_ | Some _,_::_,_ | Some _,[],Some _ -> Ok None in
      let* offer = Result.map_error (fun detail -> `Invalid detail) candidate in
      Keeper_owner_registry.submit_connector_operation
        ~base_path ~keeper_name ~operation_id ~source ~input ~offer
      |> Result.map_error (fun error -> `Owner error)
    | Telegram _ | Imessage _ | Dashboard _ | Gate _ | Keeper _ | Unrouted _ ->
      Keeper_owner_registry.submit_operation ~base_path ~keeper_name ~operation_id ~source ~input
      |> Result.map (fun a -> Keeper_owner.Ordinary_turn a)
      |> Result.map_error (fun error -> `Owner error) in
  match submit with
  | Ok _ as result -> result
  | Error (`Owner (Keeper_owner_registry.Command_lookup_failed _)) -> Error None
  | Error (`Owner ((Command_lifecycle_reserved _ | Command_rejected _) as error)) ->
    Error (Some (Keeper_owner_registry.command_error_to_string error))
  | Error (`Invalid detail) -> Error (Some detail)
;;

let accept_connector_source ~model_choice ~delivery ~clock:_ ~config ~channel ~channel_user_id
    ~channel_user_name ~channel_workspace_id ~keeper_name ~idempotency_key
    ~metadata ~content =
  let keeper_name = String.trim keeper_name in
  let redaction =
    Keeper_secret_redaction.snapshot
      ~base_path:config.Workspace.base_path
      ~keeper_name
  in
  let redact_text = Keeper_secret_redaction.redact_text redaction in
  let conversation_id = delivery.conversation_id in
  let external_message_id = delivery.external_message_id in
  let workspace_id = delivery.workspace_id in
  let metadata =
    match
      reconcile_delivery_metadata "conversation_id" conversation_id metadata
    with
    | Error _ as error -> error
    | Ok metadata ->
      (match
         reconcile_delivery_metadata
           "external_message_id"
           external_message_id
           metadata
       with
       | Error _ as error -> error
       | Ok metadata ->
         reconcile_delivery_metadata "workspace_id" workspace_id metadata)
  in
  let metadata =
    match reconcile_gate_workspace_id ~channel_workspace_id ~workspace_id with
    | Error _ as error -> error
    | Ok () -> metadata
  in
  match metadata with
  | Error detail -> Gate_protocol.Keeper_error_result (redact_text detail)
  | Ok metadata ->
    (match
       Keeper_chat_operation.Operation_id.of_string idempotency_key
     with
     | Error detail ->
       Gate_protocol.Keeper_error_result (redact_text detail)
     | Ok operation_id ->
       let extra_mentions =
         let extra_mentions = extra_mentions_for_metadata ~keeper_name metadata in
         match Keeper_chat_operation_payload.mention_policy delivery.surface with
         | Keeper_chat_store.Supplied_mentions ->
           (match delivery.mention_source with
            | Recorded_mentions ids ->
              List.sort_uniq Keeper_identity.Keeper_id.compare (ids @ extra_mentions)
            | Message_body ->
              Keeper_chat_store_turn_append.user_line_mentions ~extra_mentions (redact_text content)
            | Authored_text text ->
              Keeper_chat_store_turn_append.user_line_mentions ~extra_mentions (redact_text text))
         | Parse_mentions -> extra_mentions
         | Passive_context -> []
       in
       let submitted_by =
         agent_name_for_channel_actor
           ~channel
           ~channel_workspace_id
           ~channel_user_id
       in
       let source =
         let encoded = Keeper_chat_operation_payload.source_to_json
           ~submitted_by
           ~thread_id:(Ag_ui.keeper_thread_id keeper_name)
           ~continuation_channel:delivery.continuation_channel
           ~surface:delivery.surface
           ~channel
           ~channel_user_id
           ~channel_user_name
           ~channel_workspace_id
           ~conversation_id:delivery.conversation_id
           ~external_message_id:delivery.external_message_id
           ~workspace_id:delivery.workspace_id
           ~extra_mentions
           (* A connector person, never a Keeper: Keeper-to-Keeper
              messages enter through masc_keeper_msg / delegate. *)
           ~sender_keeper:None
           ~user_row_origin:Keeper_chat_store.Needs_append
         in
         Result.bind encoded (fun source ->
           match model_choice, delivery.attachments with
           | None, attachments ->
             Keeper_chat_operation_payload.with_connector_attachments ~source attachments
           | Some choice, [] -> Keeper_chat_operation_payload.with_model_choice ~source choice
           | Some _, _ :: _ -> Error "Model choice requires a text request")
       in
       (match source with
        | Error detail -> Gate_protocol.Keeper_error_result (redact_text detail)
        | Ok source ->
          let surface_context = surface_context_for_metadata ~channel metadata in
          let input =
            Keeper_chat_operation_payload.input_to_json
              ~message:content
              ~user_blocks:[]
              ~turn_instructions:None
              ~surface_context
              ~attachments:[]
          in
          (* Slack and Discord already recorded the original event at their
             attention boundary. These native routes enter at the gate. *)
          (* The owner is read here, before the submit, not when it reports. *)
          let capture channel =
            let observe =
              External_activity_capture.chat ~base_path:config.Workspace.base_path
                ~keeper:keeper_name
                ~key:(Keeper_chat_operation.Operation_id.to_string operation_id) channel in
            fun interaction -> observe interaction in
          let notify = match delivery.continuation_channel with
            | Telegram _ -> capture Telegram
            | Imessage _ -> capture Imessage
            | Discord _ | Slack _ | Dashboard _ | Gate _ | Keeper _ | Unrouted _ -> ignore in
          (match submit_delivery ~base_path:config.Workspace.base_path ~keeper_name
                   ~operation_id ~source ~input ~delivery ~content ~surface_context with
           | Error None -> Gate_protocol.Unavailable_result
           | Error (Some detail) -> Gate_protocol.Keeper_error_result (redact_text detail)
           | Ok acceptance ->
             notify External_activity.Message;
             let operation_id = Keeper_chat_operation.Operation_id.to_string operation_id in
             let status,phase,fields = receipt_fields acceptance in
             let message_request : Gate_protocol.message_request =
               { request_id = operation_id
               ; destination_type = "keeper"
               ; destination_id = keeper_name
               ; channel
               ; actor_id = non_empty_opt channel_user_id
               ; status
               ; modalities =
                   (match delivery.attachments with [] -> [ "text" ] | _ -> [ "text"; "image" ])
               ; transport = non_empty_opt channel
               ; metadata = receipt_metadata fields metadata
               }
             in
             Gate_protocol.Reply
               { content =
                   redact_text
                     (Printf.sprintf
                        "%s accepted operation %s (%s)"
                        keeper_name
                        operation_id
                        phase)
               ; structured = None
               ; stats = None
               ; message_request = Some message_request
               })))

let accept_connector ~delivery =
  accept_connector_source ~model_choice:None ~delivery

let accept_connector_with_model ~model_choice ~delivery =
  accept_connector_source ~model_choice:(Some model_choice)
    ~delivery:{ delivery with fork_candidate = None }

(* [Channel_gate.handle_inbound_with] records every dispatch outcome and
   duration through [Channel_gate_metrics.record_attempt]. TEL-OK: recording
   again in this adapter would double-count the same connector attempt. *)
let dispatch ~clock ~config ~channel
    ~channel_user_id ~channel_user_name ~channel_workspace_id ~keeper_name
    ~idempotency_key ~metadata ~content =
  let workspace_id = non_empty_opt channel_workspace_id in
  let conversation_id =
    conversation_id_for_channel_context
      ~channel
      ~channel_workspace_id
      ~metadata
  in
  let external_message_id =
    external_message_id_for_channel_context ~idempotency_key ~metadata
  in
  let surface =
    surface_for_channel_context
      ~channel
      ~channel_workspace_id
      ?conversation_id
      ?external_message_id
      ()
  in
  let gate_channel =
    match non_empty_opt channel with
    | Some lane -> lane
    | None -> "gate"
  in
  match
    Keeper_continuation_channel.gate
      ~channel:gate_channel
      ~workspace_id
      ~conversation_id
      ~user_id:channel_user_id
  with
  | Error detail ->
    let redaction =
      Keeper_secret_redaction.snapshot
        ~base_path:config.Workspace.base_path
        ~keeper_name:(String.trim keeper_name)
    in
    Gate_protocol.Keeper_error_result
      (Keeper_secret_redaction.redact_text redaction detail)
  | Ok continuation_channel ->
    accept_connector
      ~delivery:
        { continuation_channel
        ; fork_candidate = None
        ; mention_source = Message_body
        ; surface
        ; conversation_id
        ; external_message_id
        ; workspace_id
        ; attachments = []
        }
      ~clock
      ~config
      ~channel
      ~channel_user_id
      ~channel_user_name
      ~channel_workspace_id
      ~keeper_name
      ~idempotency_key
      ~metadata
      ~content
