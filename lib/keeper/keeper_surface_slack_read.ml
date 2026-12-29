open Keeper_meta_contract

(* [keeper_surface_read] with mode "thread": one Slack thread, read from Slack
   when the Keeper asks (RFC a-keeper-reads-a-slack-thread-from-slack). The
   channel is chosen as for a reaction: the Keeper names any channel or DM id
   its own app belongs to and Slack enforces membership. Slack's own error
   text reaches the Keeper unchanged, and no Slack error code decides anything
   here. *)
let slack_read_error ~what (error : Slack_rest_client.error) =
  Keeper_surface_call.discord_tool_error
    ~code:(Keeper_slack_thread_read.error_code_of_rest_error error)
    (Format.asprintf "Slack %s read failed: %a" what Slack_rest_client.pp_error error)
;;

(* The REST callback only reports a boolean. The read guard distinguishes
   an expired verification from withdrawal when it returns to the Keeper. *)
let pp_slack_read_diagnostic fmt (error : Slack_rest_client.error) =
  match error with
  | Delivery_withdrawn -> Format.pp_print_string fmt "Slack read access could not be confirmed"
  | Network _ | Http_status _ | Slack_api _ | Other _ -> Slack_rest_client.pp_error fmt error
;;

(* Check the originating turn and token at every request and after
   rendering the page, which can wait on additional user lookups. *)
let with_slack_read ~keeper ~continuation_channel ~what read =
  match continuation_channel with
  | Some (Keeper_continuation_channel.Slack _ as route) ->
    (match Slack_sender_access.with_verified_read ~keeper ~clock:(Eio_context.get_clock_opt ())
             route read with
     | Ok result -> result
     | Error Read_withdrawn -> slack_read_error ~what Slack_rest_client.Delivery_withdrawn
     | Error Read_verification_timed_out ->
       Keeper_surface_call.discord_tool_error ~code:Tool_args.Timeout
         "Slack app verification did not finish before the read deadline."
     | Error Read_unavailable ->
       Keeper_surface_call.discord_tool_error ~code:Tool_args.External_service_unavailable
         "Slack access could not be verified. Try again when the app and accounts are available.")
  | None
  | Some (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
    match Slack_apps.bot_token_for ~keeper_name:keeper with
    | Error (Slack_app.App_unreachable reason) ->
      Keeper_surface_channel.channel_selection_failure (Keeper_surface_channel.No_channel_binding (Slack_app.unreachable_to_string reason))
    | Error ((Slack_app.Slack_disabled | Slack_config_invalid _) as token_error) ->
      Keeper_surface_call.discord_tool_error
        ~code:Tool_args.Auth_required
        ("no Slack bot token: " ^ Slack_app.token_error_to_string token_error)
    | Ok token ->
      let authorize = Keeper_surface_channel.authorize_slack_tool ~keeper ~token ~continuation_channel in
      let withdrawn () = slack_read_error ~what Slack_rest_client.Delivery_withdrawn in
      if not (authorize ()) then withdrawn ()
      else
        let result = read ~token ~authorize in
        if authorize () then result else withdrawn ()
;;

let names_slack = function
  | Some word ->
    Keeper_continuation_channel.kind_of_channel_word word
    = Keeper_continuation_channel.Kind_slack
  | None -> false
;;

(* Who wrote a thread message that names no workspace, or reacted to one,
   from [users.info]. All lookups of one read share one Slack call's time limit,
   so a thread of many writers adds at most that much to the read; a writer
   asked after it runs out, or whose lookup fails, keeps no workspace and no
   link can find them. [unfilled] lists those writers with the reason. *)
let slack_writer_lookup ~base_dir ~token ~authorize =
  let clock = Eio_context.get_clock_opt () in
  let deadline =
    Option.map
      (fun clock -> clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec)
      clock
  in
  let missed = ref [] in
  let reported_miss : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let info_cache : (string, (Slack_rest_client.user_info_ok, string) result) Hashtbl.t =
    Hashtbl.create 8
  in
  let miss user_id reason =
    if not (Hashtbl.mem reported_miss user_id) then (
      Hashtbl.replace reported_miss user_id ();
      missed := (user_id, reason) :: !missed);
    Slack_user_kind.Unknown
  in
  let lookup_user_info ~user_id =
    match Hashtbl.find_opt info_cache user_id with
    | Some cached -> cached
    | None ->
      let time_left =
        Option.map (fun (clock, deadline) -> deadline -. Eio.Time.now clock) deadline
      in
      (match time_left with
       | Some left when left <= 0. -> Error "the lookup time ran out"
       | Some _ | None ->
         let reply =
           Slack_rest_client.users_info ~authorize ?clock ?timeout_sec:time_left ~token ~user_id ()
         in
         (match Slack_user_directory.checked_profile ~user_id reply with
          | Error error ->
            let reason =
              match error with
              | Slack_user_directory.Different_user -> "users.info returned a different user"
              | Slack_user_directory.Lookup_failed error ->
                "users.info: " ^ Format.asprintf "%a" pp_slack_read_diagnostic error
            in
            Hashtbl.replace info_cache user_id (Error reason);
            Error reason
          | Ok info ->
            Hashtbl.replace info_cache user_id (Ok info);
            Ok info))
  in
  let kind_of ~user_id =
    match lookup_user_info ~user_id with
    | Error reason -> miss user_id reason
    | Ok info ->
      (match Slack_user_kind.of_user_info info with
       | (Slack_user_kind.Person _ | Slack_user_kind.Bot) as kind -> kind
       | Slack_user_kind.Unknown ->
         miss user_id "users.info left out is_bot or team_id")
  in
  let user_name_of ~team_id ~user_id =
    let user_id = String.trim user_id in
    if not (Keeper_surface_post.valid_slack_user_id user_id) then None
    else
      let profile = Result.to_option (lookup_user_info ~user_id) in
      let display = Slack_user_directory.display_of_profile ~team_id ~user_id profile in
      Keeper_connector_names.slack_person_name ~base_dir ~team_id:display.workspace ~user_id display.label
  in
  kind_of, user_name_of, fun () -> List.rev !missed
;;

let file_writers ~base_dir ~token ~authorize message =
  let kind_of, _, _ = slack_writer_lookup ~base_dir ~token ~authorize in
  (Keeper_slack_thread_read.message_writer ~kind_of message,
   Keeper_slack_thread_read.file_writer ~kind_of)
;;

(* One page of Slack messages for a Keeper: the channel chosen as for a
   reaction, the bot token of the Keeper's own app, the writers' workspaces
   filled in,
   each writer's standing to the turn's [principal], and [fields] of the page.
   [what] names the read in the log and in the error; [scope] adds what the
   log line needs beyond the channel. *)
let slack_page_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal
    ~what ~scope ~requested_channel ~limit ~fetch ~fields =
  with_slack_read ~keeper:meta.name ~continuation_channel ~what @@ fun ~token ~authorize ->
  match Keeper_surface_channel.slack_reaction_channel ~meta requested_channel with
  | Error selection_error -> Keeper_surface_channel.channel_selection_failure selection_error
  | Ok channel_id ->
    (* The page is read with the Keeper's own app's token, so mentions read
       by that app's channel names. *)
       let limit =
         Keeper_surface_read.normalize_limit
           (Option.value limit ~default:Keeper_surface_read.default_limit)
       in
       (match fetch ~authorize ~token ~channel_id ~limit with
        | Error error ->
          Log.Keeper.warn
            ~keeper_name:meta.name
            "slack_%s_read failed channel=%s%s: %s"
            what
            channel_id
            scope
            (Format.asprintf "%a" pp_slack_read_diagnostic error);
          slack_read_error ~what error
        | Ok page ->
          Keeper_surface_post.record_observed_slack_channel_users
            ~keeper_name:meta.name ~channel_id
            (Keeper_slack_thread_read.observed_user_ids page);
          let kind_of, user_name_of, unfilled =
            slack_writer_lookup ~base_dir ~token ~authorize
          in
          let page = Keeper_slack_thread_read.with_writer_teams ~kind_of page in
          let read_writers = Keeper_slack_thread_read.page_writers ~kind_of page in
          (match unfilled () with
           | [] -> ()
           | (user_id, reason) :: _ as missed ->
             Log.Keeper.warn
               ~keeper_name:meta.name
               "slack_%s_read channel=%s: %d writer(s) without a workspace, \
                first user=%s: %s"
               what
               channel_id
               (List.length missed)
               user_id
               reason);
          Log.Keeper.info
            ~keeper_name:meta.name
            "slack_%s_read channel=%s%s count=%d"
            what
            channel_id
            scope
            (List.length page.Slack_rest_client.messages);
          let facts =
            Outside_text_writer.read_facts
              (Runtime_account_access.keeper_access_environment ())
              ~keeper:meta.name
          in
          let writer message =
            Outside_text_writer.writer_label
              (Outside_text_writer.writer
                 facts
                 principal
                 (Keeper_slack_thread_read.message_writer ~kind_of message))
          in
          Keeper_tool_execution.success
            (Yojson.Safe.to_string
               (Tool_args.ok_assoc
                  (fields
                     ~channel_id
                     ~writer
                     ~user_name:user_name_of
                     ~usergroup:(fun ~usergroup_id ->
                       Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id)
                     ~channel:(fun ~channel_id ->
                       Keeper_slack_channel_names.recall ~keeper_name:meta.name ~channel_id)
                     page)))
          |> Keeper_tool_execution.with_read_writers read_writers)
;;

(* What a Slack read of a thread or a channel takes besides its own field:
   the channel, the page size and the cursor of the page before. *)
let slack_read_args ~mode args =
  match
    ( Keeper_surface_call.strict_string_opt "surface" args
    , Keeper_surface_call.strict_string_opt "channel_id" args
    , Keeper_surface_call.strict_int_opt "limit" args
    , Keeper_surface_call.strict_string_opt "cursor" args )
  with
  | Error message, _, _, _
  | _, Error message, _, _
  | _, _, Error message, _
  | _, _, _, Error message -> Error message
  | Ok surface, Ok channel_id, Ok limit, Ok cursor ->
    if not (names_slack surface)
    then Error (Printf.sprintf "mode='%s' reads Slack and requires surface='slack'" mode)
    else if cursor = Some ""
    then Error "cursor must not be empty; leave it out to read the first page"
    else Ok (channel_id, limit, cursor)
;;

let handle_slack_thread_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
  match slack_read_args ~mode:"thread" args, Keeper_surface_call.strict_string_opt "thread_ts" args with
  | Error message, _ | _, Error message ->
    Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (requested_channel, limit, cursor), Ok thread_ts ->
    (match Option.map Slack_ts.of_string thread_ts with
     | None ->
       Keeper_surface_call.discord_tool_error
         ~code:Tool_args.Validation_error
         "thread_ts is required for mode='thread'"
     | Some (Error message) ->
       Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error ("thread_ts: " ^ message)
     | Some (Ok thread_ts) ->
       let thread_ts_raw = Slack_ts.to_string thread_ts in
       slack_page_read
         ~base_dir
         ~meta
         ~continuation_channel
         ~principal
         ~what:"thread"
         ~scope:(" thread_ts=" ^ thread_ts_raw)
         ~requested_channel
         ~limit
         ~fetch:(fun ~authorize ~token ~channel_id ~limit ->
           Slack_rest_client.conversations_replies ~authorize
             ?clock:(Eio_context.get_clock_opt ())
             ~token
             ~channel_id
             ~thread_ts:thread_ts_raw
             ~limit
             ?cursor
             ())
         ~fields:(fun ~channel_id ~writer ~user_name ~usergroup ~channel page ->
           Keeper_slack_thread_read.result_fields ~channel_id ~thread_ts ~writer
             ~user_name ~usergroup ~channel page))
;;

(* [keeper_surface_read] with mode "messages" on Slack: a channel's recent
   messages, newest first, read from Slack when the Keeper asks, as a
   thread is. A thread's replies stay out of a channel's page; the Keeper
   reads them with mode "thread". *)
let handle_slack_channel_read ~base_dir ~(meta : keeper_meta) ~continuation_channel ~principal ~args =
  match slack_read_args ~mode:"messages" args with
  | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
  | Ok (requested_channel, limit, cursor) ->
    slack_page_read
      ~base_dir
      ~meta
      ~continuation_channel
      ~principal
      ~what:"channel"
      ~scope:""
      ~requested_channel
      ~limit
      ~fetch:(fun ~authorize ~token ~channel_id ~limit ->
        Slack_rest_client.channel_messages ~authorize
          ?clock:(Eio_context.get_clock_opt ())
          ~token
          ~channel_id
          ~limit
          ?cursor
          ())
      ~fields:(fun ~channel_id ~writer ~user_name ~usergroup ~channel page ->
        Keeper_slack_thread_read.channel_result_fields ~channel_id ~writer
          ~user_name ~usergroup ~channel page)
;;

let handle_slack_emoji_read ~(meta : keeper_meta) ~continuation_channel ~args =
  match Keeper_surface_call.strict_string_opt "query" args with
  | Error message -> Keeper_surface_call.discord_tool_error ~code:Tool_args.Validation_error message
  | Ok query ->
    with_slack_read ~keeper:meta.name ~continuation_channel ~what:"emoji" (fun ~token ~authorize ->
       (match
          Slack_rest_client.emoji_list ~authorize ?clock:(Eio_context.get_clock_opt ()) ~token ()
        with
        | Error error ->
          Log.Keeper.warn
            ~keeper_name:meta.name
            "slack_emoji_read failed: %s"
            (Format.asprintf "%a" pp_slack_read_diagnostic error);
          slack_read_error ~what:"emoji" error
        | Ok emojis ->
          Log.Keeper.info
            ~keeper_name:meta.name
            "slack_emoji_read count=%d"
            (List.length emojis);
          Keeper_tool_execution.success
            (Yojson.Safe.to_string
               (Tool_args.ok_assoc (Keeper_slack_emoji_read.result_fields ?query emojis)))))
;;
