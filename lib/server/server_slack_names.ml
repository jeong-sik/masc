module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

(* Inbound identity rendering (issue #28376): resolve the author's display
   label before the event reaches the triggered/ambient lanes, so keeper
   prompts and durable transcripts carry a name instead of a raw id.
   Rendering only — [user_id] stays the identity key everywhere (dedup,
   speaker_id, continuation channels). Mentions in the text are rendered
   later, by [render_text], once the channel's Keeper is known. Without
   a directory (no bot token) events pass through unchanged. *)
let resolved_user_name ?user_directory ~user_id user_name =
  match user_name, user_directory with
  | Some _, (Some _ | None) | None, None -> user_name
  | None, Some directory -> Slack_user_directory.display_label directory ~user_id

let map_event_name resolve (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = resolve ~user_id user_name }
  | Gw.App_mention ({ user_id; user_name; _ } as mention) ->
    Gw.App_mention
      { mention with user_name = resolve ~user_id user_name }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev

let resolve_event_identity ?user_directory ev =
  map_event_name (resolved_user_name ?user_directory) ev

(* What the directory found, written down, and what it did not find, read back.

   [Slack_user_directory] caches in memory: an hour for a name, five minutes
   for a failure, and nothing at all across a restart. So the same person
   arrives named on one message and id-shaped on the next -- one channel had
   twelve of each from one human.

   A live answer always wins and is remembered. Recall speaks only where there
   is no live answer and there was one before: a name we have seen, not a name
   we are asserting. Kept out of [resolve_event_identity] because that one is
   rendering-only by contract and this reaches the disk. *)
let remembered_user_name ~base_dir ~user_id user_name =
  match user_name with
  | Some name ->
    Keeper_connector_names.remember ~base_dir ~connector:State.channel
      ~scope:Keeper_connector_names.Person ~id:user_id ~name ();
    user_name
  | None ->
    Keeper_connector_names.recall ~base_dir ~connector:State.channel
      ~scope:Keeper_connector_names.Person ~id:user_id

(* Text rendering (issues #28376, #28401): Slack's wire text becomes what a
   person reads in Slack before it reaches keeper prompts and durable
   transcripts: [<@U…>] becomes [@label], links become Markdown links, and
   [&lt;] becomes [<] ({!Slack_wire_text.render}). The bot's own mention is
   written as the name of the Keeper whose app it is. Runs after
   [decode_event], so [mentions_bot] was already detected on the raw wire
   text. A mention [users.info] does not name reads by the name seen before,
   as the author's does, because what is written here is what the transcript
   keeps. Without a directory a mention is named by the label Slack wrote
   into it or by that stored name. *)
let render_text ~(app : Server_slack_gateway_app.gateway_app) ~base_dir ?user_directory ?bot_user_id text =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  (* A channel mention Slack left unlabelled is named by the channels this
     app's bot is in, never another app's (RFC
     a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D4). *)
  let channel ~channel_id = Keeper_slack_channel_names.recall ~keeper_name ~channel_id in
  let usergroup ~usergroup_id =
    Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id
  in
  let remembered = remembered_user_name ~base_dir in
  match user_directory with
  | None ->
    let user ~user_id ~label =
      match label with
      | Some _ -> label
      | None -> remembered ~user_id None
    in
    Slack_wire_text.render ~user ~channel ~usergroup text
  | Some directory ->
    let self : Slack_user_directory.self =
      match bot_user_id with
      | None -> Slack_user_directory.Bot_user_id_unknown
      | Some bot_user_id ->
        Slack_user_directory.Bound_keeper { bot_user_id; keeper_name }
    in
    Slack_user_directory.render_text directory ~self
      ~known_keeper_of_bot:(fun user_id ->
        Slack_apps.keeper_name_of_bot_user_id ~user_id)
      ~remembered ~usergroup ~channel text

let render_event_text ~app ~base_dir ?user_directory ?bot_user_id (ev : Gw.slack_event) =
  let rewrite = render_text ~app ~base_dir ?user_directory ?bot_user_id in
  match ev with
  | Gw.Message_create ({ text; _ } as message) ->
    Gw.Message_create { message with text = rewrite text }
  | Gw.App_mention ({ text; _ } as mention) ->
    Gw.App_mention { mention with text = rewrite text }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ev

let remember_resolved_names ~base_dir ev =
  map_event_name (remembered_user_name ~base_dir) ev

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
         Eio.Time.with_timeout clock (Env_config_slack.read_before_ack_sec ()) (fun () ->
           Ok (Slack_user_directory.user_info directory ~user_id))
       with
       | Error `Timeout -> refused "Slack did not answer in time"
       | Ok (Error error) -> refused (Format.asprintf "%a" Slack_rest_client.pp_error error)
       | Ok (Ok info) when not (String.equal info.user_id user_id) -> Ok None
       | Ok (Ok info) ->
         (match Slack_user_kind.of_user_info info with
          | Slack_user_kind.Person { team_id } -> Ok (Some team_id)
          | Slack_user_kind.Bot -> Ok None
          | Slack_user_kind.Unknown ->
            Log.Server.warn
              "Slack message writer unjudged: users.info left out is_bot or team_id channel=%s user=%s"
              channel_id user_id;
            Ok None))
;;

let with_sender_team ~clock ?user_directory (ev : Gw.slack_event) =
  let ask = lookup_sender_team ~clock ~user_directory in
  match ev with
  | Gw.Message_create ({ bot_id = None; sender_team_id = None; _ } as message)
    when not (String.equal message.user_id "") ->
    let+ sender_team_id = ask ~channel_id:message.channel_id ~user_id:message.user_id in
    Gw.Message_create { message with sender_team_id }
  | Gw.App_mention ({ bot_id = None; sender_team_id = None; _ } as mention)
    when not (String.equal mention.user_id "") ->
    let+ sender_team_id = ask ~channel_id:mention.channel_id ~user_id:mention.user_id in
    Gw.App_mention { mention with sender_team_id }
  | Gw.Message_create _ | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
    Ok ev
;;

(* Each app's own name cache: author ids resolve through [users.info] with
   that app's bot token (issue #28376), bounded by the gateway clock. *)
let user_directory_of ~clock ~bot_token =
  Slack_user_directory.create
    ~success_ttl_sec:(Env_config_slack.user_info_ttl_sec ())
    ~failure_ttl_sec:(Env_config_slack.user_info_failure_ttl_sec ())
    ~fetch:(fun ~user_id -> Slack_rest_client.users_info ~clock ~token:bot_token ~user_id ())
    ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
    ()

(* The names of the channels the bot is in, read once when the app opens
   (RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names
   D3). A fiber of its own, so reading names never delays the socket; on the
   app's switch, so reopening the app stops a read under the old token. A
   reconnect does not pass here and reads nothing. *)
let learn_channel_names ~sw ~clock ~keeper_name ~bot_token =
  Eio.Fiber.fork ~sw (fun () ->
    (* [learn] answers Slack's failures itself. Anything else left to rise
       would fail the app's switch and close its socket over a list of
       names. *)
    try
      Keeper_slack_channel_names.learn ~keeper_name ~fetch_page:(fun ~types ~cursor ->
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
