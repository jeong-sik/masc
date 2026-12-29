open Keeper_meta_contract
open Keeper_connector_post_replay

(* Only a host question post supplies the recorded [ask]. A Keeper cannot
   supply [ask_id] or inject its own controls through tool arguments. *)
let with_surface_post
      ~reject
      ~resolved
      ~config
      ~(meta : keeper_meta)
      ?turn_ref
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?ask
      ~args
      ()
  =
  let fail ~class_ ~effect_disposition payload =
    reject (Keeper_tool_execution.failure ~class_ ~effect_disposition payload)
  in
  let surface = String.trim (Safe_ops.json_string ~default:"" "surface" args) in
  let content = Safe_ops.json_string ~default:"" "content" args in
  let continuation_channel =
    Option.map Keeper_surface_channel.normalize_discord_continuation_channel continuation_channel
  in
  let redaction =
    Keeper_secret_redaction.snapshot
      ~base_path:config.Workspace.base_path
      ~keeper_name:meta.name
  in
  let ask_id = Option.map (fun (a : Keeper_ask.ask) -> a.ask_id) ask in
  (* The secrets of a question were masked before it was recorded. The cleaner
     of a post would also hide what stands behind the name of a header. *)
  let safe_content =
    match ask with
    | Some (_ : Keeper_ask.ask) -> content
    | None -> Keeper_secret_redaction.redact_text redaction content
  in
  let channel_id =
    match String.trim (Safe_ops.json_string ~default:"" "channel_id" args) with
    | "" -> None
    | id -> Some id
  in
  let supplied field =
    match args with
    | `Assoc fields -> List.mem_assoc field fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  if supplied Keeper_post_uploads.field then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json (Keeper_post_uploads.field ^ " is assigned by MASC"))
  else if supplied Keeper_connector_post_replay.ask_id_field then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json
         (Printf.sprintf
            "%s is not an argument: only masc's own question post carries it."
            Keeper_connector_post_replay.ask_id_field))
  else if surface = "" then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json
         "surface is required. Good: surface='dashboard'.")
  else if String.trim content = "" then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json "content is required and must be non-empty.")
  else if Keeper_continuation_channel.kind_of_channel_word surface
          = Keeper_continuation_channel.Kind_discord
          && not (String.is_valid_utf_8 content) then
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json "Discord content must be valid UTF-8")
  else match
    Result.bind (Keeper_surface_post.user_mentions_of_args ~surface args) (fun mention_user_ids ->
      match ask with
      (* A question mentions nobody: an id in its text is text. *)
      | None
        when Keeper_continuation_channel.kind_of_channel_word surface
             = Keeper_continuation_channel.Kind_slack ->
        Keeper_surface_slack_post.mentions_of_post ~mention_user_ids safe_content
      | None | Some (_ : Keeper_ask.ask) -> Ok mention_user_ids)
  with
  | Error message ->
    fail
      ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Keeper_surface_post.error_json message)
  | Ok mention_user_ids ->
    match Keeper_surface_post.thread_ts_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok requested_thread_ts ->
    match Keeper_surface_post.blocks_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok requested_blocks ->
    let requested_blocks =
      Option.map
        (List.map (Keeper_secret_redaction.redact_json redaction))
        requested_blocks
    in
    let files_result =
      let open Result.Syntax in
      if
        Keeper_continuation_channel.kind_of_channel_word surface
        = Keeper_continuation_channel.Kind_slack
      then
        let* slack_files = Keeper_surface_post.slack_files_of_args ~surface args in
        let* slack_blocks =
          match ask with
          (* A question's blocks come from its record, once the app is known. *)
          | Some (_ : Keeper_ask.ask) -> Ok []
          | None ->
            Keeper_surface_slack_post.slack_post_blocks ~mention_user_ids
              ~content:safe_content slack_files requested_blocks
        in
        let+ targets = Keeper_surface_post.slack_mention_targets ~mention_user_ids slack_blocks in
        Keeper_surface_post.Text_only, slack_files, slack_blocks, targets
      else
        let+ discord_files = Keeper_surface_post.discord_files_of_args ~surface args in
        discord_files, Keeper_surface_post.Slack_text_only, [], mention_user_ids
    in
    match files_result with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok (discord_files, slack_files, slack_blocks, mention_user_ids) ->
    match Keeper_surface_post.reply_to_message_id_of_args ~surface args with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok reply_to_message_id ->
    (* Check permissions and document layout before approval or promotion.
       Projection never reads files not explicitly named by this post. *)
    let base_path = config.Workspace.base_path in
    match
      let open Result.Syntax in
      let* document = discord_document_of_args ~surface ~content:safe_content
        ~mention_user_ids ~files:discord_files ~question:(Option.is_some ask)
        ~redact:(Keeper_secret_redaction.redact_json redaction) args in
      let* () = Keeper_discord_post_files.held ~base_path ~keeper:meta.name discord_files in
      let* () = Keeper_surface_slack_post.slack_files_held ~base_path ~keeper:meta.name slack_files in
      let ids = match document with
        | Some _ -> []
        | None -> Keeper_post_uploads.discord_ids discord_files @ Keeper_post_uploads.slack_ids slack_files
      in
      let* approved = Keeper_post_uploads.capture ~base_path
        ~redact:(Keeper_secret_redaction.redact_text redaction) ids in
      Ok (document, approved)
    with
    | Error message ->
      fail
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json message)
    | Ok (document, approved) ->
    match
      (if (Keeper_continuation_channel.kind_of_channel_word surface = Keeper_continuation_channel.Kind_discord) then
         Channel_gate_discord_state.bound_targets_result ~keeper_name:meta.name
       else Ok { Channel_gate_discord_state.channels = []; servers = [] })
    with
    | Error detail ->
      fail
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json
           (Keeper_surface_channel.discord_binding_failure detail))
    | Ok { Channel_gate_discord_state.channels = bound_discord_channels
         ; servers = bound_discord_servers } ->
      (* Only a Keeper with a server row has a coverage question to ask. *)
      let discord_server_covers =
        match bound_discord_servers with
        | [] -> None
        | servers ->
          Some
            (fun channel_id ->
              Channel_gate_discord_state.server_covers ~servers ~channel_id)
      in
      let slack_reach = Channel_gate_slack_state.of_keeper ~keeper_name:meta.name in
      (* A Discord channel reference may arrive as the bound channel's name
          instead of its id. Resolve it here, before target resolution and
          before the gate input is built, so the approved effect and its
          replay both pin the resolved id. Names come from the
          connector_names projection; a keeper's bound channel is in it once
          its first inbound event has arrived. A Keeper posts to Slack
          through its own app by channel id only (RFC
          a-keeper-has-its-own-slack-app §3.6), so a Slack name is not
          resolved. *)
       let channel_id =
         match channel_id with
         | Some requested
           when (match Keeper_continuation_channel.kind_of_channel_word surface with
                 | Keeper_continuation_channel.Kind_discord -> true
                 | Keeper_continuation_channel.Kind_slack
                 | Keeper_continuation_channel.Kind_dashboard
                 | Keeper_continuation_channel.Kind_telegram
                 | Keeper_continuation_channel.Kind_imessage
                 | Keeper_continuation_channel.Kind_keeper
                 | Keeper_continuation_channel.Kind_gate_label _
                 | Keeper_continuation_channel.Kind_blank -> false) ->
           let names =
             Keeper_connector_names.entries
               ~base_dir:config.Workspace.base_path
               ~connector:surface
               ~scope:Keeper_connector_names.Channel
           in
           (* A named channel of a bound server resolves too. *)
           let bound =
             match discord_server_covers with
             | None -> bound_discord_channels
             | Some covers ->
               bound_discord_channels
               @ List.filter_map
                   (fun (id, _name) ->
                      if List.mem id bound_discord_channels || not (covers id)
                      then None
                      else Some id)
                   names
           in
           (match
              Keeper_surface_post.resolve_bound_channel_reference
                ~names ~bound requested
            with
           | Some id -> Some id
           | None -> Some requested)
         | other -> other
       in
       let native_reply =
         match surface, continuation_channel with
         | "telegram", Some (Keeper_continuation_channel.Telegram _ as channel) ->
           Result.map Option.some (Keeper_native_origin_reply.of_continuation channel)
         | "imessage", Some (Keeper_continuation_channel.Imessage {chat_guid;_} as channel) ->
           Result.bind (Channel_gate_imessage_state.reply_target ~chat_guid) (fun destination ->
             Result.map Option.some (Keeper_native_origin_reply.of_continuation
               ~imessage_destination:destination channel))
         | _, Some (Keeper_continuation_channel.Dashboard _
             | Keeper_continuation_channel.Discord _ | Keeper_continuation_channel.Slack _
             | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
             | Keeper_continuation_channel.Gate _
             | Keeper_continuation_channel.Keeper _ | Keeper_continuation_channel.Unrouted _)
         | _, None -> Ok None in
       match native_reply with
       | Error detail -> fail ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
       | Ok native_reply ->
       let binding = match native_reply with None -> Ok () | Some route ->
         Keeper_native_origin_reply.check_binding ~keeper_name:meta.name route in
       match binding with
       | Error detail -> fail ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect (Keeper_surface_post.error_json detail)
       | Ok () ->
       match
         Keeper_surface_post.resolve_target ~surface ~channel_id ?native_reply
           ?continuation_channel
           ?requested_thread_ts
           ~discord_thread_parent:(fun channel_id ->
             Channel_gate_discord_state.parent_channel_of_thread ~channel_id)
           ?discord_server_covers
           ~slack_reach
           ~bound_discord_channels ()
       with
      (* One string covers a surface this tool does not post to and two
         bound channels with no channel_id (the caller's to correct) as well
         as a surface with no binding (state). Workflow_rejection until
         resolve_target returns a typed reason. *)
      | Error message ->
        fail
          ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok target ->
        let taken =
          match target with
          | Keeper_surface_post.To_slack
              { channel_id = (_ : string)
              ; thread_ts = (_ : string option)
              ; blocks = (_ : Keeper_surface_post.rich_block list option)
              } -> Keeper_surface_answer_cable.channel_takes_text ~meta ~continuation_channel target
          | Keeper_surface_post.To_native (_ : Keeper_native_origin_reply.t)
          | Keeper_surface_post.To_dashboard
          | Keeper_surface_post.To_discord { channel_id = (_ : string) } -> Ok ()
        in
        match taken with
        | Error refusal -> reject refusal
        | Ok () ->
        let target = Keeper_surface_post.set_blocks target requested_blocks in
        (* Reading a roster can contact the connector. Only dispatch
           may continue past the resolved, validated destination. *)
        resolved target (fun ~release_post ->
        let succeed target payload =
          Keeper_tool_execution.success payload
          |> Keeper_tool_execution.with_surface_post_receipt target
        in
        let fail ~class_ ~effect_disposition payload =
          Keeper_tool_execution.failure ~class_ ~effect_disposition payload
        in
        let messages =
          Keeper_chat_store.load
            ~base_dir:config.Workspace.base_path
            ~keeper_name:meta.name
        in
        let additional_user_ids, slack_channel_members =
          match target with
          | Keeper_surface_post.To_slack { channel_id; _ } ->
            (* Members are read with the Keeper's own app's token, the one
               the post goes out with. All pages share one Slack call's time
               limit, so a large channel adds at most that much to the post;
               a read that runs out rejects the ids it has not found. *)
            let members_among wanted =
              match Slack_apps.bot_token_for ~keeper_name:meta.name with
              | Error token_error ->
                Error (Slack_rest_client.Other (Slack_app.token_error_to_string token_error))
              | Ok token ->
                let authorize =
                  Keeper_surface_channel.authorize_slack_tool ~check:(Keeper_surface_slack_post.slack_post_check ask_id)
                    ~keeper:meta.name ~token ~continuation_channel
                in
                let clock = Eio_context.get_clock_opt () in
                let deadline =
                  Option.map
                    (fun clock ->
                       clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
                    clock
                in
                Keeper_slack_channel_members.among wanted ~fetch_page:(fun ~cursor ->
                  let time_left =
                    Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
                  in
                  match time_left with
                  | Some left when left <= 0. ->
                    Error (Slack_rest_client.Other "the members read time ran out")
                  | Some _ | None ->
                    Slack_rest_client.conversations_members ~authorize ?clock ?timeout_sec:time_left
                      ~token ~channel_id ~cursor ())
            in
            ( Keeper_external_attention.slack_attention_user_ids ~channel_id
                (Keeper_external_attention.load_recent_events
                   ~base_path:config.Workspace.base_path ~keeper_name:meta.name)
              @ Keeper_surface_post.observed_slack_channel_users
                  ~keeper_name:meta.name ~channel_id
            , Some members_among )
          | Keeper_surface_post.To_native _
          | Keeper_surface_post.To_dashboard
          | Keeper_surface_post.To_discord _ ->
            [], None
        in
        (match
           Keeper_surface_post.validate_user_mentions_against_roster
             ~additional_user_ids ?slack_channel_members ~target ~messages
             mention_user_ids
         with
         | Error (Keeper_surface_post.Outside_roster message) ->
           fail
             ~class_:Tool_result.Workflow_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json message)
         | Error (Member_lookup_failed Slack_rest_client.Delivery_withdrawn) ->
           fail
             ~class_:Tool_result.Policy_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json "This turn cannot verify Slack channel members. Nothing was sent.")
         | Error (Member_lookup_failed ((Network _ | Http_status _ | Slack_api _ | Other _) as error)) ->
           let reason = Format.asprintf "%a" Slack_rest_client.pp_error error in
           Log.Keeper.warn ~keeper_name:meta.name "keeper_surface_post: members not read: %s" reason;
           fail
             ~class_:Tool_result.Runtime_failure
             ~effect_disposition:Tool_result.Proven_pre_effect
             (Keeper_surface_post.error_json ("The Slack channel's members could not be read: " ^ reason))
         | Ok () ->
         match target with
         | Keeper_surface_post.To_native route ->
           let input = `Assoc [
             "connector", `String (Keeper_native_origin_reply.connector route);
             "channel_id", `String (Keeper_native_origin_reply.channel_id route);
             "content", `String safe_content; "mention_user_ids", `List [];
             "native_route", Keeper_native_origin_reply.to_yojson route] in
           Keeper_surface_post_send.replay_connector_post_with_outcome ~config ~meta ~release_post ?turn_ref
             ?continuation_channel ?gate_context ?gate_grant
             (Replay_native_post {input;route;content=safe_content})
           |> Keeper_tool_execution.with_surface_post_receipt target
         | Keeper_surface_post.To_dashboard ->
        (match
           Keeper_chat_store.append_assistant_message_result
             ~base_dir:config.Workspace.base_path
             ~keeper_name:meta.name
             ~content:safe_content
             ~surface:(Surface_ref.Dashboard { session_id = None })
             ?turn_ref
             ()
         with
         | Error detail ->
           fail
             ~class_:Tool_result.Runtime_failure
             ~effect_disposition:Tool_result.Effect_outcome_unknown
             (Keeper_surface_post.error_json detail)
         | Ok _ ->
           succeed
             Keeper_surface_post.To_dashboard
             (Keeper_surface_post.ok_json ~surface ()))
         | Keeper_surface_post.To_discord { channel_id } ->
      (match
        let open Result.Syntax in
        let* () = match document with
          | Some doc ->
            Keeper_discord_post_files.validate_document ~base_path ~channel_id
              ?reply_to_message_id ~files:discord_files doc
          | None ->
            Keeper_discord_post_files.validate_uploads ~approved ~base_path ~content:safe_content
              ?reply_to_message_id ~mention_user_ids discord_files
        in
        Keeper_discord_post_files.promoted ~base_path ~keeper:meta.name discord_files
      with
      | Error message ->
        fail
          ~class_:Tool_result.Policy_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          (Keeper_surface_post.error_json message)
      | Ok () ->
      let replay =
        match ask with
        | Some ask ->
          let ask_id = ask.Keeper_ask.ask_id in
          let question = Keeper_ask_discord_message.interactive ask in
          let content = match question with None -> safe_content | Some q -> Discord_question.body q in
          Replay_discord_ask_post
            { input =
                Keeper_connector_post_replay.discord_ask_post_gate_input ~ask_id
                  ~channel_id ~content ?reply_to_message_id ?question ()
            ; ask_id
            ; channel_id
            ; content
            ; reply_to_message_id
            }
        | None ->
          Replay_discord_post
            { input =
                connector_post_gate_input
                  ~connector:surface
                  ~channel_id
                  ~content:safe_content
                  ~mention_user_ids
                  ?reply_to_message_id
                  ~discord_files
                  ~approved
                  ?document
                  ()
            ; channel_id
            ; content = safe_content
            ; mention_user_ids
            ; document
            ; files = discord_files
            ; approved
            ; reply_to_message_id
            }
      in
      Keeper_surface_post_send.replay_connector_post_with_outcome
        ~config
        ~meta
        ~release_post
        ?turn_ref
        ?continuation_channel
        ?gate_context
        ?gate_grant
        replay
      |> Keeper_tool_execution.with_surface_post_receipt target)
         | Keeper_surface_post.To_slack { channel_id; thread_ts; blocks = _ } ->
      (match
         let open Result.Syntax in
         let* () =
           Keeper_surface_slack_post.slack_files_promoted
             ~base_path:config.Workspace.base_path
             ~keeper:meta.name
             slack_files
         in
         match ask, slack_reach with
         | Some ask, Channel_gate_slack_state.Through_own_app { team_id } ->
           Keeper_surface_question.slack_question ~app_team_id:team_id ~channel_id ~thread_ts ask
         | Some _, Unreachable reason -> Error (Slack_app.unreachable_to_string reason)
         | None, _ ->
           Ok (safe_content, slack_blocks)
       with
       | Error message ->
         fail
           ~class_:Tool_result.Policy_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect
           (Keeper_surface_post.error_json message)
       | Ok (safe_content, slack_blocks) ->
         let input =
           connector_post_gate_input
             ~connector:surface
             ~channel_id
             ~content:safe_content
             ~mention_user_ids
             ?thread_ts
             ?ask_id
             ~blocks:slack_blocks
             ~slack_files
             ~approved
             ()
         in
         Keeper_surface_post_send.replay_connector_post_with_outcome
           ~config
           ~meta
           ~release_post
           ?turn_ref
           ?continuation_channel
           ?gate_context
           ?gate_grant
           (Replay_slack_post
              { input
              ; ask_id
              ; channel_id
              ; thread_ts
              ; content = safe_content
              ; blocks = slack_blocks
              ; mention_user_ids
              ; files = slack_files
              ; approved
              })
         |> Keeper_tool_execution.with_surface_post_receipt target)))
;;

let surface_post_with_outcome ~config ~meta ~release_post ?turn_ref ?continuation_channel
      ?gate_context ?gate_grant ?ask ~args () =
  with_surface_post ~reject:Fun.id ~resolved:(fun _ send -> send ~release_post)
    ~config ~meta ?turn_ref ?continuation_channel ?gate_context ?gate_grant ?ask ~args ()
;;
