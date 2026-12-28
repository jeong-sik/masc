module Gw = Slack_gateway_state
open Result.Syntax

(* Inbound identity rendering (issue #28376): resolve the author's display
   label before the event reaches the triggered/ambient lanes, so keeper
   prompts and durable transcripts carry a name instead of a raw id.
   Rendering only — [user_id] stays the identity key everywhere (dedup,
   speaker_id, continuation channels). Mentions in the text are rendered
   later, by [render_text], once the channel's Keeper is known. Without
   a directory (no bot token) events pass through unchanged. *)
let resolved_user_name ?user_directory ~team_id ~user_id user_name =
  match user_name, user_directory with
  | Some _, (Some _ | None) | None, None -> user_name
  | None, Some directory -> Slack_user_directory.display_label ?team_id directory ~user_id

let map_event_name resolve (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = resolve ~team_id:message.sender_team_id ~user_id user_name }
  | Gw.App_mention ({ user_id; user_name; _ } as mention) ->
    Gw.App_mention
      { mention with user_name = resolve ~team_id:mention.sender_team_id ~user_id user_name }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev

let resolve_event_identity ?user_directory ev =
  map_event_name (resolved_user_name ?user_directory) ev

(* Text rendering (issues #28376, #28401): Slack's wire text becomes what a
   person reads in Slack before it reaches keeper prompts and durable
   transcripts: [<@U…>] becomes [@label], links become Markdown links, and
   [&lt;] becomes [<] ({!Slack_wire_text.render}). The bot's own mention is
   written as the name of the Keeper whose app it is. Runs after
   [decode_event], so [mentions_bot] was already detected on the raw wire
   text. Only the mentioned account's own workspace can recall a stored
   name. A guest's message does not initiate a lookup. *)
let render_text ~(app : Server_slack_gateway_app.gateway_app) ~base_dir ~writer ?user_directory ?bot_user_id text =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let directory =
    match writer with
    | Server_slack_keeper_queue_entry.Owner_message -> user_directory
    | Server_slack_keeper_queue_entry.Guest_message -> None
  in
  let self : Slack_user_directory.self =
    match bot_user_id with
    | None -> Slack_user_directory.Bot_user_id_unknown
    | Some bot_user_id -> Slack_user_directory.Bound_keeper { bot_user_id; keeper_name }
  in
  (* A channel mention Slack left unlabelled is named by the channels this
     app's bot is in, never another app's (RFC
     a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D4).
     A guest may not be in that channel, and Slack hides a private one's name
     from whoever is not (D5), so theirs stays an id. *)
  let channel ~channel_id =
    match writer with
    | Server_slack_keeper_queue_entry.Owner_message -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id
    | Server_slack_keeper_queue_entry.Guest_message -> None
  in
  let usergroup ~usergroup_id =
    Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id
  in
  Slack_user_directory.render_text directory ~self
    ~known_keeper_of_bot:(fun user_id -> Slack_apps.keeper_name_of_bot_user_id ~user_id)
    ~remembered:(Keeper_connector_names.slack_person_name ~base_dir) ~usergroup ~channel text

let remember_resolved_names ~base_dir ev =
  map_event_name (Keeper_connector_names.slack_person_name ~base_dir) ev

(* A socket runs submit in the receiving fiber. Only this message and its
   reads share a deadline. The directory itself lives for the whole app. *)
let message_deadline : Monotonic_deadline.t Eio.Fiber.key = Eio.Fiber.create_key ()

let read_within ~clock ~seconds read =
  if seconds <= 0. then None
  else
    Watched_work.run
      ~watcher:(fun () -> Eio.Time.sleep clock seconds; None)
      (fun () -> Some (read ()))
;;

let read_seconds () =
  match Eio.Fiber.get message_deadline with
  | Some deadline -> Monotonic_deadline.remaining_seconds deadline
  | None -> Env_config_slack.read_before_ack_sec ()
;;

let channel_for_display ~clock ~(app : Server_slack_gateway_app.gateway_app) ~channel_id =
  let timeout_sec = read_seconds () in
  let reply = read_within ~clock ~seconds:timeout_sec (fun () ->
    Slack_rest_client.conversations_info ~clock ~timeout_sec ~token:app.bot_token ~channel_id ())
  in
  Option.bind reply Result.to_option
;;

(* The writer's own workspace, asked of Slack when a person's message or
   mention names none ({!Slack_writer_team.of_message}). A message that shares a file
   has come with neither [user_team] nor [team] (#60466). Without the
   workspace no link and no person grant finds the writer, and the sender
   gate turns away a linked person as a stranger. [users.info] names the
   user's own workspace, as it does for a reaction, within the same window
   before the acknowledgement. The answer stays in the directory's memory;
   nothing of the writer is written down here. Without a bot token nothing
   can be asked, and the event goes on as it came. *)
let lookup_sender_team ~clock ~user_directory ~channel_id ~user_id =
    match user_directory with
    | None -> Ok None
    | Some directory ->
      let refused detail =
        Server_slack_gateway_app.ingress_refusal
          (Printf.sprintf "message channel=%s user=%s: users.info: %s" channel_id user_id detail)
      in
      (match
         read_within ~clock ~seconds:(read_seconds ()) (fun () ->
           Slack_user_directory.user_info directory ~user_id)
       with
       | None -> refused "Slack did not answer in time"
       | Some (Error Slack_user_directory.Different_user) -> Ok None
       | Some (Error (Slack_user_directory.Lookup_failed error)) ->
         refused (Format.asprintf "%a" Slack_rest_client.pp_error error)
       | Some (Ok info) ->
         (match Slack_user_kind.of_user_info info with
          | Slack_user_kind.Person { team_id } -> Ok (Some team_id)
          | Slack_user_kind.Bot -> Ok None
          | Slack_user_kind.Unknown ->
            Log.Server.warn
              "Slack message writer unjudged: users.info left out is_bot or team_id channel=%s user=%s"
              channel_id user_id;
            Ok None))
;;

let with_sender_team ~clock ?user_directory (ev : Gw.slack_event) submit =
  let message ~channel_id ~user_id ~bot_id ~sender_team_id set_team =
    let deadline = Monotonic_deadline.after ~seconds:(Env_config_slack.read_before_ack_sec ()) in
    Eio.Fiber.with_binding message_deadline deadline @@ fun () ->
    match bot_id, sender_team_id with
    | None, None when not (String.equal user_id "") ->
      let* team = lookup_sender_team ~clock ~user_directory ~channel_id ~user_id in
      submit (set_team team)
    | None, (None | Some _) | Some _, _ -> submit ev
  in
  match ev with
  | Gw.Message_create m ->
    message ~channel_id:m.channel_id ~user_id:m.user_id ~bot_id:m.bot_id
      ~sender_team_id:m.sender_team_id (fun sender_team_id -> Gw.Message_create { m with sender_team_id })
  | Gw.App_mention m ->
    message ~channel_id:m.channel_id ~user_id:m.user_id ~bot_id:m.bot_id
      ~sender_team_id:m.sender_team_id (fun sender_team_id -> Gw.App_mention { m with sender_team_id })
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
    submit ev
;;

(* A display lookup after the ACK (for example a guest grant) has its
   ordinary HTTP timeout. It never spends another message's read time. *)
let user_directory ~clock ~fetch =
  let on_display_miss read =
    match Eio.Fiber.get message_deadline with
    | None -> Some (read ())
    | Some deadline -> read_within ~clock ~seconds:(Monotonic_deadline.remaining_seconds deadline) read
  in
  Slack_user_directory.create
    ~success_ttl_sec:(Env_config_slack.user_info_ttl_sec ())
    ~failure_ttl_sec:(Env_config_slack.user_info_failure_ttl_sec ())
    ~on_display_miss ~fetch
    ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
    ()

(* The names of the channels the bot is in, read once when the app opens
   (RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names
   D3). A fiber of its own, so reading names never delays the socket; on the
   app's switch, so reopening the app stops a read under the old token. A
   reconnect does not pass here and reads nothing. *)
let learn_channel_names ~sw ~clock ~keeper_name ~team_id ~bot_token =
  let app = Keeper_slack_channel_names.open_app ~keeper_name ~team_id in
  Eio.Switch.on_release sw (fun () -> Keeper_slack_channel_names.close app);
  Eio.Fiber.fork ~sw (fun () ->
    (* [learn] answers Slack's failures itself. Anything else left to rise
       would fail the app's switch and close its socket over a list of
       names. *)
    try
      Keeper_slack_channel_names.learn app ~fetch_page:(fun ~types ~cursor ->
        Slack_rest_client.users_conversations ~clock ~token:bot_token ~types ~cursor ())
    with
    | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
    | exn ->
      Log.Server.warn "slack: the app of keeper=%s stopped reading its channel names: %s"
        keeper_name (Printexc.to_string exn))

(* The workspace's user groups, read once when the app opens, in a fiber of
   its own for the same reasons as the channel names. *)
let learn_usergroup_names ~sw ~clock ~base_dir ~keeper_name ~bot_token =
  Eio.Fiber.fork ~sw (fun () ->
    try
      Keeper_slack_usergroup_names.learn ~base_dir ~keeper_name ~fetch:(fun () ->
        Slack_rest_client.usergroups_list ~clock ~token:bot_token ())
    with
    | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
    | exn ->
      Log.Server.warn "slack: the app of keeper=%s stopped reading its user groups: %s"
        keeper_name (Printexc.to_string exn))
