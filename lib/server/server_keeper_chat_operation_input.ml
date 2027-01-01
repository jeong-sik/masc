type operation_payload =
  { payload : Server_keeper_chat_request.keeper_chat_stream_request
  ; source : Keeper_chat_operation_payload.decoded_source
  ; entry : Keeper_input_entry.t  (* This operation as one tagged input. *)
  ; input_writers : Outside_text_writer.identity list
      (* Whose words the turn's rendered input carries
         ({!Keeper_input_entry.writers}). *)
  ; input_marker : Keeper_input_marker.t
      (* The mark the rendered input's host lines open with. *)
  ; slack_bot_id : Authz_types.Slack_bot_id.t option
  ; slack_secondary_content : bool option
      (* The same observation as the turn's quoted writers. *)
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

module Originals = Server_slack_original_messages

type batch =
  { base_dir : string
  ; batch_keeper : string
  ; head_operation : Keeper_chat_operation.Operation_id.t
  ; head_source : Yojson.Safe.t
  ; head_context : Originals.message_context option
  ; members : batch_member_input list
  }

let operation_input_of_payload (payload : Server_keeper_chat_request.keeper_chat_stream_request) =
  Keeper_chat_operation_payload.encode_input
    { message = payload.message
    ; user_blocks = payload.user_blocks
    ; guidance = payload.guidance
    ; surface_context = payload.surface_context
    ; attachments = payload.attachments
    }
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
  | Server_keeper_chat_request.Route_speaker, Authz_types.Principal.Human user_id ->
    (match Runtime_account_access.engine_keeper_admission keeper_name with
     | Runtime_account_access.Active_person_keeper _ | Runtime_account_access.Owner_disabled _ ->
       Keeper_chat_operation_payload.admit_person_caller ~engine_name:keeper_name ~user_id
         ~channel:Authz_types.Channel.Direct ~pat:pat_binding
       |> Result.map (fun caller -> Person_keeper_caller caller)
     | Runtime_account_access.Registered_operator_keeper
     | Runtime_account_access.Unregistered_keeper
     | Runtime_account_access.Authz_uncertain -> Ok (Writer user_id))
  | Server_keeper_chat_request.Route_speaker, Authz_types.Principal.Service (_ : Authz_types.Service_id.t)
  | ( (Server_keeper_chat_request.Sender_keeper (_ : Keeper_identity.Keeper_id.t) | Server_keeper_chat_request.Agent_session (_ : string))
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
    if Server_keeper_chat_request.has_external_speaker payload
    then Error "connector operations must enter through the typed connector ingress"
    else Keeper_continuation_channel.dashboard ~thread_id
  in
  (* The chat route writes a Dashboard or Gate source. A sender Keeper there
     is refused by [source_to_json]; an agent session has no field there at
     all, since only the Agent surface names one. *)
  let* sender_keeper =
    match payload.Server_keeper_chat_request.sender with
    | Server_keeper_chat_request.Route_speaker -> Ok None
    | Server_keeper_chat_request.Sender_keeper keeper_id -> Ok (Some keeper_id)
    | Server_keeper_chat_request.Agent_session _ ->
      Error "an agent session submits through the Keeper tool surface, not the chat route"
  in
  source_encoder_of_person person
    ~submitted_by:(Auth_gate.actor_of_principal principal)
    ~thread_id
    ~continuation_channel
    ~surface:(Server_keeper_chat_request.chat_surface_of_request payload)
    ~channel:payload.Server_keeper_chat_request.channel
    ~channel_user_id:payload.Server_keeper_chat_request.channel_user_id
    ~channel_user_name:payload.Server_keeper_chat_request.channel_user_name
    ~channel_workspace_id:payload.Server_keeper_chat_request.channel_workspace_id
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
             Keeper_discord_inbound_media.load ~base_path ~clock ~keeper_name source
           in
           let warnings = List.map Keeper_discord_inbound_media.warning media.failures in
           (media.files, warnings)
       in
       let slack = Keeper_slack_inbound_files.load ~base_path ~clock ~keeper_name source in
       let slack_warnings =
         List.map
           (fun ((file : Keeper_chat_operation_payload.slack_file), failure) ->
              Printf.sprintf "[Slack file %s (%s) not read: %s]" file.file_id
                (Option.value file.name ~default:"unnamed")
                (Keeper_slack_inbound_files.reason failure))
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
         let att_store = Attachment_store.create ~base_path in
         let attachments = Option.value row.attachments ~default:[] in
         let* accepted = Keeper_connector_file.accepted_files
             ~admitted:source.connector_attachments attachments in
         let rec rehydrate acc = function
           | [] -> Ok (List.rev acc)
           | (sha256, file) :: rest ->
             let* restored =
               Keeper_chat_attachment.restore ~store:att_store ~keeper:keeper_name ~sha256 file
             in
             rehydrate (restored :: acc) rest
         in
         let* files = rehydrate [] accepted in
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

(* The history can hold a reply as if it had been sent. Say so when its
   delivery is recorded as failed and no later input could. A read that fails
   leaves the lines out: the turn still answers its own input. *)
let undelivered_replies ~base_path ~keeper_name ~current_input =
  let hears_failure ~(input : Keeper_chat_operation_payload.decoded_source)
      ~(failed : Keeper_chat_operation_payload.decoded_source) =
    Keeper_continuation_channel.receives_delivery_notice ~failed:failed.continuation_channel
      ~incoming:input.continuation_channel ~external_message_id:input.external_message_id
  in
  let scope =
    { Keeper_chat_operation_store.current_input
    ; read_source = Keeper_chat_operation_payload.source_of_json
    ; hears_failure
    }
  in
  match Keeper_owner_registry.undelivered_replies ~base_path ~keeper_name ~scope with
  | Ok { replies; unreadable_sources } ->
    if unreadable_sources > 0 then
      Log.Server.warn "skipped unreadable delivery sources (keeper=%s, count=%d)"
        keeper_name unreadable_sources;
    List.filter_map Keeper_input_entry.undelivered_reply replies
  | Error error ->
    Log.Server.warn "the undelivered replies were not read (keeper=%s): %s" keeper_name
      (Keeper_owner_registry.command_error_to_string error);
    []
;;

let slack_origin (source : Keeper_chat_operation_payload.decoded_source) =
  match source.surface with
  | Surface_ref.Slack { channel_id; team_id; _ } ->
    Option.map (fun ts -> { Originals.channel_id; ts; team_id; user_id = source.channel_user_id })
      source.external_message_id
  | Surface_ref.Dashboard _ | Discord _ | Webhook _ | Agent | Broadcast | Gate _ -> None
;;

let context_failure = function
  | Originals.Attention_unavailable _ ->
    Operation_source_unavailable "Slack message authorship could not be read"
  | Originals.Inconsistent_origin ->
    Operation_input_invalid "Slack message authorship conflicts with its original"
;;

let slack_context (recorded : Originals.message_context option)
    (source : Keeper_chat_operation_payload.decoded_source) =
  match source.surface with
  | Surface_ref.Slack _ ->
    let mentions, secondary, bot_id =
      match recorded, source.external_message_id with
      | Some { mentions; secondary; bot_id }, Some _ -> mentions, secondary, bot_id
      | None, Some _ -> [], None, None
      (* A reaction names the Keeper's reply thread and carries no
         external message of its own (Server_slack_reaction_intake). *)
      | _, None -> [], Some false, None
    in
    let mention_lines =
      match source.external_message_id with
      | None -> []
      | Some message_id ->
        let mentioned =
          List.map (fun ({ user_id; name } : Keeper_external_attention.named_mention) ->
            { Server_discord_turn_context.kind = Discord_gateway_state.User_mention
            ; id = user_id
            ; name = Some name
            }) mentions
        in
        Server_discord_turn_context.message_lines ~message_id
          { Server_discord_turn_context.reply = Not_a_reply; mentioned }
    in
    let other_sources =
      Slack_message_admission.secondary_writers secondary
      |> List.map (fun writer -> Keeper_input_entry.Written_by (writer,
           "> Secondary Slack attachment provenance is unverified."))
    in
    mention_lines @ other_sources, secondary, bot_id
  | Surface_ref.Dashboard _ | Discord _ | Webhook _ | Agent | Broadcast | Gate _ -> [], None, None
;;

let invalid result = Result.map_error (fun detail -> Operation_input_invalid detail) result

let assemble_payload ~resolved_base_path ?connector_source ?batch ~recorded
    ~media_store ~keeper_name ~operation_id ~input_marker ~chat_writer ~received_at
    ~after_cut_run ~(source : Keeper_chat_operation_payload.decoded_source) ~input () =
  let open Result.Syntax in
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
  let undelivered_replies =
    match connector_source with
    | Some (base_path, _) ->
      undelivered_replies ~base_path ~keeper_name ~current_input:source
    | None -> []
  in
  let* instructions =
    Keeper_chat_operation_payload.render_guidance input.guidance
    |> Result.map_error (fun detail -> Operation_source_unavailable detail)
  in
  let turn_instructions =
    Server_keeper_chat_request.combined_turn_instructions
      ~turn_instructions:instructions
      ~surface_context:input.surface_context
  in
  let slack_lines, slack_secondary_content, slack_bot_id = slack_context recorded source in
  let speaker = Keeper_request_speaker.person_of_source ~chat_writer source in
  let entry =
    { Keeper_input_entry.speaker = Keeper_input_speaker.Person speaker
    ; writer =
        Keeper_input_entry.speaker_writer
          ?slack_bot_id
          ~accounts_off:Keeper_turn_principal.accounts_off
          ~dashboard_sender:(Keeper_chat_operation_payload.dashboard_writer source)
          ~surface:source.surface
          ~reply_to:source.continuation_channel
          speaker
    ; surface = source.surface
    ; received_at
    ; reply_to = source.continuation_channel
    ; quoted =
        Option.fold ~none:[] ~some:Keeper_input_entry.earlier_run_cut_off after_cut_run
        @ undelivered_replies
        @ slack_lines
        @ Option.fold ~none:[] ~some:(fun (c : Gate_keeper_backend.connector_turn_context) -> c.quoted)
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
     (an earlier run that was cut, undelivered replies, the message it answers,
     the room's passive lines) goes on the head member. *)
  let entries, input_operations =
    match batch with
    | None ->
      ( [ entry ]
      , if Keeper_chat_operation_batch.supplies_message ~message ~user_blocks:input.user_blocks
        then [ operation_id, message ]
        else [] )
    | Some { members; _ } ->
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
    { Server_keeper_chat_request.request_id = operation_id
    ; name = keeper_name
    ; message
    ; user_blocks = input.user_blocks
    ; guidance = input.guidance
    ; surface_context = input.surface_context
    ; channel = source.channel
    ; channel_user_id = source.channel_user_id
    ; channel_user_name = source.channel_user_name
    ; channel_workspace_id = source.channel_workspace_id
    ; sender = Server_keeper_chat_request.request_sender_of_source source
    ; attachments = input.attachments
    ; direct_message
      (* Rebuilt from the durable operation for execution, not received from
         a client: there is no reconnect, so the position is the one an
         absent field means. *)
    ; admission_intent = Server_keeper_chat_request.Queue_only
    ; since_seq = Server_keeper_chat_replay.Whole_turn
    }
  in
  Ok
    { payload
    ; source
    ; entry
    ; input_writers = Keeper_input_entry.writers entries
    ; input_marker
    ; slack_bot_id
    ; slack_secondary_content
    ; passive_quote = Server_discord_turn_context.passive_quote passive
    ; chat_writer
    }
;;

(* The head's merged input changes its blocks, never the original Slack
   observation used to write its row. Do not open the log again here. *)
let operation_payload_of_json ?base_path ?connector_source ?batch
    ~media_store ~keeper_name ~operation_id ~input_marker ~chat_writer ~received_at
    ~after_cut_run ~source ~input () =
  let open Result.Syntax in
  let resolved_base_path =
    match base_path, connector_source with
    | Some bp, _ -> Some bp
    | None, Some (bp, _) -> Some bp
    | None, None -> None
  in
  let* decoded = invalid (Keeper_chat_operation_payload.source_of_json source) in
  let* recorded =
    match batch with
    | Some b ->
      if Keeper_chat_operation.Operation_id.equal b.head_operation operation_id
         && String.equal b.batch_keeper keeper_name && resolved_base_path = Some b.base_dir
         && Yojson.Safe.equal b.head_source source
      then Ok b.head_context
      else Error (Operation_input_invalid "batch input does not match its head")
    | None ->
      match resolved_base_path, slack_origin decoded with
      | Some base_path, Some { channel_id; ts; team_id; user_id } ->
        Originals.recorded_message_context ~base_path ~keeper_name ~channel_id ~ts ~team_id ~user_id
        |> Result.map_error context_failure
      | _ -> Ok None
  in
  assemble_payload ~resolved_base_path ?connector_source ?batch ~recorded
    ~media_store ~keeper_name ~operation_id ~input_marker ~chat_writer ~received_at
    ~after_cut_run ~source:decoded ~input ()
;;

(* The mark of the turn a head operation opens: the host key under the
   workspace's .masc folder, made the first time a turn needs it. *)
let input_marker_of_operation ~base_path operation_id =
  Keeper_input_marker.load_or_create ~dir:(Common.masc_dir_from_base_path ~base_path)
  |> Result.map (fun key -> Keeper_input_marker.of_operation key operation_id)
  |> Result.map_error Keeper_input_marker.error_to_string

(* [chat_writer] is the head's judgment. A batch shares a writer and a
   route, but its individual originals may name different people or carry
   different secondary content. Check every original before the first write. *)
let persist_batch_user_rows ~base_dir ~keeper_name ~input_marker ~chat_writer members =
  let open Result.Syntax in
  match members with
  | [] | [_] -> Ok None
  | (head : Keeper_chat_operation.t) :: _ :: _ ->
    let map_members f values =
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | value :: rest ->
          let* result = f value in
          loop (result :: acc) rest
      in
      loop [] values
    in
    let source_of (operation : Keeper_chat_operation.t) =
      let* input = match operation.input with
        | Some input -> Ok input
        | None -> Error (Operation_input_invalid "active batch member has no original input")
      in
      let+ source = invalid (Keeper_chat_operation_payload.source_of_json operation.source) in
      (operation, source, input), slack_origin source
    in
    let* addressed = map_members source_of members in
    let* originals = Originals.with_recorded_contexts ~base_path:base_dir ~keeper_name addressed
      |> Result.map_error context_failure in
    let media_store = Tool_blob_media_store.of_base_path ~base_path:base_dir in
    let prepare (((operation : Keeper_chat_operation.t), source, input), recorded) =
      let+ decoded = assemble_payload ~resolved_base_path:(Some base_dir) ~recorded ~media_store
        ~keeper_name ~operation_id:operation.operation_id ~input_marker ~chat_writer
        ~received_at:operation.created_at ~after_cut_run:None ~source ~input () in
      operation.operation_id, decoded
    in
    let* prepared = map_members prepare originals in
    let persist (operation_id, (decoded : operation_payload)) =
      let source = decoded.source in
      (* Attribute text before combining the members. A different member
         can supply the same string while this one's blocks omit it. *)
      let supplied_text =
        if Keeper_chat_operation_batch.supplies_message
             ~message:decoded.payload.Server_keeper_chat_request.message ~user_blocks:decoded.payload.Server_keeper_chat_request.user_blocks
        then Some decoded.payload.Server_keeper_chat_request.message
        else None
      in
      let included = { member_operation = operation_id; supplied_text; entry = decoded.entry } in
      match source.user_row_origin with
      | Keeper_chat_store.Already_persisted_upstream -> Ok included
      | Needs_append ->
        let* request_id = invalid (Keeper_chat_delivery_identity.Request_id.of_string
          (Keeper_chat_operation.Operation_id.to_string operation_id)) in
        Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
          ~content:decoded.payload.Server_keeper_chat_request.message ~attachments:decoded.payload.Server_keeper_chat_request.attachments
          ~surface:source.surface
          ~speaker:(Server_keeper_chat_request.chat_speaker_of_request ~chat_writer decoded.payload)
          ?conversation_id:source.conversation_id ?external_message_id:source.external_message_id
          ?workspace_id:source.workspace_id
          ?sender_workspace_id:
            (Keeper_continuation_channel.slack_sender_team_id source.continuation_channel)
          ?slack_bot_id:decoded.slack_bot_id
          ?slack_secondary_content:decoded.slack_secondary_content
          ?dashboard_sender:(Keeper_chat_operation_payload.dashboard_writer source)
          ~mention_policy:(Keeper_chat_operation_payload.mention_policy source.surface)
          ~extra_mentions:source.extra_mentions ()
        |> Result.map_error (fun detail -> Operation_source_unavailable detail)
        |> Result.map (fun _ -> included)
    in
    let+ members = map_members persist prepared in
    let head_context = match originals with (_, recorded) :: _ -> recorded | [] -> None in
    Some { base_dir; batch_keeper = keeper_name; head_operation = head.operation_id
         ; head_source = head.source; head_context; members }
;;
