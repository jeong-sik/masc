open Keeper_meta_contract
open Keeper_connector_post_replay

let with_connector_post_gate_execution
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      prepare
  =
  Keeper_external_gate.with_prepared_gate_execution
    ~config
    ~meta
    ?continuation_channel
    ?gate_context
    ?gate_grant
    ~operation:Keeper_gate.connector_post_gate_operation
    ~effect_kind
    ~destination
    ~input
    ~call_summary
    prepare
;;

let replay_connector_post_with_senders
      ~config
      ~(meta : keeper_meta)
      ~release_post
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?discord_document_send
      ?discord_send
      ?slack_send
      ?slack_question_edit
      ?slack_files_send
  =
  let continuation_channel =
    Option.map Keeper_surface_channel.normalize_discord_continuation_channel continuation_channel
  in
  let succeed connector ?message_id () =
    Keeper_tool_execution.success
      (Keeper_surface_post.ok_json ~surface:connector ?message_id ())
  in
  (* [row] is the conversation row a send wrote: the timeline reads the post
     from there. *)
  let post ?(uploads = fun () -> []) channel =
    let observe = External_activity_capture.chat
        ~base_path:config.Workspace.base_path ~keeper:meta.name channel in
    fun ?row outcome ->
      observe ~uploads:(uploads ())
        ?source:(Option.map (fun message_id -> External_activity.Posted_message { message_id }) row)
        (External_activity.Post outcome)
  in
  (* A turn already stopped sends nothing. One stopped during the send may
     have sent the message, so [stopped] records what is known of it. *)
  let sending ~stopped send =
    Eio.Fiber.check ();
    try send () with
    | Eio.Cancel.Cancelled _ as exn ->
      Eio.Cancel.protect stopped;
      raise exn
  in
  (* The message is in the channel by now. A stop waits for the Keeper's
     conversation and the timeline to have it. *)
  let record_sent ~(observe : ?row:string -> External_activity.outcome -> unit) outcome append =
    Eio.Cancel.protect (fun () ->
      let row = append () in
      observe ?row:(Result.to_option row) outcome;
      Result.map ignore row)
  in
  (* The provider may already have delivered the message. Persist its
     receipt and its chat row independently, and always publish the row
     that succeeded. Neither failure is a reason to repost. *)
  let record_post ?(on_missing_receipt = ignore) ~ask_id ~message_id ~observe append =
    let delivery, history = Eio.Cancel.protect (fun () ->
      let delivery =
        match ask_id, message_id with
        | Some ask_id, Some message_id ->
          (try Keeper_ask_store.remember_delivery ~base_path:config.Workspace.base_path
                 ~keeper_name:meta.name ~ask_id ~message_id
           with exn ->
             Llm_provider.Reserved_exn.reraise_if_reserved exn;
             Error "question message receipt unavailable")
        | Some _, None -> Error "missing question message id"
        | None, (Some _ | None) -> Ok ()
      in
      delivery, record_sent ~observe Confirmed append)
    in
    match delivery, history with
    | Ok (), Ok () -> Ok ()
    | Ok (), Error detail -> Error ("message sent, but local chat persistence failed: " ^ detail)
    | Error _, history ->
      on_missing_receipt ();
      let fallback = "Question receipt unavailable. Answer on the dashboard and do not repost." in
      Error (if Result.is_ok history then fallback else fallback ^ " The chat row is also unavailable.")
  in
  (* A long message goes out in parts. Those in the channel when it fails or
     is stopped go into the conversation, or the Keeper posts them again.
     [parts] is newest first. *)
  let record_unfinished ~(observe : ?row:string -> External_activity.outcome -> unit)
      ~between ~append parts =
    match List.rev parts with
    | [] -> observe Unconfirmed; Ok ()
    | parts ->
      record_sent ~observe Unconfirmed (fun () -> append (String.concat between parts))
  in
  (* [effect_disposition] decides whether the keeper may correct and retry
     inside the same provider turn ({!Keeper_runtime_failure_route}: a proven
     pre-effect rejection must never reach the terminal effect boundary), so
     each connector supplies what its transport actually proves instead of
     defaulting every failure to "outcome unknown". *)
  let fail connector ~effect_disposition detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send failed: %s" connector detail))
  in
  let fail_after_effect connector detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_post_effect
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send applied: %s" connector detail))
  in
  (* Part of a post is in the channel and the rest is not, or may not be.
     "Applied" would tell the Keeper it all went through, and "not applied"
     would invite a repost of the posted part, so the outcome is unknown and
     the detail names what is there. *)
  let fail_partial connector detail =
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      (Keeper_surface_post.error_json
         (Printf.sprintf "%s send partly applied: %s" connector detail))
  in
  fun replay ->
  let target = connector_post_replay_target replay in
  let effect_kind =
    Keeper_tool_effect.post_effect ~continuation:continuation_channel target
  in
  let place =
    Keeper_call_destination.post
      ~base_path:config.Workspace.base_path
      ~keeper_name:meta.name
      (Keeper_surface_post.delivery_target_of_post_target target)
  in
  let discord_post ~still_wanted ~input ~channel_id ~content
      ~mention_user_ids ~files ~reply_to_message_id =
    with_connector_post_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~effect_kind
      ~destination:place
      ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun () ->
    let planned = Keeper_post_uploads.discord_ids files in
    (* A voice post requires one upload even if transcoding fails. Its
       source ID counts here but cannot link the outgoing clip in chat. *)
    let pending =
      match files with
      | Keeper_surface_post.Voice_message sha256 -> [sha256]
      | Text_only | Files _ -> planned
    in
    let uploads = ref (Connector_upload.before_post Discord ~files:pending) in
    let destination =
      Keeper_surface_discord_delivery.discord_post_destination ~base_path:config.Workspace.base_path ~keeper_name:meta.name
        ~continuation_channel ~channel_id
    in
    let observe = post ~uploads:(fun () -> !uploads)
        (External_activity.Discord { guild_id = destination.guild_id }) in
    match still_wanted () with
    | Error (why, detail) ->
      observe Not_sent;
      let class_ = match why with
        | Discord_rest_client.Withdrawn -> Tool_result.Workflow_rejection
        | Unverifiable -> Tool_result.Runtime_failure in
      Error
        (Keeper_tool_execution.failure ~class_
           ~effect_disposition:Tool_result.Proven_pre_effect
           (Keeper_surface_post.error_json detail))
    | Ok question ->
    (* Read after approval: the bytes sent are the bytes stored now. A
       missing or unreadable file, or audio that does not transcode, stops
       the post before anything is sent. *)
    (match
       let open Result.Syntax in
       let* delivery =
         Keeper_surface_discord_delivery.prepare_discord_delivery ~base_path:config.Workspace.base_path
           ~channel_id ~reply_to_message_id ~content ~files replay
         |> Result.map_error (fail Keeper_surface_post.discord_label
                                ~effect_disposition:Tool_result.Proven_pre_effect)
       in
       let+ () =
         Keeper_surface_discord_delivery.release_discord_delivery ~release_post
           (Keeper_surface_answer_cable.conversation_in_hand ~continuation_channel (connector_post_replay_target replay))
           ~content ~mention_user_ids delivery
       in
       delivery
     with
    | Error refusal ->
      observe Not_sent;
      Error refusal
    | Ok delivery ->
    Ok (fun (_ : Keeper_gate.authorization_source) ->
    (* A multipart request is the final part. A confirmed text prefix
       cannot confirm the files. Count the approved request, including
       spoilers, without storing the hidden attachment identifiers. *)
    let report =
      let required = true in
      match delivery with
      | Keeper_surface_discord_delivery.Presentation _ ->
        Connector_upload.discord_reports ~required ~files:planned
      | Keeper_surface_discord_delivery.Ordinary (_, attachments) ->
        let files = Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments in
        Connector_upload.discord_reports ~required ~files
    in
    (* Until the final request starts, a text prefix may be in flight.
       Only a response from that request can rule out the whole post. *)
    let final_request = ref None in
    uploads := report Connector_laws.Unshared;
    let on_file_post status =
      final_request := Some status;
      uploads := report status
    in
    (* The text in the channel goes into the Keeper's conversation, with the
       files when the whole message went out. *)
    let record_posted_text ?blocks content =
      let channel_name =
        Keeper_connector_names.recall ~base_dir:config.Workspace.base_path
          ~connector:Channel_gate_discord_state.channel
          ~scope:Keeper_connector_names.Channel ~id:channel_id
      in
      let surface = Surface_ref.Discord
          { guild_id = destination.guild_id; channel_id; channel_name
          ; parent_channel_id = destination.parent_channel_id
          ; thread_id = destination.thread_id }
      in
      Keeper_chat_store.append_assistant_message_result
        ~base_dir:config.Workspace.base_path
        ~keeper_name:meta.name
        ~content
        ~surface
        ?conversation_id:destination.conversation_id
        ?turn_ref
        ?blocks
        ()
    in
    let parts = ref [] in
    let on_posted text = parts := text :: !parts in
    let record_unfinished () =
      record_unfinished ~observe ~between:"\n" ~append:(fun text -> record_posted_text text)
        !parts
    in
    let stopped () =
      match !parts, !final_request with
      | [], Some Connector_laws.Unshared -> observe Not_sent
      | [], (None | Some (Share_unknown | Shared _)) | _ :: _, _ ->
        ignore (record_unfinished () : (unit, string) result)
    in
    let send_result =
      sending ~stopped @@ fun () ->
      let authorize =
        match replay with
        | Replay_discord_post _ -> destination.current
        | Replay_discord_ask_post _ ->
          (fun () -> still_wanted () |> Result.map ignore |> Result.map_error fst)
        | Replay_slack_post _ | Replay_native_post _ -> (fun () -> Error Discord_rest_client.Withdrawn)
      in
      let module Channel = Channel_gate_discord_state in
      let single result = Result.map_error (fun e -> Channel.Send_failed e) result in
      (* Check the clock before the first write, including any caption
         preceding an upload or plain text for a dashboard-only question. *)
      let timed send =
        match Eio_context.get_clock_opt () with
        | Some clock -> send clock
        | None ->
          let reason = Discord_rest_client.Request_refused "Discord request clock unavailable" in
          Error (Channel.Send_failed (Channel.Rest_error reason))
      in
      match delivery, discord_send with
      | Keeper_surface_discord_delivery.Presentation (_, request, _), _ ->
        (match discord_document_send with
         | Some send -> single (send ~on_file_post request)
         | None ->
           timed (fun clock ->
             single (Channel.send_document ~on_file_post ~authorize ~clock request)))
      | Keeper_surface_discord_delivery.Ordinary (content, attachments), Some send ->
        send ~channel_id ~content ~reply_to_message_id ~mention_user_ids ~attachments
          ~on_posted ~on_file_post
      | Keeper_surface_discord_delivery.Ordinary (content, None), None ->
        timed (fun clock ->
          single @@ match question with
          | Some (_, question) ->
            Channel.send_question ~authorize ~clock ~channel_id ?reply_to_message_id question
          | None ->
            Channel.send_message ~authorize ~clock ~channel_id ~content
              ?reply_to_message_id ~mention_user_ids ~on_posted ())
      | Keeper_surface_discord_delivery.Ordinary (content, Some (Channel.Uploads (first, rest))), None ->
        timed (fun clock ->
          Channel.send_files ~on_file_post ~authorize ~clock ~channel_id ~content
            ?reply_to_message_id ~mention_user_ids ~on_posted ~files:(first, rest) () |> single)
      | Keeper_surface_discord_delivery.Ordinary (content, Some (Channel.Voice clip)), None ->
        timed (fun clock ->
          Channel.send_voice_message ~on_file_post ~authorize ~clock ~channel_id ~content
            ?reply_to_message_id ~mention_user_ids ~on_posted ~clip ())
    in
    (match send_result with
     | Error (Channel_gate_discord_state.Send_failed send_error) ->
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_send_error send_error
       in
       let failed disposition =
         observe (match disposition with
           | Tool_result.Proven_pre_effect -> Not_sent
           | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
         fail Keeper_surface_post.discord_label ~effect_disposition:disposition detail
       in
       (match send_error with
        | Channel_gate_discord_state.Missing_token -> failed Tool_result.Proven_pre_effect
        | Channel_gate_discord_state.Rest_error error ->
          (* A 4xx is Discord declining to create the message; anything else
             may have committed, so a repost could show it twice. *)
          failed
            (if Discord_rest_client.rejected_before_effect error
             then Tool_result.Proven_pre_effect
             else Tool_result.Effect_outcome_unknown)
        | Channel_gate_discord_state.Partially_posted _ ->
          (match record_unfinished () with
           | Error persist_detail ->
             fail_partial Keeper_surface_post.discord_label
               (detail ^ "; local chat persistence of the posted part also failed: "
                ^ persist_detail)
           | Ok () -> fail_partial Keeper_surface_post.discord_label detail))
     | Error (Channel_gate_discord_state.Voice_failed_after_text _ as post_error) ->
       (* Discord returned the text's id, so the text is in the channel: the
          Keeper is told so and the conversation records it, or posting the
          text again would show it twice. *)
       let detail =
         Format.asprintf "%a" Channel_gate_discord_state.pp_post_error post_error
       in
       (match record_sent ~observe Unconfirmed (fun () -> record_posted_text content) with
        | Error persist_detail ->
          fail_partial Keeper_surface_post.discord_label
            (detail ^ "; local chat persistence of the text also failed: " ^ persist_detail)
        | Ok () -> fail_partial Keeper_surface_post.discord_label detail)
     | Ok message_id ->
       let attachment_ids, uploads = match delivery with
         | Keeper_surface_discord_delivery.Presentation (document, _, uploads) ->
           uploads
           |> List.filter (fun (sha256, _) ->
             Discord_document.shows document (Attachment_store.id_of_sha256 sha256))
           |> List.split
         | Keeper_surface_discord_delivery.Ordinary (_, attachments) ->
           planned,
           Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments
       in
       let sent =
         uploads |> List.map (fun upload ->
           Keeper_chat_blocks.sent_file
             ~name:(Discord_rest_client.upload_filename upload)
             ~mime_type:(Discord_rest_client.upload_media_type upload)
             ~size_bytes:(Discord_rest_client.upload_byte_size upload))
       in
       (match
          record_post ~ask_id:(Option.map fst question) ~message_id:(Some message_id)
            ~observe (fun () ->
            record_posted_text
              ?blocks:(Keeper_chat_blocks.with_sent_files ~attachment_ids content sent) content)
        with
        | Error detail ->
          fail_after_effect Keeper_surface_post.discord_label detail
        | Ok () -> succeed Keeper_surface_post.discord_label ~message_id ()))))
  in
  match replay with
  | Replay_native_post {input;route;content} ->
    Keeper_external_gate.with_external_gate_execution ~config ~meta ?continuation_channel
      ?gate_context ?gate_grant ~operation:Keeper_gate.connector_post_gate_operation
      ~effect_kind ~destination:place ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun _ ->
    let observe =
      let observe = post (match Keeper_native_origin_reply.protocol route with
        | `Telegram -> Telegram | `Imessage -> Imessage) in
      (* The timeline reads no text for these two services. *)
      fun ?row:_ outcome -> observe outcome in
    let connector = Keeper_native_origin_reply.connector route in
    (match Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route with
     | Error detail -> observe Not_sent; fail connector
         ~effect_disposition:Tool_result.Proven_pre_effect detail
     | Ok () ->
       match Eio_context.get_clock_opt () with
       | None -> observe Not_sent; fail connector
           ~effect_disposition:Tool_result.Proven_pre_effect "native reply requires the runtime clock"
       | Some clock ->
         let append content =
           Keeper_chat_store.append_assistant_message_result
             ~base_dir:config.Workspace.base_path ~keeper_name:meta.name ~content
             ~conversation_id:(Keeper_native_origin_reply.conversation_id route)
             ~surface:(Keeper_native_origin_reply.surface route) ?turn_ref () in
         let parts = ref [] in
         let record_unfinished () = record_unfinished ~observe ~between:"" ~append !parts in
         match
           sending ~stopped:(fun () -> ignore (record_unfinished () : (unit, string) result))
             (fun () ->
               Keeper_native_origin_reply.send ~clock route ~content
                 ~check_resume:(fun () -> Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route)
                 ~on_posted:(fun text -> parts := text :: !parts))
         with
         | Error detail ->
           (match record_unfinished (), !parts with
            | Error persist_detail, _ ->
              fail_partial connector
                (detail ^ "; local chat persistence of the posted part also failed: "
                 ^ persist_detail)
            | Ok (), _ :: _ -> fail_partial connector detail
            | Ok (), [] ->
              fail connector ~effect_disposition:Tool_result.Effect_outcome_unknown detail)
         | Ok () ->
           match record_sent ~observe Confirmed (fun () -> append content) with
           | Error detail -> fail_after_effect connector
               ("message sent, but local chat persistence failed: " ^ detail)
           | Ok () -> succeed connector ())
  | Replay_discord_post
      { input; channel_id; content; document; mention_user_ids; files; reply_to_message_id; approved = _ } ->
    let content = Option.fold ~none:content ~some:Discord_document.text document in
    discord_post ~still_wanted:(fun () -> Ok None) ~input ~channel_id ~content ~mention_user_ids
      ~files ~reply_to_message_id
  (* A question post goes out as a Keeper's Discord post does, with no one
     named and no file, and only while the question is still open: the
     approval can come after the question was answered or withdrawn on the
     dashboard, and the question record is the authority. *)
  | Replay_discord_ask_post
      { input; ask_id; channel_id; content; reply_to_message_id } ->
    discord_post
      ~still_wanted:(fun () ->
        Keeper_surface_question.discord_question_valid ~base_path:config.Workspace.base_path
          ~keeper_name:meta.name ~ask_id ~channel_id ~reply_to_message_id ~input)
      ~input ~channel_id ~content ~mention_user_ids:[]
      ~files:Keeper_surface_post.Text_only ~reply_to_message_id
  | Replay_slack_post
      { input; ask_id; channel_id; thread_ts; content; blocks; mention_user_ids; files; approved } ->
    with_connector_post_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~effect_kind
      ~destination:place
      ~input
      ~call_summary:(connector_post_call_summary replay)
    @@ fun () ->
    let planned = Keeper_post_uploads.slack_ids files in
    let uploads = ref (Connector_upload.before_post Slack ~files:planned) in
    (* Re-validate the Slack target after approval: a Keeper whose own app
       closed, or whose app file went away, while approval waited does not
       post, and the token is the Keeper's own app's. *)
    let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
    let team_id = Keeper_surface_slack_post.slack_post_team ~slack_reach ~continuation_channel ~channel_id in
    let observe = post ~uploads:(fun () -> !uploads) (External_activity.Slack { team_id }) in
    (match
       let open Result.Syntax in
       let* prepared_files =
         Keeper_surface_slack_post.slack_files_prepare ~approved ~base_path:config.Workspace.base_path files
         |> Result.map_error (fail Keeper_surface_post.slack_label
                                ~effect_disposition:Tool_result.Proven_pre_effect)
       in
       let+ () =
         Keeper_surface_answer_cable.release_text ~release_post
           (Keeper_surface_answer_cable.conversation_in_hand ~continuation_channel (connector_post_replay_target replay))
           ~text:(Keeper_chat_slack_blocks.file_comment_text ~mention_user_ids content)
           ~parts:
             (List.map (fun block -> Keeper_chat_review.Layout block) blocks
              @ List.map (fun (file : Slack_rest_client.upload_file_spec) ->
                  Keeper_surface_discord_delivery.sent_file ~name:file.filename ~title:file.title
                    ~media_type:file.content_type ~bytes:(String.length file.bytes))
                  prepared_files)
       in
       prepared_files
     with
     | Error refusal ->
       observe Not_sent;
       Error refusal
     | Ok prepared_files ->
     Ok (fun authority ->
     let review =
       Keeper_surface_slack_post.slack_post_review ~base_path:config.Workspace.base_path ~keeper_name:meta.name
         ~continuation_channel ~channel_id ~ask_id authority
         ~actual_input:(fun () ->
           connector_post_gate_input ~connector:Keeper_surface_post.slack_label ~channel_id
             ~content ~mention_user_ids ?thread_ts ?ask_id ~blocks ~slack_files:files ~approved ())
     in
     let permitted = Keeper_surface_slack_post.authorize_slack_post ~keeper:meta.name ~continuation_channel ~ask_id review in
     match
       let open Result.Syntax in
       let* () =
         match review, continuation_channel with
         | Keeper_surface_slack_post.Review_without_registration, _ ->
           Error (Tool_result.Policy_rejection,
                  "The original Slack app registration is missing. Start a new post request in Slack.")
         | Keeper_surface_slack_post.Review_mismatch, _ ->
           Error (Tool_result.Policy_rejection, "The Slack post does not match the approved request.")
         | (Keeper_surface_slack_post.Reviewed_elsewhere _ | Keeper_surface_slack_post.Ordinary_post),
           Some (Keeper_continuation_channel.Slack { registration = Some _; _ }) ->
           (match Slack_apps.bot_token_for ~keeper_name:meta.name with
            | Ok token when permitted token -> Ok ()
            | Ok _ -> Error (Tool_result.Policy_rejection, "This request may no longer post to Slack.")
            | Error error -> Error (Tool_result.Dependency_unavailable, Slack_app.token_error_to_string error))
         | (Keeper_surface_slack_post.Reviewed_elsewhere _ | Keeper_surface_slack_post.Ordinary_post),
           (None | Some (Slack { registration = None; _ } | Dashboard _ | Discord _ | Telegram _
                        | Imessage _ | Gate _ | Keeper _ | Unrouted _)) -> Ok ()
       in
       let workflow message = Tool_result.Workflow_rejection, message in
       let* _target = Keeper_surface_post.resolve_target
         ~surface:Keeper_surface_post.slack_label
         ~channel_id:(Some channel_id)
         ?continuation_channel
         ?requested_thread_ts:thread_ts
         ~slack_reach
         () |> Result.map_error workflow
       in
       Keeper_surface_question.slack_question_target ~base_path:config.Workspace.base_path
         ~keeper_name:meta.name ~ask_id ~channel_id ~thread_ts ~content ~blocks
       |> Result.map_error workflow
     with
     | Error (class_, message) ->
       observe Not_sent;
       Keeper_tool_execution.failure
         ~class_
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_surface_post.error_json message)
     | Ok question_target ->
             let validated_token () =
               Result.map_error Slack_app.token_error_to_string
                 (Slack_apps.bot_token_for ~keeper_name:meta.name)
             in
             (* A Slack question can close while its approval or a retry
                is waiting. Verify its current content, then the live app
                and the writer of the originating Slack turn. *)
             let authorize token () =
               let question_open =
                 match ask_id with
                 | None -> true
                 | Some _ ->
                   match Keeper_surface_question.slack_question_target ~base_path:config.Workspace.base_path
                           ~keeper_name:meta.name ~ask_id ~channel_id ~thread_ts ~content ~blocks with
                   | Ok (Some (live, _)) -> String.equal live token
                   | Error _ | Ok None -> false
               in
               question_open
               && Channel_gate_slack_state.of_keeper ~keeper_name:meta.name = slack_reach
               && permitted token
             in
             let flight = ref false in
             let on_post = function
               | Slack_rest_client.In_flight -> flight := true
               | Rejected_429 -> flight := false
             in
             let set_upload status =
               match prepared_files with
               | [] -> ()
               | first :: rest -> uploads := [status (first, rest)]
             in
             let mark_unfinished () =
               set_upload (fun files ->
                 Connector_upload.interrupted Slack ~required:true ~files ~in_flight:!flight)
             in
             let stopped () =
               mark_unfinished ();
               observe (if !flight then Unconfirmed else Not_sent)
             in
             let send_result =
               sending ~stopped @@ fun () ->
               match prepared_files with
               | [] ->
                 (match slack_send, question_target with
                  | Some send, _ ->
                    on_post Slack_rest_client.In_flight;
                    Ok (send ~thread_ts ~channel:channel_id ~content ~blocks ~mention_user_ids)
                  | None, Some (token, _) ->
                    Ok (Keeper_chat_slack_post.post_message_with_blocks_ts ~on_post ~authorize:(authorize token)
                          ?clock:(Eio_context.get_clock_opt ()) ?thread_ts ~token
                          ~channel:channel_id ~content ~blocks ()
                        |> Result.map Option.some)
                  | None, None ->
                    Result.map
                      (fun token ->
                         Keeper_chat_slack_post.send_message_with_blocks ~on_post ~authorize:(authorize token)
                           ?clock:(Eio_context.get_clock_opt ())
                           ?thread_ts
                           ~allow_subteam:true
                           ~token
                           ~channel:channel_id
                           ~content
                           ~blocks
                           ~mention_user_ids
                           ())
                      (validated_token ()))
               | _ :: _ ->
                 (* The approved blocks are the whole message, mentions and
                    content included; without them the comment carries both. *)
                 let message =
                   match blocks with
                   | first :: rest -> Slack_rest_client.Blocks (first, rest)
                   | [] ->
                     Slack_rest_client.Comment
                       (Keeper_chat_slack_blocks.file_comment_text ~mention_user_ids
                          content)
                 in
                 let settle result =
                   set_upload (fun files -> Connector_upload.slack ~required:true ~files result);
                   match result with
                   | Error (Slack_rest_client.Staging_failed error) ->
                     Error (Keeper_chat_slack_post.keeper_reason error)
                   | Error (Sharing_failed error) -> Ok (Error error)
                   | Ok ids -> Ok (Ok (List.nth_opt ids 0))
                 in
                 (match slack_files_send with
                  | Some send ->
                    on_post Slack_rest_client.In_flight;
                    send ~channel_id ~thread_ts ~message ~files:prepared_files
                    |> Result.map_error (fun error -> Slack_rest_client.Sharing_failed error)
                    |> settle
                  | None ->
                    Result.bind (validated_token ()) (fun token ->
                      Slack_rest_client.upload_files ~authorize:(authorize token)
                        ~on_sharing:on_post ?clock:(Eio_context.get_clock_opt ())
                        ~timeout_sec:(Env_config_slack.upload_timeout_sec ())
                        ~token ~channel_id ?thread_ts ~message ~files:prepared_files ()
                      |> settle))
             in
             (match send_result with
              | Error detail ->
                observe Not_sent;
                Keeper_tool_execution.failure
                  ~class_:Tool_result.Runtime_failure
                  ~effect_disposition:Tool_result.Proven_pre_effect
                  (Keeper_surface_post.error_json detail)
              | Ok (Error send_error) ->
                observe (match Keeper_chat_slack_post.effect_disposition send_error with
                  | Tool_result.Proven_pre_effect -> Not_sent
                  | Proven_post_effect | Effect_outcome_unknown -> Unconfirmed);
                fail
                  Keeper_surface_post.slack_label
                  ~effect_disposition:(Keeper_chat_slack_post.effect_disposition send_error)
                  (Keeper_chat_slack_post.keeper_reason send_error)
              | Ok (Ok message_id) ->
                (* The only safe target is the ts just returned by this
                   post. Never substitute the thread root or a file ID. *)
                let on_missing_receipt () =
                  match question_target, message_id, files with
                  | Some (token, route), Some ts, Keeper_surface_post.Slack_text_only
                    when String.trim ts <> ""
                      && Option.is_some (Slack_ask_choice.first_action_id (`List blocks)) ->
                    (* Use the verified route retained across the send. The
                       receipt store may be down or the ask already closed. *)
                    let authorize = Slack_sender_access.authorize_reply ~keeper:meta.name ~token route in
                    if not (Keeper_ask_slack_message.retire_controls ?edit:slack_question_edit
                              ?clock:(Eio_context.get_clock_opt ()) ~token ~authorize
                              ~channel_id ~ts ~body:content
                              ~notice:"Slack에서 답할 수 없습니다. 대시보드에서 질문을 확인해 주세요."
                              ~on_failure:ignore ()) then
                      Log.Keeper.warn "Slack question controls could not be removed keeper=%s" meta.name
                  | (Some _ | None), (Some _ | None), (Slack_text_only | Slack_files _) -> ()
                in
                (* A top-level chat.postMessage opens its own thread.
                   An upload returns file IDs, never a thread root. *)
                let posted_message_id =
                  match files with
                  | Keeper_surface_post.Slack_text_only -> message_id
                  | Slack_files _ -> None
                in
                let thread_ts =
                  match thread_ts with
                  | Some _ -> thread_ts
                  | None -> posted_message_id
                in
                let sent =
                  List.map (fun (file : Slack_rest_client.upload_file_spec) ->
                    Keeper_chat_blocks.sent_file ~name:file.filename ~mime_type:file.content_type
                      ~size_bytes:(String.length file.bytes))
                    prepared_files
                in
                (match
                   record_post ~on_missing_receipt ~ask_id ~message_id ~observe (fun () ->
                     let channel_name =
                       Keeper_connector_names.recall_slack_channel
                         ~base_dir:config.Workspace.base_path ~team_id ~channel_id
                     in
                     let surface = Surface_ref.Slack { team_id; channel_id; channel_name; thread_ts } in
                     let conversation_id = Some ("slack:channel:" ^ channel_id) in
                     let stored_blocks =
                       let attachment_ids = planned in
                       match Keeper_chat_slack_blocks.posted_document blocks, sent with
                       | "", _ -> Keeper_chat_blocks.with_sent_files ~attachment_ids content sent
                       | document, [] -> Some (Keeper_chat_blocks.parse_text_to_blocks document)
                       | document, _ :: _ ->
                         Keeper_chat_blocks.with_sent_files ~attachment_ids document sent
                     in
                     Keeper_chat_store.append_assistant_message_result
                       ~base_dir:config.Workspace.base_path
                       ~keeper_name:meta.name
                       ~content
                       ~surface
                       ?conversation_id
                       ?posted_message_id
                       ?turn_ref
                       ?blocks:stored_blocks
                       ())
                 with
                 | Error detail ->
                   fail_after_effect Keeper_surface_post.slack_label detail
                 | Ok () -> succeed Keeper_surface_post.slack_label ?message_id ()))))
;;

let replay_connector_post_with_outcome
      ~config
      ~(meta : keeper_meta)
      ~release_post
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      replay
  =
  replay_connector_post_with_senders
    ~config
    ~meta
    ~release_post
    ?turn_ref
    ?continuation_channel
    ?gate_context
    ?gate_grant
    replay
;;

module For_testing = struct
  let replay_connector_post_with_senders
        ~config
        ~meta
        ?(release_post = fun _ ~draft:_ -> Ok ())
        ?turn_ref
        ?continuation_channel
        ?gate_grant
        ?discord_document_send
        ?discord_send
        ?slack_send
        ?(slack_question_edit = fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ ->
            Error Slack_rest_client.Delivery_withdrawn)
        ?slack_files_send
        replay
    =
    replay_connector_post_with_senders
      ~config
      ~meta
      ~release_post
      ?turn_ref
      ?continuation_channel
      ?gate_grant
      ?discord_document_send
      ?discord_send
      ?slack_send
      ~slack_question_edit
      ?slack_files_send
      replay
  ;;
end
