module Gw = Slack_gateway_state
open Result.Syntax

(* Inbound identity rendering (issue #28376): resolve the author's display
   label before the event reaches the triggered/ambient lanes, so keeper
   prompts and durable transcripts carry a name instead of a raw id.
   Rendering only — [user_id] stays the identity key everywhere (dedup,
   speaker_id, continuation channels). Mentions in the text are rendered
   later, by [read_message], once the channel's Keeper is known. Without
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

type reading =
  { authored_text : string
  ; written_text : string
  ; content : string
  ; has_secondary_content : bool
  ; named_mentions : Keeper_external_attention.named_mention list
  }

(* The app's own bot is the Keeper that reads the message. A person the
   body cannot name keeps the id there, so nothing is saved for them. *)
let named_mentions ?bot_user_id ~name wire =
  let module A = Keeper_external_attention in
  let named = ref [] and seen = Hashtbl.create 8 in
  Option.iter (fun id -> Hashtbl.add seen id ()) bot_user_id;
  Slack_wire_text.iter_escapes
    (function
      | Slack_wire_text.User_mention {user_id; label; _} when not (Hashtbl.mem seen user_id) ->
        (match name ~user_id ~label with
         | Some name ->
           Hashtbl.add seen user_id ();
           named := { A.user_id; name } :: !named
         | None -> ())
      | User_mention _ | Text _ | Channel_mention _ | Usergroup_mention _
      | Broadcast _ | Date _ | Link _ | Unknown_special _ -> ())
    wire;
  List.rev !named

(* Text rendering (issues #28376, #28401): Slack's wire text becomes what a
   person reads in Slack before it reaches keeper prompts and durable
   transcripts: [<@U…>] becomes [@label], links become Markdown links, and
   [&lt;] becomes [<] ({!Slack_wire_text.render}). The bot's own mention is
   written as the name of the Keeper whose app it is. Runs after
   [decode_event], so [mentions_bot] was already detected on the raw wire
   text. Only the mentioned account's own workspace can recall a stored
   name. A guest's message does not initiate a lookup. *)
let read_message ~(app : Server_slack_gateway_app.gateway_app) ~base_dir ~writer ?user_directory ?bot_user_id
    ~blocks ~files text =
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
  let known_keeper_of_bot user_id = Slack_apps.keeper_name_of_bot_user_id ~user_id in
  let remembered = Keeper_connector_names.slack_person_name ~base_dir in
  let render =
    Slack_user_directory.render_text directory ~self ~known_keeper_of_bot ~remembered ~usergroup ~channel
  in
  let written_text = Keeper_chat_slack_blocks.shown_text ~render ~text blocks in
  { authored_text = render text
  ; written_text
  ; content = Gw.text_with_files ~text:written_text ~files
  ; has_secondary_content = Slack_block_text.has_secondary_content blocks
  ; named_mentions =
      named_mentions ?bot_user_id
        ~name:(Slack_user_directory.mention_name ~self ~known_keeper_of_bot ~remembered directory)
        (Keeper_chat_slack_blocks.mentions_wire ~text blocks)
  }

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

let channel_before_ack ~clock read =
  let timeout_sec = read_seconds () in
  read_within ~clock ~seconds:timeout_sec (fun () -> read ~timeout_sec)
;;

module Channels = Keeper_slack_channel_names

type mention_channels =
  { directory : Channels.directory
  ; read : channel_id:string -> (bool, Slack_rest_client.error) result
  }

let mention_directory channels = channels.directory

(* A Slack retry can arrive while conversations.info is still on the wire.
   The app owns the request and the channel fact. A socket event only owns
   its wait. Neither a cancelled waiter nor a late response can start a turn. *)
let mention_channels ~sw ~directory ~fetch =
  let pending = Slack_directory_read.create ~sw in
  let read ~channel_id =
    Slack_directory_read.read pending ~key:channel_id @@ fun () ->
    if Channels.confirmed_channel directory ~channel_id then Ok true
    else Result.map (Channels.confirm_channel directory ~channel_id) (fetch ~channel_id)
  in
  { directory; read }
;;

let verify_mention_channel ~clock ~keeper_name ~team_id ~channel_id { directory; read } =
  let current () =
    Option.exists (fun active -> active == directory) (Channels.for_app ~keeper_name ~team_id)
  in
  if not (current ()) then Some (Ok false)
  else if Channels.confirmed_channel directory ~channel_id then Some (Ok true)
  else
    let result = read_within ~clock ~seconds:(read_seconds ()) (fun () -> read ~channel_id) in
    if current () then result else Some (Ok false)
;;

type sender_lookup =
  | Message of { channel_id : string; ts : string }
  | Listed_bot_mention of { channel_id : string; ts : string; bot_id : Authz_types.Slack_bot_id.t }
  | Session_stop

type sender_profile =
  | Verified_person of { team_id : string; info : Slack_rest_client.user_info_ok }
  | No_person of Gw.ignored_reason

let sender_profile ~diagnostic (profile : Slack_user_directory.lookup_result) =
  let unknown reason =
    Log.Server.warn "%s" (diagnostic reason);
    Ok (No_person Gw.Sender_unjudged)
  in
  match profile with
  | Error Different_user -> unknown "different_account"
  | Error (Lookup_failed error) -> Error error
  | Ok info ->
    match Slack_user_kind.of_user_info info with
    | Unknown -> unknown "incomplete_profile"
    | Bot -> Ok (No_person Gw.Bot_echo)
    | Person { team_id } -> Ok (Verified_person { team_id; info })
;;

(* The writer's own workspace, asked of Slack when a message or
   mention names none ({!Slack_writer_team.of_message}). A message that shares a file
   has come with neither [user_team] nor [team] (#60466). Without the
   workspace no link and no person grant finds the writer, and the sender
   gate turns away a linked person as a stranger. [users.info] names the
   user's own workspace, as it does for a reaction, within the same window
   before the acknowledgement. The answer stays in the directory's memory;
   nothing of the writer is written down here. Without a bot token nothing
   can be asked, and the event goes on as it came. *)
let lookup_sender_team ~clock ~user_directory ~keeper_name ~source ~user_id =
    match user_directory with
    | None -> Ok None
    | Some directory ->
      let diagnostic reason =
        let receipt =
          match source with
          | Message { channel_id; ts } | Listed_bot_mention { channel_id; ts; _ } ->
            "event_id=" ^ Keeper_external_attention.slack_message_event_id ~channel_id ~ts
          | Session_stop -> "control=session_stop"
        in
        Printf.sprintf "Slack sender workspace keeper=%s %s method=users.info reason=%s"
          keeper_name receipt reason
      in
      let refused reason = Server_slack_gateway_app.ingress_refusal (diagnostic reason) in
      let unconfirmed reason =
        Log.Server.warn "%s" (diagnostic reason);
        Ok None
      in
      (match
         read_within ~clock ~seconds:(read_seconds ()) (fun () ->
           Slack_user_directory.user_info directory ~user_id)
       with
       | None -> refused "deadline"
       | Some profile ->
         match source with
         | Listed_bot_mention { bot_id; _ } ->
           (* The directory has already matched user.id to the requested
              user. Bind that bot user to the event's independent bot_id. *)
           (match profile with
            | Ok info when Slack_user_kind.of_user_info info = Slack_user_kind.Bot
                        && Option.equal String.equal info.profile_bot_id
                             (Some (Authz_types.Slack_bot_id.to_string bot_id))
                        && Option.is_some info.team_id -> Ok info.team_id
            | Ok _ | Error Different_user -> unconfirmed "bot_profile_unconfirmed"
            | Error (Lookup_failed error) ->
              let reason = Slack_app.error_kind error in
              if Slack_app.retryable (Slack_app.call_error_of_rest error) then refused reason
              else unconfirmed reason)
         | Message _ | Session_stop ->
           match sender_profile ~diagnostic profile with
           | Error error -> refused (Slack_app.error_kind error)
           | Ok (Verified_person { team_id; _ }) -> Ok (Some team_id)
           | Ok (No_person _) -> Ok None)
;;

let with_sender_team ~clock ~keeper_name ?user_directory (ev : Gw.slack_event) submit =
  let message ~channel_id ~ts ~user_id ~bot_id ~sender_team_id set_team =
    let deadline = Monotonic_deadline.after ~seconds:(Env_config_slack.read_before_ack_sec ()) in
    Eio.Fiber.with_binding message_deadline deadline @@ fun () ->
    match bot_id, sender_team_id with
    | None, None when not (String.equal user_id "") ->
      let* team = lookup_sender_team ~clock ~user_directory ~keeper_name ~user_id
          ~source:(Message { channel_id; ts }) in
      submit (set_team team)
    | None, (None | Some _) | Some _, _ -> submit ev
  in
  match ev with
  | Gw.Message_create m ->
    message ~channel_id:m.channel_id ~ts:m.ts ~user_id:m.user_id ~bot_id:m.bot_id
      ~sender_team_id:m.sender_team_id (fun sender_team_id -> Gw.Message_create { m with sender_team_id })
  | Gw.App_mention m ->
    message ~channel_id:m.channel_id ~ts:m.ts ~user_id:m.user_id ~bot_id:m.bot_id
      ~sender_team_id:m.sender_team_id (fun sender_team_id -> Gw.App_mention { m with sender_team_id })
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
    submit ev
;;

(* A display lookup after the ACK (for example a guest grant) has its
   ordinary HTTP timeout. It never spends another message's read time. *)
let user_directory ~sw ~clock ~fetch =
  let on_display_miss read =
    match Eio.Fiber.get message_deadline with
    | None -> Some (read ())
    | Some deadline -> read_within ~clock ~seconds:(Monotonic_deadline.remaining_seconds deadline) read
  in
  Slack_user_directory.create ~sw
    ~success_ttl_sec:(Env_config_slack.user_info_ttl_sec ())
    ~failure_ttl_sec:(Env_config_slack.user_info_failure_ttl_sec ())
    ~on_display_miss ~fetch
    ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
    ()

(* Subscribe to no extra data just to render a name. Use the scope header
   verified with this token, never a later lookup by Keeper name. An
   unreported grant cannot start a background directory scan. *)
let open_directories ~sw ~base_dir ~keeper_name ~(checked : Server_slack_open_call.checked_bot)
    ~fetch_page ~fetch_groups =
  let app = Keeper_slack_channel_names.open_app ~keeper_name ~team_id:checked.identity.team_id in
  Eio.Switch.on_release sw (fun () -> Keeper_slack_channel_names.close app);
  let granted scope = Option.exists (List.mem scope) checked.granted_scopes in
  let conversation_types =
    List.filter (function
      | Slack_rest_client.Public_channel -> granted "channels:read"
      | Slack_rest_client.Private_channel -> granted "groups:read")
      Slack_rest_client.[ Public_channel; Private_channel ]
  in
  (* Separate fibers on the app's switch. A slow or failed list should
     leave the socket and other lists alone. A reopen cancels both. *)
  let learn label run =
    Eio.Fiber.fork ~sw (fun () ->
      try run () with
      | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
      | exn ->
        Log.Server.warn "slack: the app of keeper=%s stopped reading its %s: %s"
          keeper_name label (Printexc.to_string exn))
  in
  if conversation_types <> [] then
    learn "channel names" (fun () ->
      Keeper_slack_channel_names.learn app ~conversation_types ~fetch_page);
  if granted "usergroups:read" then
    learn "user groups" (fun () ->
      Keeper_slack_usergroup_names.learn ~base_dir ~keeper_name ~fetch:fetch_groups);
  app
;;
