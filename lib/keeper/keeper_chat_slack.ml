let stream_recipient ~direct_messages_team_id ~team_id ~user_id =
  match direct_messages_team_id, team_id with
  | Some _, (Some _ | None) -> Some Slack_chat_stream.Direct_message
  | None, Some team_id when not (String.equal user_id "") ->
    Some (Slack_chat_stream.Channel_member { user_id; team_id })
  | None, (Some _ | None) -> None

let initial_session_title_of_turn ~direct_messages_team_id ~thread_ts
    ~external_message_id ~prompt =
  match direct_messages_team_id, thread_ts, external_message_id with
  | Some _, Some t_ts, Some msg_ts when String.equal t_ts msg_ts ->
    Slack_chat_stream.session_title_of_prompt (Keeper_chat_slack_text.redact prompt)
  | (Some _ | None), (Some _ | None), (Some _ | None) -> None

let adapter_loop ~authorize ~clock ~token ~channel ?thread_ts ?recipient
    ?initial_session_title ?approval_registration ?(interactive_tool_approval = fun () -> false)
    ?approval_ingress ~keeper_name
    ~mentionable ?(extra_mentionable = fun () -> []) ~events ?base_path
    ?base_url ~release_reply ?on_upload ?on_visible_reply ?on_send_result () =
  let current_mentionable () =
    Keeper_chat_slack_post.merge_mentionable mentionable (extra_mentionable ())
  in
  (* Saving the app's settings again verifies it again, also while an answer
     is being written. What the reader is owed waits for that, as the turn's
     start did: refused, the answer would stay half written. A call that may
     not wait is refused, and a later one carries what it held. *)
  let once_verified permitted () =
    match Slack_apps.await_delivery_token ~clock ~keeper_name with
    | Ok live when String.equal live token -> permitted ()
    | Ok _ | Error _ -> false
  in
  let upload_files =
    match base_path with
    | None -> None
    | Some _ ->
      Some (fun ~on_sharing files ->
        Slack_rest_client.upload_files ~on_sharing ~authorize:(once_verified authorize) ~clock
          ~timeout_sec:(Env_config_slack.upload_timeout_sec ()) ~token
          ~channel_id:channel ?thread_ts ~files ())
  in
  let set_activity_status =
    match thread_ts with
    | Some thread_ts ->
        Some
          (Keeper_chat_slack_post.make_initial_title_status_sender ?initial_session_title
             ~send:(fun ?title ~status () ->
               Keeper_chat_slack_post.set_session_status ~authorize ~clock ~token ~channel ~thread_ts ?title ~status ())
             ())
    | None ->
        Log.Keeper.debug
          "keeper_chat_slack: agent session status unavailable without thread_ts";
        None
  in
  let stream_transport =
    match thread_ts, recipient with
    | Some thread_ts, Some recipient ->
      Some (fun ~on_post ~on_stop_post ->
        (* Empty stops and deletes only retire this turn's own streams.
           Even cleanup requires the original verified installation. *)
        let installation () =
          match Slack_apps.open_keeper_bot ~keeper_name with
          | Some (bot, live) when String.equal token live -> Some (bot.bot_app_id, bot.team_id)
          | Some _ | None -> None
        in
        let original = installation () in
        let same_app () = Option.is_some original && installation () = original in
        { Keeper_chat_slack_stream.start_stream =
            (fun ~chunks ->
              let task_display_mode = Keeper_chat_slack_stream.task_display_mode_of_chunks chunks in
              Slack_chat_stream.start ~on_post ~authorize:(once_verified authorize) ~clock
                ~wait:Slack_chat_stream.Wait_once ~token
                ~channel_id:channel ~thread_ts ~recipient ?task_display_mode ~chunks ())
        ; append_stream =
            (fun ~ts ~chunks ->
              Slack_chat_stream.append ~authorize ~clock ~wait:Slack_chat_stream.Return_at_once
                ~token ~channel_id:channel ~ts ~chunks ())
        ; stop_stream =
            (fun ~wait ~ts ~chunks ~blocks ~session_status ->
              let permitted =
                match chunks, blocks with
                | [], [] -> same_app
                | _ :: _, _ | [], _ :: _ -> authorize
              in
              let authorize =
                match (wait : Slack_chat_stream.rate_limit_wait) with
                | Wait_once -> once_verified permitted
                | Return_at_once -> permitted
              in
              Slack_chat_stream.stop ~on_post:on_stop_post ~authorize ~clock ~wait ~token ~channel_id:channel ~ts
                ~chunks ~blocks:(Keeper_chat_slack_blocks.limit_blocks_for_slack blocks) ~session_status ())
        ; delete_stream =
            (fun ~ts ->
              Keeper_chat_slack_post.delete_message ~authorize:(once_verified same_app) ~clock ~token ~channel ~message_id:ts ())
        })
    | None, _ | Some _, None ->
      (* Slack streams only as a reply in a thread, and a channel stream
         names its recipient; without them the reply is a plain message. *)
      Log.Keeper.debug
        "keeper_chat_slack: no stream without a thread_ts and a recipient";
      None
  in
  let post_approval ~pending =
    match approval_registration, approval_ingress with
    | None, _ | Some _, None -> None
    | Some _, Some _ ->
      Option.map (fun authorize ~wait ~content ~blocks ->
        Keeper_chat_slack_post.post_message_with_blocks_ts ~authorize ~wait ~clock ?thread_ts ~token ~channel ~content ~blocks ())
        (Keeper_chat_slack_approval.approval_poster ~keeper_name ~clock ~token ~pending ~permitted:interactive_tool_approval)
  in
  let update_approval ~ts ~content ~blocks =
    match approval_ingress with
    | None -> Error Keeper_chat_slack_post.Delivery_withdrawn
    | Some ingress ->
      Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~keeper_name ~clock ~token ~opaque_id:ts
        ~authorize:interactive_tool_approval
        ~edit:(fun ~authorize ->
          Keeper_chat_slack_post.edit_message_with_blocks ~authorize ~clock ~token ~channel ~ts ~content ~blocks ())
      |> Result.map_error (fun reason -> Keeper_chat_slack_post.Other (Connector_ingress_lane.submit_error_to_string reason))
  in
  let run session_turn =
    (* A reload can put the app back into verification after token lookup.
       A later hello can authorize replies, but close cannot retire a turn
       that missed registration. Keep both session writers off for it. *)
    let set_activity_status, stream_transport =
      match session_turn with
      | Some _ -> set_activity_status, stream_transport
      | None -> None, None
    in
    Keeper_chat_slack_turn.run ?stream_transport
      ~send_plain:(fun ~on_post ~content ->
        Keeper_chat_slack_post.send_message ~on_post ~authorize:(once_verified authorize) ~clock ?thread_ts ~token ~channel
          ~content ())
      ~send_blocks:(fun ~on_post ~content ~blocks ->
        (* Only a generated Markdown block can contain authored mentions.
           A detached figure's notification text comes from data cells. *)
        let prose =
          List.exists (fun block -> Json_util.assoc_string_opt "type" block = Some "markdown") blocks
        in
        let prose = prose && Option.is_none release_reply in
        let mentionable = if prose then current_mentionable () else [] in
        Keeper_chat_slack_post.send_message_with_blocks ~on_post ~authorize:(once_verified authorize) ~clock ?thread_ts
          ~allow_subteam:prose ~mentionable ~token ~channel ~content
          ~blocks () |> Result.map ignore)
      ~approval_pending:(Keeper_chat_slack_approval.approval_pending (Keeper_tool_approval_registry.shared ()) ~base_path ~keeper_name)
      ~post_approval ~update_approval
      ~approval_context:{ Keeper_chat_slack_approval.channel_id = channel; thread_ts; registration = approval_registration }
      ~keeper_name ~mentionable ~extra_mentionable ~events ?set_activity_status
      ?session_turn
      ?base_path ?upload_files ?base_url ?release_reply ?on_upload ?on_visible_reply ?on_send_result ()
  in
  match release_reply with
  | Some _ -> run None
  | None -> Slack_session_turn.with_turn ~keeper_name ~token ~channel_id:channel ~thread_ts run

module For_testing = struct
  let approval_poster = Keeper_chat_slack_approval.approval_poster

  type nonrec stream_transport = Keeper_chat_slack_stream.stream_transport =
    { start_stream :
        chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
    ; append_stream :
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        (unit, Slack_chat_stream.error) result
    ; stop_stream :
        wait:Slack_chat_stream.rate_limit_wait ->
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        blocks:Yojson.Safe.t list ->
        session_status:Keeper_chat_slack_post.session_status ->
        (unit, Slack_chat_stream.error) result
    ; delete_stream : ts:string -> (unit, Keeper_chat_slack_post.error) result
    }

  let escape_mrkdwn_text = Keeper_chat_slack_text.escape_mrkdwn_text
  let limit_blocks_for_slack = Keeper_chat_slack_blocks.limit_blocks_for_slack
  let link_block_json = Keeper_chat_slack_blocks.link_block_json
  let content_blocks_of_text ?(allow_subteam = true) ?(mentionable = []) text =
    Keeper_chat_slack_blocks.content_blocks_of_text ~allow_subteam ~mentionable text
  let message_blocks_of_text = Keeper_chat_slack_blocks.message_blocks_of_text
  let final_message_blocks =
    Keeper_chat_slack_blocks.final_message_blocks ~base_url:None ~expand_images:true ~allow_subteam:true ~mentionable:[]
  let build_session_status_body = Keeper_chat_slack_post.build_session_status_body
  let task_display_mode_of_chunks = Keeper_chat_slack_stream.task_display_mode_of_chunks
  let make_initial_title_status_sender = Keeper_chat_slack_post.make_initial_title_status_sender
  let build_message_body ?allow_subteam ?mentionable ~channel ~content ~blocks ?thread_ts () =
    Keeper_chat_slack_post.build_message_body ?allow_subteam ?mentionable ~channel ~content ~blocks ?thread_ts ()

  let adapter_loop ~keeper_name ?(mentionable = []) ?extra_mentionable ~events
      ?stream_transport ?(begin_post = fun signal -> signal Slack_rest_client.In_flight) ~send_plain
      ~send_blocks ?post_approval ?update_approval ?approval_registry
      ?approval_channel_id ?approval_registration
      ?set_activity_status ?session_turn ?now ?base_path ?upload_files ?file_snapshot
      ?base_url ?release_reply ?on_upload ?on_visible_reply ?on_send_result () =
    let approval_context =
      Option.map
        (fun channel_id -> { channel_id; Keeper_chat_slack_approval.thread_ts = None; Keeper_chat_slack_approval.registration = approval_registration })
        approval_channel_id
    in
    let stream_transport = Option.map (fun transport ~on_post ~on_stop_post ->
        let start_stream ~chunks =
          begin_post on_post;
          transport.start_stream ~chunks
        and stop_stream ~wait ~ts ~chunks ~blocks ~session_status =
          begin_post on_stop_post;
          transport.stop_stream ~wait ~ts ~chunks ~blocks ~session_status
        in
        { transport with Keeper_chat_slack_stream.start_stream; stop_stream }) stream_transport in
    let send_plain ~on_post ~content = begin_post on_post; send_plain ~content in
    let send_blocks ~on_post ~content ~blocks = begin_post on_post; send_blocks ~content ~blocks in
    let pending =
      match approval_registry with
      | None -> (fun ~tool_call_id:_ ~approval_id:_ -> true)
      | Some registry -> Keeper_chat_slack_approval.approval_pending registry ~base_path ~keeper_name
    in
    let prepare_media = Option.map
        (fun snapshot ~base_path:_ ~keeper_name:_ -> Keeper_chat_reply_media.For_testing.prepare_with_snapshot ~snapshot)
        file_snapshot
    in
    Keeper_chat_slack_turn.run ?prepare_media ~keeper_name ~mentionable ?extra_mentionable
      ~events ?stream_transport ~approval_pending:pending
      ~send_plain ~send_blocks
      ~post_approval:(fun ~pending -> if pending () then post_approval else None)
      ?update_approval ?approval_context ?set_activity_status ?session_turn ?now ?base_path
      ?upload_files ?base_url ?release_reply ?on_upload ?on_visible_reply ?on_send_result ()
end
