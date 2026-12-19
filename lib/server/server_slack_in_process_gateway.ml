(* See .mli for high-level shape.

   The in-process Slack Socket Mode gateway. Mirrors
   {!Server_discord_in_process_gateway}: fork a long-running fiber that runs
   {!Slack_socket_client.run} and, for each triggered event, looks up the
   channel→keeper binding and durably accepts the exact event before the socket
   callback returns. The connector lane then marks the source message with a
   receipt reaction; the durable queue consumer owns the Keeper turn and final
   reply.

   Ambient parity with the Discord gateway: a human message that
   fails the trigger policy is delivered on the record-only ambient lane —
   persisted as external attention + one chat-store user line, committed as a
   durable [Connector_attention] stimulus, and followed by a best-effort wake
   hint. A person's reaction on a message the bot wrote is a turn; one on any
   other message is only counted. *)

module State = Channel_gate_slack_state
module Gw = Slack_gateway_state

open Result.Syntax
let ingress_refusal detail = Error (Gw.Retryable_refusal detail)

type original_route = Server_slack_joined_threads.admission_route =
  | Triggered_route
  | Ambient_route

let original_route original =
  Server_slack_joined_threads.admission_route original
  |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)


(* ---------------------------------------------------------------- *)
(* Env-driven config                                                *)
(* ---------------------------------------------------------------- *)

(* Env reads live at the config boundary ({!Env_config_slack}) so this gateway
   holds no direct process-environment lookups:
   - [Env_config_slack.app_token_opt] — [SLACK_APP_TOKEN] ([xapp-...]),
     the Socket Mode credential; absent ⇒ gateway off.
   - [Env_config_slack.bot_token_opt] — [SLACK_BOT_TOKEN] ([xoxb-...]),
     read at start for [auth.test] and again by the shared app's own calls,
     so a rotation does not require a restart. A Keeper's own app takes its
     tokens from its app file once, at start. *)

(* Trigger policy when none is configured (empty/unset): the value this
   build's config/runtime.toml holds, the same value the settings screen shows
   as the default. A shipped value the grammar rejects is a broken build. *)
let default_trigger_policy () : Gw.trigger_policy =
  let key = String.concat "." [ Runtime_toml_namespace.(key Slack); "trigger_policy" ] in
  match Gw.parse_trigger_policy (Shipped_runtime_toml.string key) with
  | Ok policy -> policy
  | Error detail ->
    raise (Env_config_core.Config_error (Printf.sprintf "this build's %s: %s" key detail))
;;

(* The TOML walk lives in [Connector_trigger_policy]: this module and the
   Discord sibling each carried a byte-for-byte copy of it. A missing file or
   missing key is "unset" (default applies); an unreadable file, malformed
   TOML, wrong field type, or a value the strict grammar rejects is an explicit
   load error and the gateway does not start — never a silent fallback onto a
   policy the operator did not write (masc#25123 / PR #25126 recut).

   Both types are re-exported by type equation rather than aliased, so this
   module still publishes the constructor names its suite reads. *)

module Policy_load = Connector_trigger_policy.Make (struct
  type policy = Gw.trigger_policy

  let table = Runtime_toml_namespace.(key Slack)
  let parse = Gw.parse_trigger_policy
  let default = default_trigger_policy
end)

type trigger_policy_toml_load = Policy_load.load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Gw.trigger_policy

type trigger_policy_load_error = Connector_trigger_policy.load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }

let trigger_policy_load_error_to_string = function
  | Runtime_toml_unreadable { path; detail } ->
    Printf.sprintf "cannot read %s: %s" path detail
  | Runtime_toml_invalid { path; detail } ->
    Printf.sprintf "invalid TOML in %s: %s" path detail
  | Trigger_policy_invalid { path; detail } ->
    Printf.sprintf "invalid slack.trigger_policy in %s: %s" path detail
;;

let load_trigger_policy_from_toml ~path = Policy_load.load_from_toml ~path

(* runtime.toml > default — the precedence config/runtime.toml documents for
   this key. A missing file, a missing key and a blank value all mean unset. *)
let resolved_trigger_policy () = Policy_load.resolve ()

let resolved_trigger_policy_for_base_path ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match load_trigger_policy_from_toml ~path with
  | Error _ as error -> error
  | Ok (Trigger_policy_loaded policy) -> Ok policy
  | Ok (Runtime_toml_missing | Trigger_policy_missing) -> Ok (default_trigger_policy ())
;;

let trigger_policy_sync_mu = Cross_context_mutex.create ()
let last_slack_policy_commit_order : Runtime.config_commit_order option ref = ref None
let last_slack_override_clear_order : Runtime.config_commit_order option ref = ref None

let apply_trigger_policy ?commit_order ?clear_override_for_base_path ?actor policy =
  Cross_context_mutex.with_lock trigger_policy_sync_mu (fun () ->
    let apply_in_order latest apply =
      match commit_order, !latest with
      | Some order, Some prev when Runtime.compare_config_commit_order order prev < 0 -> ()
      | _ ->
        Option.iter (fun order -> latest := Some order) commit_order;
        apply ()
    in
    apply_in_order last_slack_policy_commit_order (fun () ->
      Connector_trigger_params.set_slack_configured policy);
    (* A later enable reads the committed default but never clears an
       override. A pending explicit policy edit must still do that once. *)
    Option.iter
      (fun base_path ->
         apply_in_order last_slack_override_clear_order (fun () ->
           Runtime_params.clear ~base_path ?actor Connector_trigger_params.slack))
      clear_override_for_base_path)
;;

(* What the gateway judges by right now: the operator's override when the
   params surface holds one, otherwise what runtime.toml said at boot. Read
   per step by the client, so a change lands on the next message. *)
let current_trigger_policy () =
  Runtime_params.get Connector_trigger_params.slack
;;
;;

(* ---------------------------------------------------------------- *)
(* Metadata helpers (mirror the Discord gateway)                    *)
(* ---------------------------------------------------------------- *)

let metadata_opt key = function
  | None -> []
  | Some value ->
    let value = String.trim value in
    if String.equal value "" then [] else [ (key, value) ]

let metadata_bool key value = [ (key, string_of_bool value) ]

(* Which binding row admitted the message: a channel row names the channel it
   binds, a direct-messages row the workspace it covers. *)
let binding_metadata = function
  | State.Channel_binding { bound_channel_id } ->
    [ ("slack.binding", "channel"); ("slack.bound_channel_id", bound_channel_id) ]
  | State.Direct_messages_binding { team_id } ->
    [ ("slack.binding", "direct_messages"); ("slack.bound_team_id", team_id) ]
  | State.Keeper_app_binding { team_id } ->
    [ ("slack.binding", "keeper_app"); ("slack.bound_team_id", team_id) ]

(* Slack threads share the parent channel id, so the conversation id is keyed
   on the channel alone (unlike Discord's guild:channel). Consumed by the gate
   recorder to thread the persisted user line. *)
let slack_conversation_id ~channel_id = Printf.sprintf "slack:channel:%s" channel_id

(* The app a gateway serves (RFC a-keeper-has-its-own-slack-app §3.3, §3.4).
   The shared app finds the Keeper by its binding rows and calls Slack with
   the shared bot token. A Keeper's own app always picks that Keeper and
   calls Slack with its own bot token. *)
type gateway_app =
  | Shared_gateway
  | Keeper_gateway of { keeper_name : string; team_id : string; bot_token : string }

let slack_app_of = function
  | Shared_gateway -> Slack_app.Shared
  | Keeper_gateway { keeper_name; _ } -> Slack_app.Keeper_app { keeper_name }

let gateway_bot_token = function
  | Shared_gateway -> Env_config_slack.bot_token_opt ()
  | Keeper_gateway { bot_token; _ } -> Some bot_token

(* Who reads the channel names an event of this app carries: the Keeper the
   shared app chose reads only its own channels' names, a Keeper app's Keeper
   reads its bot's (RFC
   the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
   D3). *)
let name_reader app ~keeper_name =
  match app with
  | Shared_gateway -> Keeper_slack_channel_names.Shared_app_keeper { keeper_name }
  | Keeper_gateway { keeper_name = owner; _ } ->
    Keeper_slack_channel_names.Own_app { keeper_name = owner }

(* A Keeper app's workspace is the one its [auth.test] named at start. *)
let record_event_workspace app team_id =
  match app with
  | Shared_gateway -> Option.iter State.record_workspace_id team_id
  | Keeper_gateway _ -> ()

(* The Keeper an event goes to (RFC a-keeper-has-its-own-slack-app §3.4,
   §3.7). A row an operator wrote by hand may name a Keeper that has its own
   app: the shared app leaves that event, since the Keeper's app receives the
   same message wherever it is a member. *)
type chosen_keeper =
  | Chosen of State.keeper_binding_resolution
  | No_row
  | Row_names_own_app_keeper of State.keeper_binding_resolution

let chosen_of_rows = function
  | Error _ as error -> error
  | Ok None -> Ok No_row
  | Ok (Some (resolution : State.keeper_binding_resolution)) -> (
    match Slack_apps.keeper_route ~keeper_name:resolution.keeper_name with
    | Slack_app.Shared_rows -> Ok (Chosen resolution)
    | Slack_app.Own_app -> Ok (Row_names_own_app_keeper resolution))

let keeper_app_choice ~keeper_name ~team_id ~channel_id =
  Ok
    (Chosen
       { State.keeper_name
       ; incoming_channel_id = channel_id
       ; matched = State.Keeper_app_binding { team_id }
       })

let choose_keeper ~app ~channel_id ~conversation ~team_id =
  match app with
  | Shared_gateway -> chosen_of_rows (State.resolve_keeper_result ~channel_id ~conversation ~team_id)
  | Keeper_gateway { keeper_name; team_id = app_team_id; _ } ->
    keeper_app_choice ~keeper_name ~team_id:app_team_id ~channel_id

(* A session stop and a feedback click find their Keeper the same way. *)
let choose_session_keeper ~app ~channel_id ~team_id =
  match app with
  | Shared_gateway -> chosen_of_rows (State.resolve_session_keeper_result ~channel_id ~team_id)
  | Keeper_gateway { keeper_name; team_id = app_team_id; _ } ->
    keeper_app_choice ~keeper_name ~team_id:app_team_id ~channel_id

(* ACKed and dropped, logged and counted each time, naming the row (§3.4). *)
let drop_row_for_own_app_keeper (resolution : State.keeper_binding_resolution) =
  let row =
    match resolution.matched with
    | State.Channel_binding { bound_channel_id } -> "channel row " ^ bound_channel_id
    | State.Direct_messages_binding { team_id } -> "direct-messages row " ^ team_id
    | State.Keeper_app_binding { team_id } ->
      (* Unreachable: rows never resolve to a Keeper app. *)
      "keeper app " ^ team_id
  in
  Log.Server.warn
    "Slack event dropped: the shared app's %s names keeper=%s, which has its own app"
    row resolution.keeper_name;
  Slack_observability.record_inbound_dispatch Slack_observability.Dropped_keeper_has_own_app;
  Ok (Gw.Intentionally_ignored Gw.Keeper_has_own_app)

(* RFC a-slack-app-is-one-keepers-agent §3.1: a DM the workspace's
   direct-messages row routed carries that workspace in its continuation, so
   [keeper_surface_post] can answer in that DM while the row still names the
   Keeper. A channel row's message carries nothing extra. *)
let slack_continuation ~matched ~conversation ~team_id ~channel_id ~thread_ts ~user_id
    ~sender_team_id =
  let channel () =
    Keeper_continuation_channel.slack ~sender_team_id ~team_id ~channel_id ~thread_ts ~user_id
  in
  let direct_message direct_messages_team_id =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id ~direct_messages_team_id
      ~team_id ~channel_id ~thread_ts ~user_id
  in
  match matched with
  | State.Channel_binding _ -> channel ()
  | State.Direct_messages_binding { team_id = direct_messages_team_id } ->
    direct_message direct_messages_team_id
  | State.Keeper_app_binding { team_id = app_team_id } -> (
    (* RFC a-keeper-has-its-own-slack-app §3.8: every DM of a Keeper's own
       app is that Keeper's. [app_mention] carries no conversation kind; Slack
       sends a DM as [message.im], so [None] is a channel. *)
    match (conversation : Gw.conversation_kind option) with
    | Some Gw.Direct_message -> direct_message app_team_id
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message | Gw.App_home_messages)
    | None ->
      channel ())

(* A fork answers in a channel thread, so only a channel message is a
   candidate. A direct-messages row's DM, a DM, a group DM and the app's Home
   tab stay ordinary turns. [None] is a channel only for an [app_mention]: the
   event carries no [channel_type], and Slack does not send it for a DM
   (docs.slack.dev/reference/events/app_mention). A message event whose
   [channel_type] is absent or unnamed is not known to be a channel. *)
let fork_conversation ~matched ~conversation ~is_app_mention =
  match matched, conversation, is_app_mention with
  | State.Direct_messages_binding _, _, _ -> false
  | (State.Channel_binding _ | State.Keeper_app_binding _),
    Some (Gw.Public_channel | Gw.Private_channel), _ -> true
  | (State.Channel_binding _ | State.Keeper_app_binding _),
    Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages), _ -> false
  | (State.Channel_binding _ | State.Keeper_app_binding _), None, true -> true
  | (State.Channel_binding _ | State.Keeper_app_binding _), None, false -> false

let slack_delivery ~app ~bot_user_id ~matched ~conversation ~is_app_mention ~team_id ~channel_id
    ~channel_name ~reply_to_thread_ts ~user_id ~sender_team_id ~ts ~source_has_attachments
    ~attachments
  : (Gate_keeper_backend.connector_delivery, string) result
  =
  let open Result.Syntax in
  let eligible =
    fork_conversation ~matched ~conversation ~is_app_mention
    && not source_has_attachments && attachments = []
  in
  let* fork_candidate =
    if not eligible then Ok None
    else
      match team_id, bot_user_id with
      | Some workspace, Some receiver ->
        let app =
          match app with
          | Shared_gateway -> Keeper_fork_dialogue.Shared
          | Keeper_gateway _ -> Keeper_fork_dialogue.Dedicated
        in
        Keeper_fork_dialogue.address
          ~route:(Keeper_fork_dialogue.Slack
                    { root = reply_to_thread_ts; sender_team = sender_team_id; app })
          ~workspace ~channel:channel_id ~speaker:user_id ~receiver ~message:ts
        |> Result.map Option.some
      | Some _, None | None, _ -> Ok None
  in
  Result.map
    (fun continuation_channel ->
       { Gate_keeper_backend.continuation_channel
       ; fork_candidate
       ; surface =
           Surface_ref.Slack
             { team_id
             ; channel_id
             ; channel_name
             ; thread_ts = Some reply_to_thread_ts
             }
       ; conversation_id = Some (slack_conversation_id ~channel_id)
       ; external_message_id = Some ts
       ; attachments
       ; workspace_id = team_id
       })
    (slack_continuation ~matched ~conversation
       ~team_id ~channel_id ~thread_ts:(Some reply_to_thread_ts) ~user_id ~sender_team_id)

(* ---------------------------------------------------------------- *)
(* Ambient lane (parity with the Discord gateway)                   *)
(* ---------------------------------------------------------------- *)

(* What a channel is called, for the label a reader sees. [conversations.info]
   answers it once and the name is written down; a workspace without
   [channels:read] never answers, and then the id stands in for the room the
   way it always did.

   Asked at most once per channel per process: the store is the cache. A
   keeper bound to five channels showed the same [discord]/[slack] badge on
   all five before this, so the id was already better than nothing -- a name
   is better still. *)
let resolve_channel_name ~base_dir ~app ~keeper_name ~channel_id =
  let name =
    match
      Keeper_connector_names.recall ~base_dir ~connector:State.channel
        ~scope:Keeper_connector_names.Channel ~id:channel_id
    with
    | Some _ as known -> known
    | None -> (
      match gateway_bot_token app with
      | None -> None
      | Some token -> (
        match Slack_rest_client.conversations_info ~token ~channel_id () with
        | Error _ ->
          (* A missing scope, a rate limit, a private channel the bot is not in.
             None of those is a reason to stop the message: the id keeps
             standing in, and the next inbound retries. *)
          None
        | Ok { channel_name = None; _ } -> None
        | Ok { channel_name = Some name; _ } ->
          Keeper_connector_names.remember ~base_dir ~connector:State.channel
            ~scope:Keeper_connector_names.Channel ~id:channel_id ~name ();
          Some name))
  in
  (* The app's bot was just reached from this channel, so it is in it, and
     the channel passed this Keeper a message: a later mention of the channel
     to this Keeper may read by the name (RFC
     a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D4;
     RFC the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D3). *)
  Option.iter
    (fun name ->
       Keeper_slack_channel_names.remember ~reader:(name_reader app ~keeper_name)
         ~channel_id ~name)
    name;
  name

let slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts =
  Keeper_external_attention.Slack
    { team_id; channel_id; channel_name; thread_ts }

let slack_attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (slack_conversation_id ~channel_id) ts

(* What the timeline lists for the message's files: never their permalink. *)
let attention_attachments files =
  List.map
    (fun (file : Gw.inbound_file) ->
       Keeper_external_attention.attachment ~name:file.if_name ~media_type:file.if_mimetype
         ~bytes:file.if_size)
    files

(* Writes [item] once and gives back the row the log holds for its event:
   the first one, also when Slack sends the event again. *)
let record_original_attention ~activity_team_id ~activity_text ~base_dir ~channel_id
    (item : Keeper_external_attention.item) =
  let keeper_name = item.keeper_name and event_id = item.event_id in
  (* The event workspace may differ from the gateway's login. Keep the
     activity label separate from the durable attention and replay route. *)
  let* () =
    match Keeper_external_attention.record ?slack_activity_team_id:activity_team_id
            ~activity_text ~base_path:base_dir item with
    | `Recorded | `Duplicate _ -> Ok ()
    | `Error error ->
      Log.Server.warn "slack external attention record failed (channel=%s keeper=%s): %s"
        channel_id keeper_name error;
      Error error
  in
  (* [record]'s bounded tail is an append optimization, not authority for
     original route absence. Resolve the earliest original from the strict
     whole log, including after the tail no longer contains this event. *)
  let* originals = Keeper_external_attention.recorded_items_by_event_ids
    ~base_path:base_dir ~keeper_name ~event_ids:[event_id]
    |> Result.map_error Keeper_external_attention.read_error_to_string in
  match originals with
  | [(id, original)] when String.equal id event_id -> Ok original
  | [] | _ :: _ -> Error "recorded Slack original is absent from its strict complete attention log"

(* [content] is what the Keeper reads, with a line per file; [text] is the
   message before those lines, which the timeline shows beside the files. *)
let record_external_attention ~activity_team_id ~base_dir ~keeper_name ~team_id ~channel_id
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~text ~files ~mentions_bot
    ~route ~urgency =
  let surface =
    slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts
  in
  let conversation_id = slack_conversation_id ~channel_id in
  let dedupe_key = slack_attention_key ~channel_id ~ts in
  let event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key in
  let item : Keeper_external_attention.item =
    { event_id
    ; dedupe_key
    ; keeper_name
    ; conversation = { conversation_id; surface }
    ; external_message =
        Some { surface; message_id = ts; reply_to_message_id = thread_ts }
    ; source_label = State.channel
    ; actor =
        { actor_id = Some user_id
        ; display_name = user_name
        ; authority = Keeper_chat_store.External
        ; account = None
        }
    ; urgency
    ; content_preview = content
    ; content_ref = None
    ; received_at =
        Unix.gettimeofday ()
        (* NDT-OK: Slack ingress wall-clock timestamp. The value is persisted
           as event evidence and for pending-order projection; it does not
           branch deterministic policy. *)
    ; metadata =
        [ "route", route
        ; "mentions_bot", string_of_bool mentions_bot
        ; "slack_channel_id", channel_id
        ]
        @ metadata_opt "slack_team_id" team_id
        @ metadata_opt "slack_thread_ts" thread_ts
    ; attachments = Some (attention_attachments files)
    }
  in
  record_original_attention ~activity_team_id ~activity_text:text ~base_dir ~channel_id item

(* A person's emoji on a message of this app's bot. It is no message, so
   [external_message] is [None]: the message it names is the Keeper's own,
   and nobody else is to be cited for it. The thread to answer in is kept on
   the surface. *)
let record_reaction_attention ~activity_team_id ~base_dir ~keeper_name ~team_id ~channel_name
    ~root_ts ~user_name ~content ~urgency (reaction : Server_slack_reaction_turn.t) =
  let channel_id = reaction.channel_id in
  let dedupe_key = Server_slack_reaction_turn.attention_key reaction in
  let item : Keeper_external_attention.item =
    { event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key
    ; dedupe_key
    ; keeper_name
    ; conversation =
        { conversation_id = slack_conversation_id ~channel_id
        ; surface =
            slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts:(Some root_ts)
        }
    ; external_message = None
    ; source_label = State.channel
    ; actor =
        { actor_id = Some reaction.user_id
        ; display_name = user_name
        ; authority = Keeper_chat_store.External
        ; account = None
        }
    ; urgency
    ; content_preview = content
    ; content_ref = None
    ; received_at =
        Unix.gettimeofday ()
        (* NDT-OK: Slack ingress wall-clock timestamp, as for a message. *)
    ; metadata =
        [ "route", "triggered"
        ; "mentions_bot", string_of_bool false
        ; "slack_channel_id", channel_id
        ; "slack_thread_ts", root_ts
        ]
        @ metadata_opt "slack_team_id" team_id
    ; attachments = None
    }
  in
  record_original_attention ~activity_team_id ~activity_text:content ~base_dir ~channel_id item

let restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id
    (original : Keeper_external_attention.item) =
  let* source = match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some stored_user, Some message
      when String.equal original.keeper_name keeper_name
        && String.equal original.dedupe_key (slack_attention_key ~channel_id ~ts)
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key original.dedupe_key)
        && original.actor.authority = Keeper_chat_store.External
        && String.equal original.source_label State.channel
        && String.equal original.conversation.conversation_id (slack_conversation_id ~channel_id)
        && String.equal stored_user user_id
        && surface.thread_ts = thread_ts
        && String.equal surface.channel_id channel_id
        && String.equal message.message_id ts
        && Surface_ref.equal message.surface original.conversation.surface
        && (match team_id, surface.team_id with
            | Some expected, Some observed -> String.equal expected observed
            | None, None | Some _, None | None, Some _ -> true) ->
      Ok (surface.team_id, surface.channel_id, surface.thread_ts, stored_user, message.message_id)
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
      | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _),
      (Some _ | None), (Some _ | None) ->
      ingress_refusal "original attention does not identify this Slack source and Keeper"
  in
  let* mentioned = match List.filter (fun (key, _) -> String.equal key "mentions_bot") original.metadata with
    | [(_, "true")] -> Ok true | [(_, "false")] -> Ok false
    | [] | _ :: _ -> ingress_refusal "original Slack attention has no unique boolean mention fact" in
  Ok (source, mentioned)

let finish_ambient_original ~base_dir ~keeper_name ~matched ~conversation ~team_id ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
  let* (original_team, original_channel, original_thread, original_user, original_message), _ =
    restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original in
  let* request_id = Keeper_chat_delivery_identity.Request_id.of_string original.event_id
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* _ = Keeper_chat_store.append_user_message_once
    ~base_dir ~keeper_name ~content:original.content_preview
    ~delivery_key:(Keeper_chat_delivery_identity.Connector_message request_id)
    ~surface:original.conversation.surface
    ~conversation_id:original.conversation.conversation_id ~external_message_id:original_message
    ?sender_workspace_id:sender_team_id
    ~speaker:{Keeper_chat_store.speaker_id=Some original_user;
      speaker_name=original.actor.display_name; speaker_authority=original.actor.authority} ()
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  (* The row keeps the writer's workspace of the event in hand, so a later
     read finds the writer's link or grant. The attention record keeps none,
     so this route names none and a Person Keeper never takes it for its
     owner. *)
  let* channel = slack_continuation ~matched ~conversation ~team_id:original_team
    ~channel_id:original_channel ~thread_ts:original_thread ~user_id:original_user
    ~sender_team_id:None
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* () = Server_connector_attention_delivery.deliver ~base_path:base_dir
    ~keeper_name ~event_id:original.event_id ~channel
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  Slack_observability.record_ambient Slack_observability.Ambient_recorded;
  Ok Gw.Durable_accepted

(* ---------------------------------------------------------------- *)
(* Inbound delivery                                                 *)
(* ---------------------------------------------------------------- *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; matched : State.binding_match
  ; attention_event_id : (Keeper_external_attention.item, string) result
  ; operation_id : string
  ; outcome : (Channel_gate.outbound_message, Channel_gate.gate_error) result
  }

let default_context_cache = Slack_context_cache.create ()

let effective_team_id ~app ~event_team_id ~gateway_team_id =
  match event_team_id with
  | Some _ as id -> id
  | None ->
    (match gateway_team_id with
     | Some _ as id -> id
     | None ->
       (match app with
        | Shared_gateway -> None
        | Keeper_gateway { team_id; _ } ->
          if String.equal (String.trim team_id) "" then None else Some team_id))

let viewing_context_metadata = function
  | [] -> []
  | entities ->
    let formatted =
      String.concat ", " (List.map Gw.format_app_context_entity entities)
    in
    (* Emit both the Slack-specific diagnostic key and the connector-neutral
       [viewing_context] key projected into [surface_context] by
       {!Gate_keeper_backend.accept_connector}. *)
    [ "slack.viewing_context", formatted
    ; "viewing_context", formatted
    ]

let has_viewable_context entities =
  List.exists
    (function
      | Gw.Channel_context _ | Gw.Message_context _ -> true
      | Gw.Other_context _ -> false)
    entities

let suggested_prompts_for_keeper ~keeper_name ~context_entities
    ~current_task_id ~board_interests =
  let first =
    match current_task_id with
    | Some task_id when not (String.equal (String.trim task_id) "") ->
      { Slack_chat_stream.title = "진행 중인 작업 확인"
      ; message =
          Printf.sprintf "%s, 현재 진행 중인 작업(%s) 상태를 요약해줘."
            keeper_name task_id
      }
    | Some _ | None ->
      { Slack_chat_stream.title = "현재 상태 요약"
      ; message =
          Printf.sprintf "%s, 지금 진행 중인 작업과 최근 맥락을 요약해줘."
            keeper_name
      }
  in
  let context_prompt =
    if has_viewable_context context_entities then
      [ { Slack_chat_stream.title = "보고 있는 채널 요약"
        ; message = "지금 보고 있는 채널의 최근 대화를 핵심만 요약해줘."
        }
      ]
    else []
  in
  let interest_prompts =
    board_interests
    |> List.filter_map (fun raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None
      else
        Some
          { Slack_chat_stream.title = Printf.sprintf "%s 현황" trimmed
          ; message =
              Printf.sprintf "%s, %s 관련 최신 현황과 확인할 점을 정리해줘."
                keeper_name trimmed
          })
  in
  let defaults =
    [ { Slack_chat_stream.title = "오늘 우선순위 정리"
      ; message =
          Printf.sprintf "%s, 오늘 우선 처리할 항목을 정리해줘." keeper_name
      }
    ; { Slack_chat_stream.title = "새 작업 요청하기"
      ; message =
          Printf.sprintf "%s, 새 작업을 맡기고 싶어. 어떤 정보가 필요해?"
            keeper_name
      }
    ]
  in
  let rec take n acc = function
    | [] -> List.rev acc
    | _ when n <= 0 -> List.rev acc
    | x :: rest -> take (n - 1) (x :: acc) rest
  in
  let title = Printf.sprintf "%s에게 무엇을 물어볼까요?" keeper_name in
  let prompts =
    take Slack_chat_stream.max_suggested_prompts []
      ((first :: context_prompt) @ interest_prompts @ defaults)
  in
  (title, prompts)

let read_keeper_prompt_hints ~base_dir ~keeper_name =
  let hints_of_meta (meta : Keeper_meta_contract.keeper_meta) =
    ( Option.map Keeper_id.Task_id.to_string meta.current_task_id
    , meta.board_interests )
  in
  match Keeper_registry.get ~base_path:base_dir keeper_name with
  | Some entry -> hints_of_meta entry.meta
  | None ->
    let path =
      Filename.concat
        (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
        (Keeper_runtime_root_entry.keeper_basename ~keeper_name
           Keeper_runtime_root_entry.Metadata)
    in
    (match
       Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_dir path
     with
     | Ok (Some meta) -> hints_of_meta meta
     | Ok None | Error _ -> (None, []))

let schedule_suggested_prompts ~app ?set_suggested_prompts ~ingress ~clock
    ~base_dir ~channel_id ~keeper_name ~context_entities () =
  match gateway_bot_token app with
  | None -> ()
  | Some token ->
    let send =
      match set_suggested_prompts with
      | Some fn -> fn
      | None ->
        fun ~token ~channel_id ~title ~prompts ->
          Slack_chat_stream.set_suggested_prompts ~clock
            ~wait:Slack_chat_stream.Return_at_once ~token ~channel_id ?title
            ~prompts ()
    in
    let lane = Connector_ingress_lane.Keeper_lane keeper_name in
    let event_id =
      Connector_ingress_lane.
        { source = "slack_suggested_prompts"
        ; opaque_id = Printf.sprintf "%s:%s" keeper_name channel_id
        }
    in
    let work () =
      let current_task_id, board_interests =
        read_keeper_prompt_hints ~base_dir ~keeper_name
      in
      let title, prompts =
        suggested_prompts_for_keeper ~keeper_name ~context_entities
          ~current_task_id ~board_interests
      in
      match send ~token ~channel_id ~title:(Some title) ~prompts with
      | Ok () -> ()
      | Error error ->
        Log.Server.debug
          "Slack setSuggestedPrompts best-effort failed keeper=%s channel=%s: %s"
          keeper_name channel_id
          (Format.asprintf "%a" Slack_chat_stream.pp_error error)
    in
    (match Connector_ingress_lane.submit ingress ~lane ~event_id work with
     | Ok () -> ()
     | Error error ->
       Log.Server.debug
         "Slack setSuggestedPrompts handoff skipped keeper=%s channel=%s: %s"
         keeper_name channel_id
         (Connector_ingress_lane.submit_error_to_string error))

(* The files a message carries, as its operation keeps them. The turn
   downloads them when it starts ({!Server_slack_inbound_files}), so the
   3-second acknowledgement reads no bytes. A file with a blank ID is not
   one, and a file Slack named twice is kept once. *)
let slack_file_refs (files : Gw.inbound_file list) =
  List.fold_left
    (fun (seen, refs) (file : Gw.inbound_file) ->
       if String.trim file.if_id = "" || List.mem file.if_id seen then (seen, refs)
       else
         ( file.if_id :: seen
         , Keeper_chat_operation_payload.Slack_file
             (Server_slack_inbound_files.slack_file_of_object file)
           :: refs ))
    ([], []) files
  |> snd
  |> List.rev

let accept_inbound ~app ~bot_user_id ~context_cache ~resolved_binding ~dispatch_for_delivery
    ~base_dir ~team_id ~event_team_id ~channel_id
    ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~written_text ~files ~ts ~mentions_bot
    ~is_app_mention ~conversation ~context_entities =
  record_event_workspace app team_id;
  match resolved_binding with
  | None ->
    (* No binding for this channel — drop quietly. The bot may sit in channels
       it isn't bound to. *)
    Slack_observability.record_inbound_dispatch
      Slack_observability.Dropped_unbound;
    None
  | Some resolution ->
    let keeper_name = resolution.State.keeper_name in
    (* Reply into the triggering message's thread. [thread_ts]=None is a
       top-level message (a known state, not a parse failure); rooting the reply
       thread at the message's own ts is the intended Slack behavior, so the
       default is total, not permissive. sound-partial: allow *)
    let reply_to_thread_ts = Option.value thread_ts ~default:ts in
    let effective_context_entities =
      match context_entities, is_app_mention, conversation with
      | _ :: _, _, _ -> context_entities
      | [], false, Some (Gw.Direct_message | Gw.App_home_messages) ->
        Slack_context_cache.lookup context_cache ~app:(slack_app_of app)
          ~team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
          ~user_id
      | [], true, _
      | ( []
        , false
        , ( None
          | Some
              ( Gw.Public_channel
              | Gw.Private_channel
              | Gw.Group_direct_message ) ) ) ->
        []
    in
    let metadata =
      [ ("conversation_id", slack_conversation_id ~channel_id)
      ; ("external_message_id", ts)
      ; ("slack.channel_id", channel_id)
      ; ("slack.message_ts", ts)
      ]
      @ binding_metadata resolution.State.matched
      @ metadata_opt "slack.team_id" team_id
      @ metadata_opt "slack.thread_ts" thread_ts
      @ viewing_context_metadata effective_context_entities
      @ metadata_bool "slack.mentions_bot" mentions_bot
      @ metadata_bool "slack.is_app_mention" is_app_mention
      (* Connector-neutral key consumed by the gate recorder: the message named
         this channel's bound keeper, so the persisted user line carries an
         explicit mention even when the text has no literal "@name" token. *)
      @ metadata_bool "mentions_bound_keeper" (mentions_bot || is_app_mention)
    in
    let msg : Channel_gate.inbound_message =
      { channel = State.channel
      ; channel_user_id = user_id
        (* The gate contract requires a non-empty display name; [user_id] is a
           valid fallback when Slack omits [user_name] (a known case, mirroring
           the Discord gateway's id fallback). sound-partial: allow *)
      ; channel_user_name = Option.value user_name ~default:user_id
      ; channel_workspace_id = Option.value team_id ~default:""
        (* sound-partial: allow — [team_id]=None means auth.test could not
           resolve the team (a known state, not a parse failure), so the ""
           default at the stringly gate layer is total, not permissive; the
           typed [delivery.workspace_id] carries the explicit absence
           ([None]). *)
      ; keeper_name
      ; content = text
      ; idempotency_key =
          Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id
            ~message:ts
        (* Slack sends both [message] and [app_mention] for an @mention; both
           name the same message, so they become one operation. *)
      ; metadata
      }
    in
    (* [user_name] stays an option from here down. Collapsing it to [user_id]
       and wrapping it back into [Some] would read as "Slack told us this
       person is called U09L0RHPW7P": the value reaches [display_name], the
       durable chat row's [speaker_name], and the pane, where an id sits in the
       place a name goes.

       [display_name] is already [string option], so absence has a place to
       live. Only the gate's [channel_user_name] needs a string, and that one
       keeps its documented fallback. *)
    let urgency =
      match mentions_bot || is_app_mention, conversation with
      | true, _ -> Keeper_external_attention.Mention
      | false, Some Gw.Direct_message -> Keeper_external_attention.Direct_message
      | false, (None | Some (Gw.Public_channel | Gw.Private_channel
                            | Gw.Group_direct_message | Gw.App_home_messages)) ->
        Keeper_external_attention.Ambient
    in
    let channel_name = resolve_channel_name ~base_dir ~app ~keeper_name ~channel_id in
    let attention_event_id =
      record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id
        ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
        ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~text:written_text ~files
        ~mentions_bot:(mentions_bot || is_app_mention) ~route:"triggered"
        ~urgency
    in
    let refused detail = msg.idempotency_key, Error (Channel_gate.Internal detail) in
    let operation_id, outcome =
      match attention_event_id with
      | Error detail -> refused detail
      | Ok original ->
        (match original_route original with
         | Error (Gw.Retryable_refusal detail) -> refused detail
         | Ok Ambient_route -> refused "original Slack event belongs to ambient admission"
         | Ok Triggered_route ->
           match restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original with
           | Error (Gw.Retryable_refusal detail) -> refused detail
           | Ok ((stored_team, stored_channel, _, stored_user, stored_message), stored_mentioned) ->
             let stored_name = original.actor.display_name in
             let stored_channel_name = match original.conversation.surface with
               | Surface_ref.Slack {channel_name;_} -> channel_name
               | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
               | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ -> None in
             let metadata = msg.metadata
               |> List.remove_assoc "slack.team_id"
               |> List.remove_assoc "slack.mentions_bot"
               |> List.remove_assoc "mentions_bound_keeper" in
             (* The turn is admitted under the stored message's name, so the
                request carries that name and the receipt can find the turn. *)
             let msg = { msg with channel_user_id=stored_user;
               channel_user_name=Option.value stored_name ~default:stored_user;
               channel_workspace_id=Option.value stored_team ~default:"";
               idempotency_key=Keeper_fork_dialogue.slack_message_operation ~team:stored_team
                 ~channel:stored_channel ~message:stored_message;
               content=original.content_preview;
               metadata=metadata @ metadata_opt "slack.team_id" stored_team
                 @ metadata_bool "slack.mentions_bot" stored_mentioned
                 @ metadata_bool "mentions_bound_keeper" stored_mentioned } in
             let attachments = slack_file_refs files in
             match slack_delivery ~app ~bot_user_id ~matched:resolution.State.matched ~conversation
               ~is_app_mention ~team_id:stored_team ~channel_id:stored_channel
               ~channel_name:stored_channel_name ~reply_to_thread_ts
               ~user_id:stored_user ~sender_team_id ~ts:stored_message
               ~source_has_attachments:(files <> []) ~attachments with
             | Error detail -> msg.idempotency_key, Error (Channel_gate.Internal detail)
             | Ok delivery ->
               msg.idempotency_key,
               Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg)
    in
    Some
      { channel_id
      ; message_ts = ts
      ; keeper_name
      ; matched = resolution.State.matched
      ; attention_event_id
      ; operation_id
      ; outcome
      }

(* The mark a message gets when its Keeper's queue takes it, as on Discord:
   the turn posts the answer when it runs, so the queue receipt is not text.
   The turn's later states replace it (Server_slack_turn_reactions). *)
let receipt_reaction = Server_slack_turn_reactions.reaction Server_slack_turn_reactions.Received

type reply_failure =
  | Reply_app_unreachable of Slack_app.token_error
  | Reply_not_sent of Slack_rest_client.error

let reply_failure_to_string = function
  | Reply_app_unreachable error -> Slack_app.token_error_to_string error
  | Reply_not_sent error -> Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error error

(* The bot token of the app itself, never another app's: a Keeper whose own
   app is gone or not open has no token for it, and the shared app's token
   does not stand in for it. A Keeper the shared app now speaks for has no
   app of its own running, whether or not the shared token is set. *)
let app_bot_token = function
  | Slack_app.Shared ->
    (match Env_config_slack.connector_state () with
     | Env_config_slack.Disabled -> Error Slack_app.Slack_disabled
     | Env_config_slack.Invalid_configuration detail -> Error (Slack_app.Slack_config_invalid detail)
     | Env_config_slack.Enabled ->
       (match Env_config_slack.bot_token_opt () with
        | Some token -> Ok token
        | None -> Error Slack_app.Shared_token_unset))
  | Slack_app.Keeper_app { keeper_name } ->
    (match Slack_apps.route_token ~keeper_name with
     | Ok (Slack_app.Own_app, token) -> Ok token
     | Ok (Slack_app.Shared_rows, (_ : string)) | Error Slack_app.Shared_token_unset ->
       Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable))
     | Error
         (( Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _ | Slack_app.App_unreachable _
          | Slack_app.Shared_route_missing | Slack_app.Shared_route_unreadable _ ) as error) ->
       Error error)

let send_reply ~app ~clock ~channel_id ~thread_ts ~text =
  match app_bot_token app with
  | Error error -> Error (Reply_app_unreachable error)
  | Ok token ->
    Slack_rest_client.send_message ~clock ~token ~channel_id ~text ~thread_ts ()
    |> Result.map_error (fun error -> Reply_not_sent error)

let send_ephemeral ~app ~clock ~channel_id ~user_id ~thread_ts ~text =
  match app_bot_token app with
  | Error error -> Error (Reply_app_unreachable error)
  | Ok token ->
    Slack_rest_client.post_ephemeral ~clock ~token ~channel_id ~user_id ?thread_ts ~text ()
    |> Result.map_error (fun error -> Reply_not_sent error)

(* The receipt runs on the ingress lane, so the Owner may claim the turn
   before 👀 lands, and the turn's own projection then finds no 👀 to take
   off (Server_slack_turn_reactions). The Owner answers this read in the
   order it claims: a read after the claim sees the turn started, and a
   read before it means the turn's projection comes after 👀 landed. *)
let take_back_receipt_if_started ~clock ~token ~name ~base_dir accepted =
  let { channel_id; message_ts; keeper_name; operation_id; _ } = accepted in
  let started =
    match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Error detail -> Error detail
    | Ok id ->
      Keeper_owner_registry.batch_operations ~base_path:base_dir ~keeper_name id
      |> Result.map_error Keeper_owner_registry.command_error_to_string
      |> Result.map (fun batch ->
        List.exists
          (fun ((operation : Keeper_chat_operation.t), mark) ->
             Keeper_chat_operation.Operation_id.equal operation.operation_id id
             &&
             match mark with
             | Server_slack_turn_reactions.Received -> false
             | Server_slack_turn_reactions.(Working | Answered | Failed | Stopped) -> true)
          (Server_slack_turn_reactions.marks_of_batch batch))
  in
  let taken_back =
    match started with
    | Error detail -> Error detail
    | Ok false -> Ok ()
    | Ok true ->
      Slack_rest_client.remove_reaction ~clock ~token ~channel_id ~timestamp:message_ts ~name ()
      |> Result.map (fun (_ : Slack_rest_client.removal_outcome) -> ())
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match taken_back with
  | Ok () -> ()
  | Error detail ->
    Slack_observability.record_inbound_dispatch Slack_observability.Receipt_reaction_error;
    Log.Server.warn
      "slack receipt reaction not taken back (channel=%s message=%s keeper=%s operation=%s): %s"
      channel_id message_ts keeper_name operation_id detail

(* Runs only after [accepted_receipt] answered [Durable_accepted], so the
   operation is in the Keeper's queue. The gateway's bot token is read here,
   so a missing one fails the way a refused request does: logged and counted
   as a failed receipt. *)
let mark_receipt ~app ~clock ~base_dir accepted =
  let { channel_id; message_ts; keeper_name; operation_id; _ } = accepted in
  let marked =
    match gateway_bot_token app, receipt_reaction with
    | None, _ -> Error "SLACK_BOT_TOKEN is unset or empty"
    | Some _, Error detail -> Error detail
    | Some token, Ok name ->
      Slack_rest_client.add_reaction ~clock ~token ~channel_id ~timestamp:message_ts
        ~name ()
      |> Result.map (fun outcome -> token, name, outcome)
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match marked with
  | Ok (token, name, (Slack_rest_client.Reaction_added | Slack_rest_client.Reaction_already_present)) ->
    Slack_observability.record_inbound_dispatch Slack_observability.Receipt_reacted;
    take_back_receipt_if_started ~clock ~token ~name ~base_dir accepted
  | Error detail ->
    Slack_observability.record_inbound_dispatch
      Slack_observability.Receipt_reaction_error;
    Log.Server.warn
      "slack receipt reaction failed (channel=%s message=%s keeper=%s operation=%s): %s"
      channel_id message_ts keeper_name operation_id detail

let accept_event ~app ~bot_user_id ~context_cache ~resolved_binding ~dispatch_for_delivery
    ~base_dir ~team_id (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts; user_id; user_name; text; ts; mentions_bot
      ; bot_id; files; conversation; team_id = event_team_id; parent_user_id = _
      ; mentioned_user_ids = _; context_entities; sender_team_id } -> (
    (* Files posted with no message arrive with [text] empty; the files are
       then the whole message. Both lanes compose the same body. *)
    let written_text = text in
    let text = Gw.text_with_files ~text ~files in
    match bot_id with
    | Some _ ->
      (* Bot/app author — skip to avoid connector loops (a bot replying to a
         bot, including itself under the [All] policy). The loop guard lives
         here, where the outbound side is known, not in the pure FSM. *)
      Slack_observability.record_gateway_event ~route:Slack_observability.Control
        Slack_observability.Ignored;
      None
    | None ->
      Slack_observability.record_gateway_event
        ~route:Slack_observability.Triggered Slack_observability.Message_create;
      accept_inbound ~app ~bot_user_id ~context_cache ~resolved_binding ~dispatch_for_delivery
        ~base_dir ~team_id ~event_team_id ~channel_id
        ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~written_text ~files ~ts
        ~mentions_bot ~is_app_mention:false ~conversation ~context_entities)
  | Gw.App_mention { bot_id = Some _; _ } ->
    (* The same loop guard: an app's answer may mention whoever asked, so two
       apps could otherwise go on answering each other. *)
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None
  | Gw.App_mention
      { channel_id; thread_ts; user_id; text; ts; bot_id = None; files; team_id = event_team_id
      ; sender_team_id } ->
    let written_text = text in
    let text = Gw.text_with_files ~text ~files in
    Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
      Slack_observability.App_mention;
    accept_inbound ~app ~bot_user_id ~context_cache ~resolved_binding ~dispatch_for_delivery
      ~base_dir ~team_id ~event_team_id ~channel_id
      ~thread_ts ~user_id ~sender_team_id ~user_name:None ~text ~written_text ~files ~ts
      ~mentions_bot:true
      ~is_app_mention:true
      ~conversation:None ~context_entities:[]
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ ->
    (* [submit_event] handles these directly: a reaction by [submit_reaction],
       and none of the others starts a turn. *)
    None
  | Gw.Ignored_event _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None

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

let resolve_event_identity ?user_directory (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = resolved_user_name ?user_directory ~user_id user_name }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev

(* Text rendering (issues #28376, #28401): Slack's wire text becomes what a
   person reads in Slack before it reaches keeper prompts and durable
   transcripts: [<@U…>] becomes [@label], links become Markdown links, and
   [&lt;] becomes [<] ({!Slack_wire_text.render}). It waits for the channel
   binding because one mention cannot be named without it: the bot's own.
   One Slack app serves every bound channel, so the bot's mention means the
   Keeper this channel is bound to and is written as that Keeper's name. Runs
   after [decode_event], so [mentions_bot] was already detected on the raw
   wire text. Without a directory (no bot token) a mention is named only by
   the label Slack wrote into it. *)
let render_text ~app ?user_directory ?bot_user_id ~keeper_name text =
  (* A channel mention Slack left unlabelled is named by the channels this
     app's bot is in, never another app's (RFC
     a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D4),
     and through the shared app only by this Keeper's channels (RFC
     the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D3). *)
  let channel ~channel_id =
    Keeper_slack_channel_names.recall ~reader:(name_reader app ~keeper_name) ~channel_id
  in
  match user_directory with
  | None -> Slack_wire_text.render ~user:(fun ~user_id:_ ~label -> label) ~channel text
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
      ~channel text

let render_event_text ~app ?user_directory ?bot_user_id ~keeper_name
    (ev : Gw.slack_event) =
  let rewrite = render_text ~app ?user_directory ?bot_user_id ~keeper_name in
  match ev with
  | Gw.Message_create ({ text; _ } as message) ->
    Gw.Message_create { message with text = rewrite text }
  | Gw.App_mention ({ text; _ } as mention) ->
    Gw.App_mention { mention with text = rewrite text }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ev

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

let remember_resolved_names ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = remembered_user_name ~base_dir ~user_id user_name }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev

let operation_receipt ~keeper_name ~operation_id
    (outcome : (Channel_gate.outbound_message, Channel_gate.gate_error) result) =
  match outcome with
  | Error error ->
    (match error with
     | Channel_gate.Validation Gate_protocol.Empty_content ->
       Ok (Gw.Intentionally_ignored Gw.Empty_message)
     | Channel_gate.Validation (Gate_protocol.Content_too_long _) ->
       Ok (Gw.Intentionally_ignored Gw.Oversized_message)
     | Channel_gate.Validation (Gate_protocol.Empty_keeper_name
         | Gate_protocol.Empty_channel_user_id | Gate_protocol.Empty_idempotency_key)
     | Channel_gate.Keeper_error _ | Channel_gate.Dispatch_unavailable | Channel_gate.Internal _ ->
       ingress_refusal (Channel_gate.gate_error_to_string error))
  | Ok { message_request = None; _ } ->
    ingress_refusal "connector dispatch returned no durable operation receipt"
  | Ok { message_request = Some request; _ } ->
    if not (String.equal request.request_id operation_id
      && String.equal request.destination_type "keeper"
      && String.equal request.destination_id keeper_name
      && String.equal request.channel State.channel) then
      ingress_refusal "connector operation receipt does not identify its original event and Keeper"
    else
      match request.status with
      | Gate_protocol.Accepted | Gate_protocol.Queued | Gate_protocol.Running
      | Gate_protocol.Done | Gate_protocol.Failed | Gate_protocol.Cancelled -> Ok Gw.Durable_accepted
      | Gate_protocol.Acceptance_uncertain | Gate_protocol.Lost ->
        ingress_refusal "connector operation acceptance is unconfirmed"

let accepted_receipt (accepted : accepted_inbound) =
  let* _ = accepted.attention_event_id |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  operation_receipt ~keeper_name:accepted.keeper_name ~operation_id:accepted.operation_id
    accepted.outcome

(* A person pressed the stop button of an agent session (RFC
   a-slack-app-is-one-keepers-agent §3.3). The session's Keeper is found as a
   message's would be, by the channel's row, else by the direct-messages row
   of the workspace the wrapper names. The stop itself reaches only that
   Keeper's work whose source answers this thread. A store that cannot answer
   withholds the ACK so Slack sends the stop again. *)
let stop_agent_session ~app ~base_dir ~channel_id ~thread_ts ~pressed_at ~event_team_id =
  match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
  | Error reason ->
    let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
    Log.Server.error "Slack session stop binding unavailable channel=%s thread=%s: %s"
      channel_id thread_ts detail;
    ingress_refusal detail
  | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution) ->
    (match
       Server_slack_session_stop.stop ~base_path:base_dir
         ~keeper_name:resolution.State.keeper_name ~channel_id ~thread_ts ~pressed_at
     with
     | Error detail ->
       Log.Server.error "Slack session stop failed keeper=%s channel=%s thread=%s: %s"
         resolution.State.keeper_name channel_id thread_ts detail;
       ingress_refusal detail
     | Ok { Server_slack_session_stop.interrupted; cancelled } ->
       Log.Server.info
         "Slack session stopped keeper=%s channel=%s thread=%s interrupted=%b cancelled=%d"
         resolution.State.keeper_name channel_id thread_ts interrupted cancelled;
       Ok Gw.Durable_accepted)

(* A triggered row in a thread makes the Keeper a member of it (RFC
   a-keeper-has-its-own-slack-app §3.5): later replies there are turns too. *)
let remember_joined_thread ~base_dir ~keeper_name (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create { channel_id; thread_ts; ts; _ } | Gw.App_mention { channel_id; thread_ts; ts; _ } ->
    Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name
      { channel_id; root_ts = Option.value thread_ts ~default:ts }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ()

let default_edit_message ~app ~clock ~channel_id ~ts ~text ~blocks =
  match gateway_bot_token app with
  | None -> Error "SLACK_BOT_TOKEN is unset or empty"
  | Some token ->
    Slack_rest_client.edit_message ~clock ~token ~channel_id ~ts ~text ~blocks ()
    |> Result.map_error
         (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let default_post_ephemeral ~app ~clock ~channel_id ~user_id ?thread_ts ~text () =
  match gateway_bot_token app with
  | None -> Error "SLACK_BOT_TOKEN is unset or empty"
  | Some token ->
    Slack_rest_client.post_ephemeral ~clock ~token ~channel_id ~user_id
      ?thread_ts ~text ()
    |> Result.map_error
         (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let tool_approval_decision_of_slack = function
  | Slack_tool_approval.Approve -> Keeper_tool_approval_registry.Approve
  | Slack_tool_approval.Deny -> Keeper_tool_approval_registry.Deny

let tool_approval_outcome_label = function
  | Slack_tool_approval.Approve -> "승인됨"
  | Slack_tool_approval.Deny -> "거절됨"

let tool_approval_late_outcome_label = function
  | Slack_tool_approval.Approve -> "만료 후 승인 기록됨 (재시도 시 1회 적용)"
  | Slack_tool_approval.Deny -> "만료 후 거절 기록됨 (재시도 시 1회 적용)"

(* Handle an interactive Approve/Deny tool-approval button click from Slack.
   Security & authority contract:
   1. The click must arrive on the Slack app that owns [keeper_name] (dedicated
      [Keeper_gateway] for that keeper, or [Shared_gateway] bound to that
      keeper's channel/DM while the keeper has [Shared_rows]).
   2. The clicked [(keeper_name, approval_id, channel_id, message_ts)] must
      match an active or recently timed-out prompt MASC actually posted into
      Slack (blocks forged button payloads and arbitrary message overwrites).
   3. Clicking [user_id] must pass {!Slack_tool_approval.authorize_actor}:
      an Operator Keeper ([operator_keeper_authorized = true], blocking
      Person Keepers), AND a [presser] whose Slack link names a masc person
      who may change the Keeper, or, where links are not in force (a test
      with operator access), an explicitly configured [User_only] Slack
      operator. Other Slack users
      can never self-approve held tool calls; they receive an ephemeral
      refusal while any shared prompt remains untouched. *)
let handle_tool_approval_action ~app ~ingress ~clock ~base_dir
    ~approval_registry ~approval_late_store ~trigger_policy ~presser
    ~operator_keeper_authorized ~edit_message ~post_ephemeral ~channel_id
    ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision
    ~event_team_id =
  Slack_observability.record_gateway_event ~route:Slack_observability.Control
    Slack_observability.Tool_approval_answered;
  let schedule_slack_ui ~opaque_id run =
    let lane = Connector_ingress_lane.Keeper_lane keeper_name in
    let event_id =
      Connector_ingress_lane.{ source = "slack_tool_approval"; opaque_id }
    in
    match Connector_ingress_lane.submit ingress ~lane ~event_id run with
    | Ok () -> ()
    | Error error ->
      Log.Server.warn
        "Slack tool approval UI update handoff failed keeper=%s approval_id=%s: %s"
        keeper_name approval_id
        (Connector_ingress_lane.submit_error_to_string error)
  in
  let send_ephemeral ~reply_thread_ts ~text =
    schedule_slack_ui ~opaque_id:(approval_id ^ ":ephemeral") (fun () ->
      match
        post_ephemeral ~channel_id ~user_id ?thread_ts:reply_thread_ts ~text ()
      with
      | Ok () -> ()
      | Error detail ->
        Log.Server.warn
          "Slack tool approval ephemeral notice failed keeper=%s approval_id=%s channel=%s: %s"
          keeper_name approval_id channel_id detail)
  in
  let only_user_id =
    match trigger_policy with
    | Gw.User_only id -> Some id
    | Gw.Mention_only | Gw.Mention_or_thread | Gw.All -> None
  in
  let expired_notice = "이미 처리되었거나 만료된 도구 승인 요청입니다." in
  let now = Eio.Time.now clock in
  match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
  | Error reason ->
    let detail =
      Channel_gate_binding_store.binding_store_error_to_string reason
    in
    Log.Server.error
      "Slack tool approval binding unavailable channel=%s approval_id=%s: %s"
      channel_id approval_id detail;
    ingress_refusal detail
  | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) ->
    drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution)
    when not (String.equal resolution.State.keeper_name keeper_name) ->
    Log.Server.warn
      "Slack tool approval rejected: payload names keeper=%s but channel=%s belongs to %s"
      keeper_name channel_id resolution.State.keeper_name;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Ok (Chosen _) ->
    (match Slack_tool_approval.find_prompt ~now ~approval_id with
     | None ->
       Log.Server.info
         "Slack tool approval ignored: no active prompt keeper=%s approval_id=%s channel=%s"
         keeper_name approval_id channel_id;
       let notice =
         match
           Slack_tool_approval.authorize_actor ~presser ~only_user_id
             ~operator_keeper_authorized ~clicking_user_id:user_id
         with
         | Slack_tool_approval.Unauthorized refusal ->
           Server_slack_sender_gate.approval_refusal_notice refusal
         | Slack_tool_approval.Authorized -> expired_notice
       in
       send_ephemeral ~reply_thread_ts:thread_ts ~text:notice;
       Ok (Gw.Intentionally_ignored Gw.Observational_event)
     | Some prompt ->
       let message_ts_matches =
         match prompt.message_ts with
         | Some expected_ts -> String.equal expected_ts message_ts
         | None -> false
       in
       let thread_ts_matches =
         match prompt.thread_ts, thread_ts with
         | Some expected, Some actual -> String.equal expected actual
         | Some _, None | None, (Some _ | None) -> true
       in
       if
         not
           (String.equal prompt.keeper_name keeper_name
            && String.equal prompt.channel_id channel_id
            && message_ts_matches
            && thread_ts_matches)
       then (
         Log.Server.warn
           "Slack tool approval rejected: click coordinates mismatch registered prompt keeper=%s approval_id=%s channel=%s message_ts=%s"
           keeper_name approval_id channel_id message_ts;
         Ok (Gw.Intentionally_ignored Gw.Observational_event))
       else
         let reply_thread_ts =
           match thread_ts with
           | Some _ as ts -> ts
           | None -> prompt.thread_ts
         in
         match
           Slack_tool_approval.authorize_actor ~presser ~only_user_id
             ~operator_keeper_authorized ~clicking_user_id:user_id
         with
         | Slack_tool_approval.Unauthorized refusal ->
           Log.Server.warn
             "Slack tool approval unauthorized keeper=%s approval_id=%s user=%s channel=%s: %s"
             keeper_name approval_id user_id channel_id
             (Slack_tool_approval.refusal_to_string refusal);
           send_ephemeral ~reply_thread_ts
             ~text:(Server_slack_sender_gate.approval_refusal_notice refusal);
           Ok (Gw.Intentionally_ignored Gw.Observational_event)
         | Slack_tool_approval.Authorized ->
           let registry_decision = tool_approval_decision_of_slack decision in
           let schedule_update ~opaque_suffix ~outcome_label ~actor =
             let blocks =
               Slack_tool_approval.settled_blocks
                 ~tool_call_name:prompt.tool_call_name ~outcome_label ~actor
             in
             let text =
               Slack_tool_approval.settled_fallback_text
                 ~tool_call_name:prompt.tool_call_name ~outcome_label ~actor
             in
             schedule_slack_ui ~opaque_id:(approval_id ^ opaque_suffix) (fun () ->
               match edit_message ~channel_id ~ts:message_ts ~text ~blocks with
               | Ok () -> ()
               | Error detail ->
                 Log.Server.warn
                   "Slack tool approval chat.update failed keeper=%s approval_id=%s channel=%s: %s"
                   keeper_name approval_id channel_id detail)
           in
           let try_remember_late () =
             match
               Keeper_late_approval.remember_late
                 approval_late_store
                 ~now
                 ~base_path:base_dir
                 ~keeper_name
                 ~tool_call_id:prompt.tool_call_id
                 ~approval_id
                 ~actor:("slack:" ^ user_id)
                 registry_decision
                 ()
             with
             | Keeper_late_approval.Remembered _ -> true
             | Keeper_late_approval.No_matching_ask -> false
           in
           (match prompt.settlement with
            | Slack_tool_approval.Settled_via_slack _ ->
              Log.Server.info
                "Slack tool approval already settled via Slack keeper=%s approval_id=%s user=%s"
                keeper_name approval_id user_id;
              send_ephemeral ~reply_thread_ts ~text:expired_notice;
              Ok (Gw.Intentionally_ignored Gw.Observational_event)
            | Slack_tool_approval.Timed_out_pending_late _ ->
              if
                Slack_tool_approval.claim_late_settlement ~now ~approval_id
                && try_remember_late ()
              then (
                let outcome_label = tool_approval_late_outcome_label decision in
                Log.Server.info
                  "Slack late tool approval remembered keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                  keeper_name prompt.tool_call_name approval_id
                  (Slack_tool_approval.decision_to_string decision)
                  user_id;
                schedule_update ~opaque_suffix:":late_update" ~outcome_label
                  ~actor:(Some user_id);
                Ok Gw.Durable_accepted)
              else (
                Log.Server.info
                  "Slack late tool approval expired or already consumed keeper=%s approval_id=%s user=%s"
                  keeper_name approval_id user_id;
                send_ephemeral ~reply_thread_ts ~text:expired_notice;
                Ok (Gw.Intentionally_ignored Gw.Observational_event))
            | Slack_tool_approval.Open ->
              let outcome_label = tool_approval_outcome_label decision in
              (* Claim exclusive [chat.update] ownership BEFORE calling
                 [Keeper_tool_approval_registry.settle] so {!Keeper_chat_slack}
                 never races to issue a duplicate update or erase [<@USER>]. *)
              if
                not
                  (Slack_tool_approval.claim_slack_settlement ~approval_id
                     ~actor:user_id ~outcome_label)
              then (
                send_ephemeral ~reply_thread_ts ~text:expired_notice;
                Ok (Gw.Intentionally_ignored Gw.Observational_event))
              else
                let settled =
                  Keeper_tool_approval_registry.settle
                    ~base_path:base_dir
                    approval_registry
                    ~keeper_name
                    ~tool_call_id:prompt.tool_call_id
                    ~approval_id
                    registry_decision
                in
                if settled then (
                  Log.Server.info
                    "Slack tool approval settled keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                    keeper_name prompt.tool_call_name approval_id
                    (Slack_tool_approval.decision_to_string decision)
                    user_id;
                  schedule_update ~opaque_suffix:":update" ~outcome_label
                    ~actor:(Some user_id);
                  Ok Gw.Durable_accepted)
                else if try_remember_late () then (
                  let late_label = tool_approval_late_outcome_label decision in
                  Slack_tool_approval.update_slack_settlement ~approval_id
                    ~actor:user_id ~outcome_label:late_label;
                  Log.Server.info
                    "Slack late tool approval remembered keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                    keeper_name prompt.tool_call_name approval_id
                    (Slack_tool_approval.decision_to_string decision)
                    user_id;
                  schedule_update ~opaque_suffix:":late_update"
                    ~outcome_label:late_label ~actor:(Some user_id);
                  Ok Gw.Durable_accepted)
                else (
                  Slack_tool_approval.remove_prompt ~approval_id;
                  Log.Server.info
                    "Slack tool approval already settled or expired keeper=%s approval_id=%s user=%s"
                    keeper_name approval_id user_id;
                  schedule_update ~opaque_suffix:":stale_update"
                    ~outcome_label:"이미 처리됨 / 만료됨" ~actor:None;
                  send_ephemeral ~reply_thread_ts ~text:expired_notice;
                  Ok (Gw.Intentionally_ignored Gw.Observational_event))))

(* The ephemeral a writer the sender gate turns away is told, posted on the
   Keeper's lane like every other notice of the gateway. *)
(* Who opened the app's Messages tab, as the sender gate judged them. *)
type home_opener =
  | Opener_admitted of string  (** The Keeper the tab's channel is bound to. *)
  | Opener_turned_away
  | Opener_without_keeper  (** No Keeper is bound, so no prompt names one. *)

let tell_sender ~ingress ~post_ephemeral ~keeper_name ~channel_id ~thread_ts ~event_id ~user_id
    text =
  let run () =
    match post_ephemeral ~channel_id ~user_id ?thread_ts ~text () with
    | Ok () -> ()
    | Error detail ->
      Log.Server.warn "Slack sender notice failed keeper=%s channel=%s event=%s: %s"
        keeper_name channel_id event_id detail
  in
  match
    Connector_ingress_lane.submit ingress
      ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
      ~event_id:{ Connector_ingress_lane.source = "slack_sender_gate"; opaque_id = event_id }
      run
  with
  | Ok () -> ()
  | Error error ->
    Log.Server.warn "Slack sender notice handoff failed keeper=%s event=%s: %s"
      keeper_name event_id (Connector_ingress_lane.submit_error_to_string error)

(* ---------------------------------------------------------------- *)
(* Slack guests (RFC a-keeper-answers-its-slack-guests §3.1, §3.2)   *)
(* ---------------------------------------------------------------- *)

type guest_runner =
  | Not_running
  | Running of (engine_name:string -> unit)

let guest_runner : guest_runner Atomic.t = Atomic.make Not_running

(* Where a message was written, for a guest grant of a channel. A direct
   message and the app's Messages tab are both a person's one-to-one
   conversation with the app, and name no channel a grant could hold. *)
let guest_place ~app ~conversation ~event_team_id ~gateway_team_id ~channel_id =
  match conversation with
  | Some (Gw.Direct_message | Gw.App_home_messages) -> Slack_sender_access.Direct_message
  | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) | None ->
    Slack_sender_access.Channel
      { team_id = effective_team_id ~app ~event_team_id ~gateway_team_id; channel_id }

(* The [received] row of an admitted guest's message. The event id is the
   one the Keeper's attention record would give the same message, so the
   [message] and [app_mention] events of one mention are one row. A
   channel message is its guest's conversation in its thread, whose root
   is the message itself when it opens one (the Keeper answers in that
   thread); a direct message, and a message in the app's Messages tab, is
   the conversation of its channel (RFC a-keeper-answers-its-slack-guests
   §3.5). *)
let guest_received ~app ~keeper_name ~grant_id ~conversation ~team_id ~channel_id ~thread_ts ~ts
    ~user_id ~sender_team_id ~text =
  let module Line = Keeper_slack_guest_inbox_line in
  let module Conversation = Keeper_slack_guest_conversation in
  let* event_id =
    Line.Event_id.of_string
      (Keeper_external_attention.event_id_of_dedupe_key (slack_attention_key ~channel_id ~ts))
  in
  let* message_ts = Line.Ts.of_string ts in
  let* sender =
    match sender_team_id with
    | None -> Error "the event names no workspace of the guest"
    | Some team ->
      (match Authz_types.Slack_team_id.of_string team, Authz_types.Slack_user_id.of_string user_id with
       | Ok team, Ok user -> Ok { Conversation.team; user }
       | Error error, (Ok (_ : Authz_types.Slack_user_id.t) | Error (_ : Authz_id.error))
       | Ok (_ : Authz_types.Slack_team_id.t), Error error -> Error (Authz_id.error_to_string error))
  in
  let* thread, dm_thread =
    match conversation, thread_ts with
    | Some Gw.Direct_message, None -> Ok (Conversation.Direct_message, None)
    | Some Gw.Direct_message, Some root ->
      let* root = Line.Ts.of_string root in
      Ok (Conversation.Direct_message, Some (Line.Direct_reply root))
    | Some Gw.App_home_messages, root ->
      let* root = Line.Ts.of_string (Option.value root ~default:ts) in
      Ok (Conversation.Direct_message, Some (Line.Messages_tab root))
    | (Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) | None), root ->
      Ok (Conversation.Thread (Option.value root ~default:ts), None)
  in
  let* conversation =
    match team_id with
    | None -> Error "no workspace names the channel"
    | Some team_id ->
      Conversation.key ~engine_name:keeper_name ~team_id ~channel_id ~thread ~sender
      |> Result.map_error Conversation.key_error_to_string
  in
  Ok
    { Line.event_id
    ; app = slack_app_of app
    ; conversation
    ; grant_id
    ; text
    ; ts = message_ts
    ; dm_thread
    }

(* A guest called the Keeper in this thread: the guest inbox has a
   [received] row of it. Asked only for a guest's reply, so an inbox that
   does not load holds back only that guest's message. A workspace or a
   channel id that is not Slack's names no such thread. *)
let guest_joined_thread ~base_dir ~keeper_name ~team_id ~channel_id ~root_ts =
  match team_id with
  | None -> Ok false
  | Some team ->
    (match
       Authz_types.Slack_team_id.of_string team, Authz_types.Slack_channel_id.of_string channel_id
     with
     | Error (_ : Authz_id.error), (Ok (_ : Authz_types.Slack_channel_id.t) | Error (_ : Authz_id.error))
     | Ok (_ : Authz_types.Slack_team_id.t), Error (_ : Authz_id.error) -> Ok false
     | Ok team_id, Ok channel_id ->
       (match Keeper_slack_guest_inbox.load ~base_path:base_dir ~engine_name:keeper_name with
        | Error error -> ingress_refusal (Keeper_slack_guest_inbox.error_to_string error)
        | Ok inbox ->
          Ok (Keeper_slack_guest_inbox.joined_thread inbox ~team_id ~channel_id ~thread_ts:root_ts)))

(* An admitted guest's message goes to the Keeper's guest inbox, not to its
   attention record or its chat queue, and Slack is ACKed only once the row
   is written. A message with no text is not written: the guest is told
   that only text is answered. A message longer than a connector message
   may be is not written either, and nothing is told, as on the owner's
   turn path. What the guest is told is a guest notice, through the
   gate's [tell]. *)
let receive_guest ~app ~base_dir ~tell ~user_directory ~bot_user_id ~keeper_name ~grant_id
    ~conversation ~event_team_id ~gateway_team_id ~channel_id ~thread_ts ~ts ~user_id
    ~sender_team_id ~text =
  let tell notice = tell (Server_slack_guest_notice.text notice) in
  let grant = Authz_types.Slack_guest_grant_id.to_string grant_id in
  let text = render_text ~app ?user_directory ?bot_user_id ~keeper_name text in
  (* The walk makes its user message with [turn], which refuses a blank
     text; such a message would only ever fail there. *)
  match Keeper_slack_guest_conversation.turn ~text ~ts with
  | Error Keeper_slack_guest_conversation.Blank_text ->
    Log.Server.info
      "Slack guest message without text not kept keeper=%s channel=%s event=%s grant=%s"
      keeper_name channel_id ts grant;
    tell Server_slack_guest_notice.No_text;
    Ok (Gw.Intentionally_ignored Gw.Empty_message)
  | Ok (_ : Keeper_slack_guest_conversation.turn) ->
    if String.length text > Channel_gate.max_content_length () then begin
      Log.Server.info
        "Slack guest message over the content limit not kept keeper=%s channel=%s event=%s grant=%s bytes=%d"
        keeper_name channel_id ts grant (String.length text);
      Ok (Gw.Intentionally_ignored Gw.Oversized_message)
    end
    else
      let written =
        let* received =
          guest_received ~app ~keeper_name ~grant_id ~conversation
            ~team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id)
            ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id ~text
        in
        let* inbox =
          Keeper_slack_guest_inbox.load ~base_path:base_dir ~engine_name:keeper_name
          |> Result.map_error Keeper_slack_guest_inbox.error_to_string
        in
        Keeper_slack_guest_inbox.receive inbox received
        |> Result.map_error Keeper_slack_guest_inbox.error_to_string
      in
      (match written with
       | Error detail ->
         Log.Server.error "Slack guest message not kept keeper=%s channel=%s event=%s grant=%s: %s"
           keeper_name channel_id ts grant detail;
         ingress_refusal detail
       | Ok receipt ->
         (match receipt with
          | Keeper_slack_guest_inbox.Received_new ->
            Log.Server.info "Slack guest message kept keeper=%s channel=%s event=%s grant=%s"
              keeper_name channel_id ts grant
          | Keeper_slack_guest_inbox.Duplicate ->
            Log.Server.info
              "Slack guest message already kept keeper=%s channel=%s event=%s grant=%s"
              keeper_name channel_id ts grant);
         (match Atomic.get guest_runner, receipt with
          | Running wake, (Keeper_slack_guest_inbox.Received_new | Keeper_slack_guest_inbox.Duplicate) ->
            (* A duplicate wakes the runner too: the write that kept the row
               may have failed after the row landed, or its wake may have
               raised, and a wake only asks the runner to look again. *)
            wake ~engine_name:keeper_name
          | Not_running, Keeper_slack_guest_inbox.Received_new ->
            (* The row waits for the next runner start, which drains it.
               Slack is ACKed all the same: refused, it sends the event
               again only a few times, and a runner that did not start
               stays down until the server starts again. *)
            Log.Server.warn
              "Slack guest message kept with no guest runner running keeper=%s channel=%s event=%s grant=%s"
              keeper_name channel_id ts grant;
            tell Server_slack_guest_notice.Cannot_answer
          | Not_running, Keeper_slack_guest_inbox.Duplicate ->
            (* The [message] and [app_mention] events of one mention are one
               row: the guest was told on the first. *)
            ());
         Ok Gw.Durable_accepted)

let binding_unavailable ~channel_id ~event_id reason =
  Slack_observability.record_inbound_dispatch Slack_observability.Gate_error;
  let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
  Log.Server.error "Slack ingress binding unavailable channel=%s event=%s: %s" channel_id event_id
    detail;
  ingress_refusal detail

(* A reaction the Keeper is to be asked about, with everything read from
   Slack for it. *)
type admitted_reaction =
  { resolution : State.keeper_binding_resolution
  ; conversation : Gw.conversation_kind option
  ; info : Slack_rest_client.user_info_ok
  ; reactor_team_id : string
  ; root_ts : string
  ; content : string
  ; channel_name : string option
  }

type judged_reaction =
  | Settled of Gw.ingress_receipt  (* ACKed, and no turn *)
  | Admitted_reaction of admitted_reaction

let default_reaction_reads ~app ~clock : Server_slack_reaction_turn.reads =
  let ask request =
    match gateway_bot_token app with
    | None -> Error "SLACK_BOT_TOKEN is unset or empty"
    | Some token ->
      Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_error) (request token)
  in
  { channel =
      (fun ~channel_id ->
        ask (fun token -> Slack_rest_client.conversations_info ~clock ~token ~channel_id ()))
  ; message =
      (fun ~channel_id ~ts ->
        ask (fun token -> Slack_rest_client.thread_message_at ~clock ~token ~channel_id ~ts ()))
  }

(* Whose Keeper it is, who reacted, and where and on what. The event names
   neither the reactor's workspace nor the thread, so Slack is asked. Nothing
   of the reaction is kept yet. A read that fails refuses the event, so
   Slack sends it again. *)
let judge_reaction ~app ~team_id ~user_directory ~bot_user_id ~base_dir ~conversation
    ~event_team_id ~(reads : Server_slack_reaction_turn.reads)
    (reaction : Server_slack_reaction_turn.t) =
  let { Server_slack_reaction_turn.channel_id; message_ts; user_id; emoji = _; event_ts } =
    reaction
  in
  let ignored reason = Ok (Settled (Gw.Intentionally_ignored reason)) in
  let settled receipt = Result.map (fun receipt -> Settled receipt) receipt in
  let from_slack what answer =
    Result.map_error
      (fun detail ->
         Gw.Retryable_refusal
           (Printf.sprintf "reaction channel=%s message=%s: %s: %s" channel_id message_ts what
              detail))
      answer
  in
  let* conversation =
    match conversation with
    | Some (_ : Gw.conversation_kind) -> Ok conversation
    | None ->
      let* (channel : Slack_rest_client.conversation_info_ok) =
        from_slack "conversations.info" (reads.channel ~channel_id)
      in
      (match channel.is_im with
       | Some true -> Ok (Some Gw.Direct_message)
       | Some false | None -> Ok None)
  in
  match choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id, user_directory with
  | Error reason, _ -> settled (binding_unavailable ~channel_id ~event_id:event_ts reason)
  | Ok No_row, _ ->
    Slack_observability.record_inbound_dispatch Slack_observability.Dropped_unbound;
    ignored Gw.Unbound_channel
  | Ok (Row_names_own_app_keeper resolution), _ ->
    settled (drop_row_for_own_app_keeper resolution)
  | Ok (Chosen _), None ->
    (* No bot token: nothing can say who reacted. *)
    ignored Gw.Sender_unjudged
  | Ok (Chosen resolution), Some directory ->
    let keeper_name = resolution.State.keeper_name in
    let* info =
      from_slack "users.info"
        (Slack_user_directory.user_info directory ~user_id
         |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_error))
    in
    (match Slack_user_kind.of_user_info info with
     | Slack_user_kind.Bot -> ignored Gw.Bot_echo
     | Slack_user_kind.Unknown ->
       Log.Server.warn
         "Slack reaction dropped: users.info left out is_bot or team_id channel=%s user=%s"
         channel_id user_id;
       ignored Gw.Sender_unjudged
     | Slack_user_kind.Person { team_id = reactor_team_id } ->
       (* The path that takes no guest and tells nothing: the guest inbox
          holds messages, and a notice for an emoji is noise. *)
       (match
          Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:None
            ~keeper_name ~channel_id ~event_id:event_ts ~user_id
            ~sender_team_id:(Some reactor_team_id)
            ~place:
              (guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
        with
        | Server_slack_sender_gate.Turned_away { receipt; notice = _ } -> settled receipt
        | Server_slack_sender_gate.Admitted ->
          let* page =
            from_slack "conversations.replies" (reads.message ~channel_id ~ts:message_ts)
          in
          (match Server_slack_reaction_turn.place ~message_ts page with
           | None ->
             (* Slack has no such message now: nothing to answer under. *)
             ignored Gw.Observational_event
           | Some { Server_slack_reaction_turn.root_ts; text } ->
             let message_text =
               Option.map (render_text ~app ?user_directory ?bot_user_id ~keeper_name) text
             in
             Ok
               (Admitted_reaction
                  { resolution
                  ; conversation
                  ; info
                  ; reactor_team_id
                  ; root_ts
                  ; content = Server_slack_reaction_turn.content reaction ~message_text
                  ; channel_name =
                      (match conversation with
                       | Some Gw.Direct_message -> None (* Slack names none. *)
                       | None
                       | Some
                           ( Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message
                           | Gw.App_home_messages ) ->
                         resolve_channel_name ~base_dir ~app ~keeper_name ~channel_id)
                  }))))

(* Records the reaction and hands it to the Keeper's queue. An event Slack
   sends again gives the first row back, so its operation has the same id,
   text and thread, and the queue takes it once. No turn mark is placed: the
   message is the Keeper's own, and without [external_message_id] neither the
   receipt nor the turn's later states have one to mark. *)
let accept_reaction ~app ~team_id ~dispatch_for_delivery ~base_dir ~event_team_id
    (admitted : admitted_reaction) (reaction : Server_slack_reaction_turn.t) =
  let { State.keeper_name; matched; _ } = admitted.resolution in
  let { Server_slack_reaction_turn.channel_id; user_id; _ } = reaction in
  let conversation = admitted.conversation in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  record_event_workspace app team_id;
  let user_name =
    remembered_user_name ~base_dir ~user_id
      (Slack_user_directory.label_of_user_info admitted.info)
  in
  let urgency =
    match conversation with
    | Some Gw.Direct_message -> Keeper_external_attention.Direct_message
    | None
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message | Gw.App_home_messages)
      -> Keeper_external_attention.Mention
  in
  let* (original : Keeper_external_attention.item) =
    record_reaction_attention ~base_dir ~keeper_name ~team_id
      ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
      ~channel_name:admitted.channel_name ~root_ts:admitted.root_ts ~user_name
      ~content:admitted.content ~urgency reaction
    |> retryable
  in
  let* team_id, channel_name, root_ts =
    match original.conversation.surface with
    | Surface_ref.Slack { team_id; channel_id = _; channel_name; thread_ts = Some root_ts } ->
      Ok (team_id, channel_name, root_ts)
    | Surface_ref.Slack { thread_ts = None; _ } | Surface_ref.Dashboard _ | Surface_ref.Discord _
    | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
      ingress_refusal "original reaction attention names no Slack thread"
  in
  (* The row is in the log now, so the table takes the thread, as for a
     message ([remember_joined_thread]). *)
  Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name { channel_id; root_ts };
  let thread_ts = Some root_ts in
  let* continuation_channel =
    slack_continuation ~matched ~conversation ~team_id ~channel_id ~thread_ts ~user_id
      ~sender_team_id:(Some admitted.reactor_team_id)
    |> retryable
  in
  let conversation_id = slack_conversation_id ~channel_id in
  let delivery =
    { Gate_keeper_backend.continuation_channel
    ; fork_candidate = None
    ; surface = Surface_ref.Slack { team_id; channel_id; channel_name; thread_ts }
    ; conversation_id = Some conversation_id
    ; external_message_id = None
    ; attachments = []
    ; workspace_id = team_id
    }
  in
  let operation_id = Server_slack_reaction_turn.operation_id reaction in
  let msg : Channel_gate.inbound_message =
    { channel = State.channel
    ; channel_user_id = user_id
    ; channel_user_name = Option.value original.actor.display_name ~default:user_id
    ; channel_workspace_id = Option.value team_id ~default:""
    ; keeper_name
    ; content = original.content_preview
    ; idempotency_key = operation_id
    ; metadata =
        [ "conversation_id", conversation_id; "slack.channel_id", channel_id ]
        @ binding_metadata matched
        @ metadata_opt "slack.team_id" team_id
        @ metadata_opt "slack.thread_ts" thread_ts
    }
  in
  Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
  |> operation_receipt ~keeper_name ~operation_id

(* A person's emoji on a message this app's bot wrote (RFC
   a-keeper-uses-slack-to-the-full §3.3): a turn of the Keeper, answered in
   the message's thread. *)
let submit_reaction ~app ~team_id ~user_directory ~bot_user_id ~reads ~dispatch_for_delivery
    ~clock ~base_dir ~conversation ~event_team_id (reaction : Server_slack_reaction_turn.t) =
  Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
    Slack_observability.Reaction_added;
  (* The marks another Keeper's app puts on, told without asking Slack. *)
  if Slack_apps.bot_of_another_app (slack_app_of app) ~user_id:reaction.user_id then
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  else
    let* judged =
      match
        Eio.Time.with_timeout clock Server_slack_reaction_turn.read_deadline_sec (fun () ->
          Ok
            (judge_reaction ~app ~team_id ~user_directory ~bot_user_id ~base_dir ~conversation
               ~event_team_id ~reads reaction))
      with
      | Ok judged -> judged
      | Error `Timeout ->
        ingress_refusal
          (Printf.sprintf "reaction channel=%s message=%s: Slack did not answer in time"
             reaction.channel_id reaction.message_ts)
    in
    match judged with
    | Settled receipt -> Ok receipt
    | Admitted_reaction admitted ->
      accept_reaction ~app ~team_id ~dispatch_for_delivery ~base_dir ~event_team_id admitted
        reaction

(* The writer's own workspace, asked of Slack when a person's message or
   mention names none ({!Slack_writer_team.of_message}). A message that shares a file
   has come with neither [user_team] nor [team] (#60466). Without the
   workspace no link and no person grant finds the writer, and the sender
   gate turns away a linked person as a stranger. [users.info] names the
   user's own workspace, as it does for a reaction, within the same window
   before the acknowledgement. The answer stays in the directory's memory;
   nothing of the writer is written down here. Without a bot token nothing
   can be asked, and the event goes on as it came. *)
let with_sender_team ~clock ?user_directory (ev : Gw.slack_event) =
  let ask ~channel_id ~user_id =
    match user_directory with
    | None -> Ok None
    | Some directory ->
      let refused detail =
        ingress_refusal
          (Printf.sprintf "message channel=%s user=%s: users.info: %s" channel_id user_id detail)
      in
      (match
         Eio.Time.with_timeout clock Server_slack_reaction_turn.read_deadline_sec (fun () ->
           Ok (Slack_user_directory.user_info directory ~user_id))
       with
       | Error `Timeout -> refused "Slack did not answer in time"
       | Ok (Error error) -> refused (Format.asprintf "%a" Slack_rest_client.pp_error error)
       | Ok (Ok info) ->
         (match Slack_user_kind.of_user_info info with
          | Slack_user_kind.Person { team_id } -> Ok (Some team_id)
          | Slack_user_kind.Bot -> Ok None
          | Slack_user_kind.Unknown ->
            Log.Server.warn
              "Slack message writer unjudged: users.info left out is_bot or team_id channel=%s user=%s"
              channel_id user_id;
            Ok None))
  in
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
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
    Ok ev
;;

let submit_event ~app ?deliver ?binding ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ?set_suggested_prompts
    ?approval_registry ?approval_late_store
    ?approval_trigger_policy ?approval_operator_keeper_authorized
    ?edit_message ?post_ephemeral ?reaction_reads ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  let post_ephemeral =
    match post_ephemeral with
    | Some fn -> fn
    | None -> default_post_ephemeral ~app ~clock
  in
  (* A writer's name is looked up and written down only for an event the
     sender gate admits to a bound Keeper, so nothing of a writer turned
     away, and nothing of an event dropped unread, is kept. *)
  let named ev = remember_resolved_names ~base_dir (resolve_event_identity ?user_directory ev) in
  (* A direct message is found by the workspace its own Events API wrapper
     names, not by [team_id] from [auth.test]: that call may have failed at
     startup, and a direct message must still reach its Keeper. *)
  let submit ~channel_id ~conversation ~event_team_id ~event_id ~user_id ~thread_ts
      ~sender_team_id ~text =
    (* A thread reply arrives with its binding already resolved, so the
       Keeper that joined the thread is the Keeper that gets the turn. *)
    let resolved =
      match binding with
      | Some chosen -> Ok chosen
      | None -> choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id
    in
    let admit resolved_binding =
      let ev =
        match resolved_binding with
        | None -> ev (* unbound: [accept_inbound] drops it unread, unnamed *)
        | Some resolution ->
          render_event_text ~app ?user_directory ?bot_user_id
            ~keeper_name:resolution.State.keeper_name (named ev)
      in
      match
        accept_event ~app ~bot_user_id ~context_cache ~resolved_binding
          ~dispatch_for_delivery ~base_dir ~team_id ev
      with
      | None -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
      | Some accepted ->
        let* receipt = match accepted.attention_event_id with
          | Error detail -> ingress_refusal detail
          | Ok original ->
            let* route = original_route original in
            match route with
            | Triggered_route ->
              (* The triggered row is in the log now, whatever the receipt
                 below says, so the joined-thread table takes it now too. *)
              remember_joined_thread ~base_dir ~keeper_name:accepted.keeper_name ev;
              accepted_receipt accepted
            | Ambient_route ->
              (match ev with
               | Gw.Message_create {user_id;thread_ts;_} | Gw.App_mention {user_id;thread_ts;_} ->
                 finish_ambient_original ~base_dir ~keeper_name:accepted.keeper_name
                   ~matched:accepted.matched ~conversation ~team_id
                   ~channel_id ~thread_ts ~ts:event_id ~user_id ~sender_team_id original
               | Gw.Reaction_added _ | Gw.Agent_session_stopped _
               | Gw.Feedback_given _ | Gw.Tool_approval_action _
               | Gw.App_home_opened _ | Gw.App_context_changed _
               | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
                 ingress_refusal "expected original Slack message")
        in
        (match receipt with
         | Gw.Intentionally_ignored _ -> ()
         | Gw.Durable_accepted ->
           (match accepted.attention_event_id with
            | Ok original ->
              (match original_route original with
               | Ok Ambient_route | Error _ -> ()
               | Ok Triggered_route ->
           let lane = Connector_ingress_lane.Keeper_lane accepted.keeper_name in
           let ingress_event_id = Connector_ingress_lane.{source="slack_triggered"; opaque_id=event_id} in
           let delivery = match deliver with Some deliver -> deliver
             | None -> fun () -> mark_receipt ~app ~clock ~base_dir accepted in
           (* The durable Keeper operation owns the actual reply. This lane
              only marks the message as received; failure is not lost ingress. *)
           match Connector_ingress_lane.submit ingress ~lane ~event_id:ingress_event_id delivery with
           | Ok () -> ()
           | Error error ->
             Log.Server.error "Slack receipt mark handoff failed after durable accept: %s"
               (Connector_ingress_lane.submit_error_to_string error))
            | Error _ -> ()));
        Ok receipt
    in
    match resolved with
    | Error reason -> binding_unavailable ~channel_id ~event_id reason
    | Ok No_row -> admit None
    | Ok (Chosen resolution) ->
      let keeper_name = resolution.State.keeper_name in
      let tell =
        tell_sender ~ingress ~post_ephemeral ~keeper_name ~channel_id ~thread_ts ~event_id ~user_id
      in
      let place =
        guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id
      in
      (match
         Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Turn ~tell ~keeper_name
           ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text:(Some text)
       with
       | Server_slack_sender_gate.Admitted -> admit (Some resolution)
       | Server_slack_sender_gate.Guest_admitted grant_id ->
         receive_guest ~app ~base_dir ~tell ~user_directory ~bot_user_id ~keeper_name ~grant_id
           ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id ~thread_ts
           ~ts:event_id ~user_id ~sender_team_id ~text
       | Server_slack_sender_gate.Turned_away { receipt; notice = _ } -> receipt)
    | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  in
  match ev with
  | Gw.Message_create { bot_id = Some _; _ } | Gw.App_mention { bot_id = Some _; _ } ->
    ignore
      (accept_event ~app ~bot_user_id ~context_cache ~resolved_binding:None
         ~dispatch_for_delivery ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Message_create
      { channel_id; ts; bot_id = None; conversation; team_id = event_team_id; user_id; thread_ts
      ; sender_team_id; text; _ } ->
    submit ~channel_id ~conversation ~event_team_id ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id ~text
  | Gw.App_mention
      { channel_id; ts; bot_id = None; user_id; thread_ts; team_id = event_team_id; sender_team_id
      ; text; _ } ->
    (* Slack sends app_mention only from conversations the app was invited
       to; a direct message arrives as message.im instead. *)
    submit ~channel_id ~conversation:None ~event_team_id ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id ~text
  | Gw.Agent_session_stopped { channel_id; thread_ts; event_ts; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_stopped;
    stop_agent_session ~app ~base_dir ~channel_id ~thread_ts ~pressed_at:event_ts
      ~event_team_id
  | Gw.Feedback_given { feedback; channel_id; message_ts; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Feedback_given;
    (* Counted, not stored: only operator metrics read a rating (RFC
       a-slack-app-is-one-keepers-agent §3.5). A bot can post buttons with
       any value, so a rating counts only for the Keeper the channel belongs
       to, found the way a session stop finds it. *)
    (match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
     | Error reason ->
       let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
       Log.Server.error "Slack feedback binding unavailable channel=%s: %s" channel_id detail;
       ingress_refusal detail
     | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
     | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
     | Ok (Chosen resolution)
       when not (String.equal resolution.State.keeper_name feedback.keeper_name) ->
       Log.Server.warn
         "Slack feedback not counted: it names keeper=%s but channel=%s belongs to %s"
         feedback.keeper_name channel_id resolution.State.keeper_name;
       Ok (Gw.Intentionally_ignored Gw.Observational_event)
     | Ok (Chosen _) ->
       Slack_observability.record_feedback feedback;
       Log.Server.info "Slack feedback keeper=%s turn=%s rating=%s channel=%s message=%s"
         feedback.keeper_name
         (Ids.Turn_ref.to_string feedback.turn)
         (Slack_feedback.rating_label feedback.rating)
         channel_id message_ts;
       Ok (Gw.Intentionally_ignored Gw.Observational_event))
  | Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts; user_id; keeper_name; approval_id
      ; decision; team_id = event_team_id; user_team_id } ->
    let approval_registry =
      match approval_registry with
      | Some registry -> registry
      | None -> Keeper_tool_approval_registry.shared ()
    in
    let approval_late_store =
      match approval_late_store with
      | Some store -> store
      | None -> Keeper_late_approval.shared ()
    in
    let trigger_policy =
      match approval_trigger_policy with
      | Some policy -> policy
      | None -> current_trigger_policy ()
    in
    let edit_message =
      match edit_message with
      | Some fn -> fn
      | None -> default_edit_message ~app ~clock
    in
    let* { Server_slack_sender_gate.presser; operator_keeper } =
      Server_slack_sender_gate.judge_presser ~keeper_name ~user_team_id ~user_id
    in
    let operator_keeper_authorized =
      match approval_operator_keeper_authorized with
      | Some authorized -> authorized
      | None -> operator_keeper
    in
    handle_tool_approval_action ~app ~ingress ~clock ~base_dir
      ~approval_registry ~approval_late_store ~trigger_policy ~presser
      ~operator_keeper_authorized ~edit_message ~post_ephemeral ~channel_id
      ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision
      ~event_team_id
  | Gw.App_home_opened { channel_id; user_id; tab; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_home_opened;
    let cache_team_id =
      effective_team_id ~app ~event_team_id ~gateway_team_id:team_id
    in
    (* The prompts of the Messages tab name the Keeper's work, so the opener
       passes the sender gate first, and nothing of a refused opener is
       cached. The event names no workspace of its opener, so the one its
       wrapper names stands for it, never the gateway's auth.test team;
       where it is not the opener's own, no link is found and nothing goes
       out. *)
    let opener =
      match
        choose_keeper ~app ~channel_id ~conversation:(Some Gw.Direct_message)
          ~team_id:cache_team_id
      with
      | Ok (Chosen resolution) ->
        let keeper_name = resolution.State.keeper_name in
        (match
           Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Home ~tell:ignore ~text:None
             ~keeper_name ~channel_id ~event_id:("app_home:" ^ channel_id) ~user_id
             ~sender_team_id:event_team_id ~place:Slack_sender_access.Direct_message
         with
         | Server_slack_sender_gate.Admitted -> Opener_admitted keeper_name
         | Server_slack_sender_gate.Turned_away { receipt = _; notice = _ } -> Opener_turned_away)
      | Ok (No_row | Row_names_own_app_keeper _) | Error _ -> Opener_without_keeper
    in
    (match opener with
     | Opener_turned_away -> ()
     | Opener_admitted (_ : string) | Opener_without_keeper ->
       if String.equal tab "messages" || context_entities <> [] then
         Slack_context_cache.update context_cache ~app:(slack_app_of app)
           ~team_id:cache_team_id ~user_id context_entities);
    Log.Server.info "Slack app_home_opened tab=%s channel=%s user=%s context_entities=%d"
      tab channel_id user_id (List.length context_entities);
    (match opener with
     | Opener_admitted keeper_name ->
       if String.equal tab "messages"
          && not (String.equal (String.trim channel_id) "")
       then
         schedule_suggested_prompts ~app ?set_suggested_prompts ~ingress ~clock
           ~base_dir ~channel_id ~keeper_name ~context_entities ()
     | Opener_turned_away | Opener_without_keeper -> ());
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.App_context_changed { user_id; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_context_changed;
    let cache_team_id =
      effective_team_id ~app ~event_team_id ~gateway_team_id:team_id
    in
    Slack_context_cache.update context_cache ~app:(slack_app_of app)
      ~team_id:cache_team_id ?user_id context_entities;
    Log.Server.debug "Slack app_context_changed user=%s entities=%s"
      (Option.value user_id ~default:"(none)")
      (String.concat ", " (List.map Gw.format_app_context_entity context_entities));
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Agent_session_title_changed { channel_id; thread_ts; title; team_id = _ } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_title_changed;
    Log.Server.info "Slack agent_session_title_changed channel=%s thread=%s title=%S"
      channel_id thread_ts title;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Reaction_added
      { channel_id; message_ts; user_id; reaction = emoji; event_ts; conversation
      ; team_id = event_team_id; message_author_id = _ } ->
    let reads =
      match reaction_reads with
      | Some reads -> reads
      | None -> default_reaction_reads ~app ~clock
    in
    submit_reaction ~app ~team_id ~user_directory ~bot_user_id ~reads
      ~dispatch_for_delivery ~clock ~base_dir ~conversation ~event_team_id
      { Server_slack_reaction_turn.channel_id; message_ts; user_id; emoji; event_ts }
  | Gw.Ignored_event _ ->
    ignore
      (accept_event ~app ~bot_user_id ~context_cache ~resolved_binding:None
         ~dispatch_for_delivery ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

(* Ambient lane recording: a bound-channel message that failed the trigger
   policy is still conversation the keeper sits in. Persist durable attention
   plus a single user line, commit the exact event as a durable
   [Connector_attention] stimulus, then offer a best-effort wake hint — no
   dispatch, no turn. Unbound channels drop, as on the dispatch path. The
   writer passes the sender gate first, as on the turn path: a wake is a
   turn later, so a writer turned away leaves no row, no stimulus, no name
   and no wake, and is told nothing. *)
let handle_ambient ~app ~recover_triggered ?binding ?user_directory ?bot_user_id ~base_dir
    ~team_id ~channel_id ~thread_ts ~user_id ~user_name ~text ~files ~ts
    ~parent_user_id ~mentioned_user_ids ~mentions_bot ~conversation ~event_team_id
    ~sender_team_id () =
  let resolved =
    match binding with
    | Some chosen -> Ok chosen
    | None -> choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id
  in
  match resolved with
  | Error reason ->
    Slack_observability.record_ambient Slack_observability.Ambient_binding_store_error;
    ingress_refusal (Channel_gate_binding_store.binding_store_error_to_string reason)
  | Ok No_row ->
    Slack_observability.record_ambient Slack_observability.Ambient_dropped_unbound;
    Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution) ->
    let keeper_name = resolution.State.keeper_name in
    (match
       Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:None
         ~keeper_name ~channel_id ~event_id:ts ~user_id ~sender_team_id
         ~place:(guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
     with
     | Server_slack_sender_gate.Turned_away { receipt; notice = _ } -> receipt
     | Server_slack_sender_gate.Admitted ->
       let user_name =
         remembered_user_name ~base_dir ~user_id
           (resolved_user_name ?user_directory ~user_id user_name)
       in
       let written_text =
         render_text ~app ?user_directory ?bot_user_id ~keeper_name text
       in
       let text = Gw.text_with_files ~text:written_text ~files in
       if String.equal (String.trim text) "" then begin
         Slack_observability.record_ambient Slack_observability.Ambient_dropped_empty;
         Ok (Gw.Intentionally_ignored Gw.Empty_message)
       end else if String.length text > Channel_gate.max_content_length () then begin
         Slack_observability.record_ambient Slack_observability.Ambient_dropped_too_long;
         Ok (Gw.Intentionally_ignored Gw.Oversized_message)
       end else
         let channel_name = resolve_channel_name ~base_dir ~app ~keeper_name ~channel_id in
         let* original = record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id
           ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
           ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~text:written_text ~files
           ~mentions_bot ~route:"ambient" ~urgency:Keeper_external_attention.Ambient
           |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
         let* _ = restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original in
         let* route = original_route original in
         match route with
         | Ambient_route ->
           finish_ambient_original ~base_dir ~keeper_name ~matched:resolution.State.matched
             ~conversation ~team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id original
         | Triggered_route ->
           recover_triggered ~conversation ~event_team_id ~parent_user_id ~mentioned_user_ids
             original)

let on_ambient ~app ~recover_triggered ?binding ?team_id ?user_directory ?bot_user_id ~base_dir
    (ev : Gw.slack_event) =
  record_event_workspace app team_id;
  match ev with
  | Gw.Message_create {channel_id; thread_ts; user_id; user_name; text; ts; parent_user_id;
      mentioned_user_ids; mentions_bot; bot_id=None; files; conversation; team_id=event_team_id;
      sender_team_id; context_entities = _} ->
    handle_ambient ~app ~recover_triggered ?binding ?user_directory ?bot_user_id ~base_dir ~team_id
      ~channel_id ~thread_ts ~user_id ~user_name ~text ~files ~ts ~parent_user_id
      ~mentioned_user_ids ~mentions_bot ~conversation ~event_team_id ~sender_team_id ()
  | Gw.Message_create {bot_id=Some _;_} | Gw.App_mention _ ->
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Agent_session_stopped _ | Gw.Feedback_given _ | Gw.Tool_approval_action _
  | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ ->
    (* Unreachable: the FSM emits control/observational events on the triggered
       lane only. *)
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Reaction_added _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Ambient
      Slack_observability.Reaction_added;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Ignored_event _ -> Ok (Gw.Intentionally_ignored Gw.Observational_event)

let submit_ambient_event ~app ?binding ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ingress
    ~dispatch_for_delivery ~clock ~base_dir ev =
  (* The original's stored surface names its channel but not whether it was a
     direct message, nor the workspace its wrapper named. The event that came
     back is the same Slack message (same channel and ts, checked by
     [restore_original_source]), so it answers both: a DM stays a DM, keeps its
     [Direct_message] urgency, and is found again by the row that admitted it. *)
  let recover_triggered ~conversation ~event_team_id ~parent_user_id ~mentioned_user_ids
      (original : Keeper_external_attention.item) =
    match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some user_id, Some message ->
      let* _, mentions_bot = restore_original_source ~keeper_name:original.keeper_name
        ~team_id:surface.team_id ~channel_id:surface.channel_id ~thread_ts:surface.thread_ts
        ~ts:message.message_id ~user_id original in
      let recovered_context_entities, recovered_files, recovered_sender_team_id =
        match ev with
        | Gw.Message_create { context_entities; files; sender_team_id; _ } ->
          (context_entities, files, sender_team_id)
        | Gw.App_mention { files; sender_team_id; _ } -> ([], files, sender_team_id)
        | Gw.Reaction_added _ | Gw.Agent_session_stopped _
        | Gw.Feedback_given _ | Gw.Tool_approval_action _
        | Gw.App_home_opened _ | Gw.App_context_changed _
        | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ([], [], None)
      in
      (* The record holds the text as already rendered for the Keeper, and
         [submit_event] renders an event's wire text again: written back as
         wire text, it renders to itself instead of decoding twice. *)
      let original_event = Gw.Message_create {channel_id=surface.channel_id;
        thread_ts=surface.thread_ts; user_id; user_name=original.actor.display_name;
        text=Slack_wire_text.escape original.content_preview; ts=message.message_id; parent_user_id;
        mentioned_user_ids; mentions_bot; bot_id=None; files=recovered_files; conversation;
        team_id=event_team_id; sender_team_id=recovered_sender_team_id;
        context_entities=recovered_context_entities} in
      submit_event ~app ?binding ?team_id:surface.team_id ?bot_user_id ~context_cache ingress
        ~dispatch_for_delivery ~clock ~base_dir original_event
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
      | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _), (Some _ | None), (Some _ | None) ->
      ingress_refusal "original triggered source has no complete Slack route"
  in
  on_ambient ~app ~recover_triggered ?binding ?team_id ?user_directory ?bot_user_id ~base_dir ev
;;

(* A person's reply in a channel thread that does not mention this app's bot
   (RFC a-keeper-has-its-own-slack-app §3.5). It is a turn when the
   channel's Keeper has joined the thread (this app's bot opened it, or the
   Keeper received a turn in it) and the reply mentions no other app's bot.
   Otherwise it is ambient, which still wakes the Keeper. The Keeper is
   chosen once and both paths use it.

   A reply in a thread the Keeper has not joined, and that mentions no
   other app's bot, goes to the guest inbox only when its writer is a guest
   of the Keeper and a guest called the Keeper in that thread (RFC
   a-keeper-answers-its-slack-guests §3.1): the guest calls the Keeper once
   per thread. The writer is judged first, without a notice, and the guest
   inbox is read only for a guest, so every other writer's reply keeps the
   ambient route and no failure of the inbox reaches it. *)
let submit_thread_message ~app ?deliver ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ?post_ephemeral ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts = Some root_ts; parent_user_id; mentioned_user_ids; conversation
      ; team_id = event_team_id; bot_id = None; ts; user_id; sender_team_id; text; _ } -> (
    let post_ephemeral =
      match post_ephemeral with
      | Some fn -> fn
      | None -> default_post_ephemeral ~app ~clock
    in
    match choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id with
    | Error reason -> binding_unavailable ~channel_id ~event_id:ts reason
    | Ok No_row ->
      submit_event ~app ?deliver ~binding:No_row ?team_id ?user_directory ?bot_user_id
        ~context_cache ~post_ephemeral ingress ~dispatch_for_delivery ~clock ~base_dir ev
    | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
    | Ok (Chosen resolution as binding) ->
      let opened_by_this_bot =
        match bot_user_id, parent_user_id with
        | Some bot, Some parent -> String.equal bot parent
        | Some _, None | None, (Some _ | None) -> false
      in
      (* RFC a-keeper-has-its-own-slack-app §3.5: a reply that mentions
         another app's bot is for that app's Keeper; here it is ambient. *)
      let addressed_elsewhere =
        List.exists
          (fun user_id -> Slack_apps.bot_of_another_app (slack_app_of app) ~user_id)
          mentioned_user_ids
      in
      let keeper_name = resolution.State.keeper_name in
      let turn () =
        submit_event ~app ?deliver ~binding ?team_id ?user_directory ?bot_user_id
          ~context_cache ~post_ephemeral ingress ~dispatch_for_delivery ~clock ~base_dir ev
      in
      let ambient () =
        submit_ambient_event ~app ~binding ?team_id ?user_directory ?bot_user_id
          ~context_cache ingress ~dispatch_for_delivery ~clock ~base_dir ev
      in
      let guest_or_ambient () =
        match
          Slack_sender_access.decide
            (Runtime_account_access.keeper_access_environment ())
            ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id
            ~place:(guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
        with
        | Slack_sender_access.Guest { grant; linked = _ } ->
          let* guest_called =
            guest_joined_thread ~base_dir ~keeper_name
              ~team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
              ~channel_id ~root_ts
          in
          if guest_called then
            receive_guest ~app ~base_dir
              ~tell:
                (tell_sender ~ingress ~post_ephemeral ~keeper_name ~channel_id
                   ~thread_ts:(Some root_ts) ~event_id:ts ~user_id)
              ~user_directory ~bot_user_id ~keeper_name ~grant_id:grant ~conversation
              ~event_team_id ~gateway_team_id:team_id ~channel_id ~thread_ts:(Some root_ts) ~ts
              ~user_id ~sender_team_id ~text
          else ambient ()
        | Slack_sender_access.Linked_and_allowed (_ : Authz_types.User_id.t)
        | Slack_sender_access.Not_linked
        | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal)
        | Slack_sender_access.Guest_refused { linked = _; refusal = _ }
        | Slack_sender_access.Links_not_in_force
        | Slack_sender_access.Zone_uncertain (_ : Authz_zone.uncertain)
        | Slack_sender_access.No_access_environment -> ambient ()
      in
      if addressed_elsewhere then ambient ()
      else if opened_by_this_bot then turn ()
      else
        let* joined =
          Server_slack_joined_threads.joined ~base_dir ~keeper_name { channel_id; root_ts }
          |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
        in
        if joined then turn () else guest_or_ambient ())
  | Gw.Message_create { thread_ts = None; _ }
  | Gw.Message_create { bot_id = Some _; _ }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ ->
    (* Unreachable: the FSM hands over only a person's channel thread reply
       ([Slack_gateway_state.Emit_thread_message]). *)
    Log.Server.error "Slack thread lane got an event that is not a person's thread reply";
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

(* The shared app's own identity, for mention detection and for writing the
   bot's own mention as the bound Keeper's name. It runs in the gateway's
   fiber before the socket opens, so a retry holds back only this gateway.
   Without an identity the app still opens: [app_mention] events still
   trigger (a mention by construction); plain-message mention detection on
   the [message] event degrades, and the bot's mention keeps its Slack name. *)
(* Each app's own name cache: author ids resolve through [users.info] with
   that app's bot token (issue #28376), bounded by the gateway clock. *)
let user_directory_of ~clock ~bot_token =
  Slack_user_directory.create
    ~fetch:(fun ~user_id -> Slack_rest_client.users_info ~clock ~token:bot_token ~user_id ())
    ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
    ()

let resolve_shared_identity ~clock ~gateway_base_path =
  match Env_config_slack.bot_token_opt () with
  | None ->
    Log.Server.warn
      "SLACK_BOT_TOKEN unset; Slack plain-message mention \
       detection disabled (app_mention still triggers)";
    None, None, None
  | Some bot_token ->
    (* Inbound identity rendering (issue #28376) shares the bot token:
       the directory resolves author ids to display labels through
       users.info, bounded by the same gateway clock. *)
    let user_directory = Some (user_directory_of ~clock ~bot_token) in
    (match
       Server_slack_open_call.until_settled ~what:"auth.test" ~sleep:(Eio.Time.sleep clock)
         ~call:(fun () -> Slack_rest_client.auth_test ~clock ~token:bot_token ())
     with
     | Ok { user_id; team_id; team_name; bot_id = _; granted_scopes } ->
       State.record_ready ~bot_user_id:user_id;
       Slack_apps.set_granted_scopes Slack_app.Shared granted_scopes;
       Option.iter State.record_workspace_id team_id;
       (match team_id, team_name with
        | Some id, Some name ->
          Keeper_connector_names.remember ~base_dir:gateway_base_path
            ~connector:State.channel ~scope:Keeper_connector_names.Server
            ~id ~name ()
        | Some _, None | None, (Some _ | None) -> ());
       Log.Server.info "Slack auth.test ok (bot_user_id=%s)"
         user_id;
       Some user_id, team_id, user_directory
     | Error error ->
       Log.Server.warn
         "Slack auth.test failed (%s); proceeding without \
          bot_user_id"
         (Slack_app.call_error_to_string error);
       None, None, user_directory)

(* The names of the channels the bot is in, read once when the app opens
   (RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names
   D3). A fiber of its own, so reading names never delays the socket; on the
   app's switch, so reopening the app stops a read under the old token. A
   reconnect does not pass here and reads nothing. *)
let learn_channel_names ~sw ~clock ~app ~bot_token =
  Eio.Fiber.fork ~sw (fun () ->
    (* [learn] answers Slack's failures itself. Anything else left to rise
       would fail the app's switch and close its socket over a list of
       names. *)
    try
      Keeper_slack_channel_names.learn ~app ~fetch_page:(fun ~types ~cursor ->
        Slack_rest_client.users_conversations ~clock ~token:bot_token ~types ~cursor ())
    with
    | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
    | exn ->
      Log.Server.warn "slack: %s stopped reading its channel names: %s"
        (Keeper_slack_channel_names.app_label app) (Printexc.to_string exn))

(* A Keeper's own app reads its bot before it opens (RFC
   a-keeper-has-its-own-slack-app §3.3 step 2): [auth.test] for the bot user,
   workspace and bot id and the workspace name, then [bots.info] for the app
   the bot token belongs to and the bot's name. A failure that may pass is
   retried in the app's own fiber. The scopes Slack names for the token are
   written before [bots.info]: without [users:read] that call closes the app,
   and its card should still say what the token holds. *)
let keeper_bot_identity ~clock ~slack_app ~bot_token =
  let sleep = Eio.Time.sleep clock in
  let* auth =
    Server_slack_open_call.until_settled ~what:"auth.test" ~sleep ~call:(fun () ->
      Slack_rest_client.auth_test ~clock ~token:bot_token ())
  in
  Slack_apps.set_granted_scopes slack_app auth.granted_scopes;
  let missing field = Slack_app.Malformed_response ("auth.test named no " ^ field) in
  let* team_id = Option.to_result ~none:(missing "team_id") auth.team_id in
  let* bot_id = Option.to_result ~none:(missing "bot_id") auth.bot_id in
  let* bot =
    Server_slack_open_call.until_settled ~what:"bots.info" ~sleep ~call:(fun () ->
      Slack_rest_client.bots_info ~clock ~token:bot_token ~bot_id ())
  in
  Ok
    { Slack_app.bot_user_id = auth.user_id
    ; team_id
    ; bot_app_id = bot.Slack_rest_client.app_id
    ; bot_name = bot.Slack_rest_client.name
    ; team_name = auth.team_name
    }

module For_testing = struct
  let submit_event = submit_event
  let with_sender_team = with_sender_team
  let submit_ambient_event = submit_ambient_event
  let submit_thread_message = submit_thread_message
  let app_bot_token = app_bot_token
  let suggested_prompts_for_keeper = suggested_prompts_for_keeper
  (* A message without files: the Keeper reads what was written. *)
  let record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id ~channel_name
      ~thread_ts ~ts ~user_id ~user_name ~content ~mentions_bot ~route ~urgency =
    record_external_attention ~activity_team_id:None ~base_dir ~keeper_name ~team_id
      ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~text:content
      ~files:[] ~mentions_bot ~route ~urgency
  let resolve_event_identity = resolve_event_identity
end

(* ---------------------------------------------------------------- *)
(* Start                                                            *)
(* ---------------------------------------------------------------- *)

let workspace_moved =
  "Slack gateway workspace changed; reconnect its owner before accepting events"

(* One app's socket. Its events reach the receiving sites with this app's
   Keeper choice, bot and token (RFC a-keeper-has-its-own-slack-app §3.3). *)
let run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
    ~app ~identity ~app_token ?team_id ?user_directory () =
  let bot_user_id =
    match (identity : Slack_socket_client.identity) with
    | Slack_socket_client.Shared_identity { bot_user_id } -> bot_user_id
    | Slack_socket_client.Keeper_identity { bot; _ } -> Some bot.Slack_app.bot_user_id
  in
  let with_config submit ev =
    let config = Mcp_server.workspace_config state in
    if not (String.equal config.Workspace.base_path gateway_base_path) then
      ingress_refusal workspace_moved
    else
      let* ev = with_sender_team ~clock ?user_directory ev in
      submit
        ~dispatch_for_delivery:(fun delivery ->
          Gate_keeper_backend.accept_connector ~delivery ~clock ~config)
        ~base_dir:config.base_path ev
  in
  Slack_socket_client.run ~sw ~env ~identity ~app_token
    ~ping_every_s:(Env_config_slack.ping_interval_sec ())
    ~trigger_policy:current_trigger_policy
    ~on_event:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_ambient:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_thread_message:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_thread_message ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ()

type host_runtime = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  context_cache : Slack_context_cache.t;
  mutable ingress : Connector_ingress_lane.t option;
}

type supervisor = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  ingress : Connector_ingress_lane.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  gateway_base_path : string;
  context_cache : Slack_context_cache.t;
}

exception Shared_gateway_stopped
exception Keeper_app_stopped

type fiber_controller = {
  generation : int;
  cancel : unit -> unit;
  done_p : unit Eio.Promise.t;
}

type supervisor_state =
  | Never_started
  | Running of supervisor
  | Stopped

let controller_mu = Stdlib.Mutex.create ()
let lifecycle_mu = Eio.Mutex.create ()
let host_runtime_ref : host_runtime option ref = ref None
let supervisor_state : supervisor_state ref = ref Never_started
let shared_controller : fiber_controller option ref = ref None
let keeper_controllers : (string, fiber_controller) Hashtbl.t = Hashtbl.create 8
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime.config_commit_order option ref = ref None

(* Serialize owner-domain lifecycle transitions ([start_gateways],
   [set_enabled], app reload, reconciliation and stop) without poisoning
   the mutex on exception or failing outside an Eio fiber in unit tests. *)
let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()

let detach_all_controllers_locked ~force_stopped =
  (if force_stopped then supervisor_state := Stopped
   else
     match !supervisor_state with
     | Running _ | Stopped -> supervisor_state := Stopped
     | Never_started -> ());
  let active_keepers =
    Hashtbl.fold (fun _ ctrl acc -> ctrl :: acc) keeper_controllers []
  in
  Hashtbl.clear keeper_controllers;
  let active_shared =
    match !shared_controller with
    | Some ctrl ->
      shared_controller := None;
      [ ctrl ]
    | None -> []
  in
  active_shared @ active_keepers

let release_host_runtime (host : host_runtime) =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      (match !host_runtime_ref with
       | Some current when current == host -> host_runtime_ref := None
       | Some _ | None -> ());
      match !supervisor_state with
      | Running current when current.sw == host.sw ->
        detach_all_controllers_locked ~force_stopped:true
      | Running _ | Never_started | Stopped -> [])
  in
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await [done_p]. *)
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_all_controllers () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:false)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers;
  List.iter (fun ctrl -> Eio.Promise.await ctrl.done_p) controllers

let cancel_all_controllers_nowait () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:true)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_shared_controller () =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = !shared_controller in
      shared_controller := None;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous

let stop_keeper_controller ~keeper_name =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = Hashtbl.find_opt keeper_controllers keeper_name in
      Hashtbl.remove keeper_controllers keeper_name;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous

let start_supervised_shared_gateway (sup : supervisor) ~app_token =
  if Option.is_some (Eio.Switch.get_error sup.sw) then ()
  else begin
    stop_shared_controller ();
    if Option.is_some (Eio.Switch.get_error sup.sw) then ()
    else begin
      State.clear_workspace_id ();
      Slack_apps.set_granted_scopes Slack_app.Shared None;
      Log.Server.info "starting in-process Slack gateway (policy=%s)"
        (Gw.trigger_policy_to_string (current_trigger_policy ()));
      let generation = Atomic.fetch_and_add next_controller_gen 1 + 1 in
      let stopped = Atomic.make false in
      let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
      let done_p, resolve_done = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let finish_once () =
        if Atomic.compare_and_set resolved false true then
          Eio.Promise.resolve resolve_done ()
      in
      let cancel () =
        Atomic.set stopped true;
        match Atomic.exchange cancel_fn None with
        | Some fn -> fn ()
        | None -> ()
      in
      let controller = { generation; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        shared_controller := Some controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match !shared_controller with
          | Some current when current.generation = generation ->
            shared_controller := None
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:sup.sw (fun () ->
          Fun.protect
            ~finally:(fun () ->
              clear_if_current ();
              finish_once ())
            (fun () ->
              if is_stopped () then ()
              else
                try
                  Eio.Switch.run (fun child_sw ->
                    Eio.Switch.on_release child_sw (fun () -> Atomic.set cancel_fn None);
                    Atomic.set cancel_fn
                      (Some
                         (fun () ->
                            match Eio.Switch.get_error child_sw with
                            | Some _ -> ()
                            | None -> Eio.Switch.fail child_sw Shared_gateway_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Shared_gateway_stopped;
                    (* Yield after wiring the child switch so hot-enable callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Shared_gateway_stopped
                    else begin
                      try
                        let bot_user_id, team_id, user_directory =
                          resolve_shared_identity ~clock:sup.clock
                            ~gateway_base_path:sup.gateway_base_path
                        in
                        if not (is_stopped ()) then begin
                          (* Only a token auth.test took ([bot_user_id]). *)
                          (match bot_user_id, gateway_bot_token Shared_gateway with
                           | Some _, Some bot_token ->
                             learn_channel_names ~sw:child_sw ~clock:sup.clock
                               ~app:Slack_app.Shared ~bot_token
                           | Some _, None | None, (Some _ | None) -> ());
                          run_gateway ~sw:child_sw ~env:sup.env ~state:sup.state
                            ~ingress:sup.ingress ~clock:sup.clock
                            ~gateway_base_path:sup.gateway_base_path
                            ~context_cache:sup.context_cache
                            ~app:Shared_gateway
                            ~identity:(Slack_socket_client.Shared_identity { bot_user_id })
                            ~app_token ?team_id ?user_directory ()
                        end
                      with
                      | Eio.Cancel.Cancelled _ as e -> raise e
                      | exn ->
                        if not (is_stopped ()) then
                          Log.Server.error "in-process Slack gateway crashed: %s"
                            (Printexc.to_string exn)
                    end)
                with
                | Shared_gateway_stopped ->
                  Log.Server.info "stopped in-process Slack gateway"
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Shared_gateway_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped in-process Slack gateway"
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end

let run_keeper_gateway_on_switch ~is_stopped ~sw ~env ~state ~ingress ~clock
    ~gateway_base_path ~context_cache
    (keeper_name, (tokens : Server_slack_keeper_apps.tokens)) =
  let slack_app = Slack_app.Keeper_app { keeper_name } in
  Log.Server.info "starting the Slack app of keeper=%s" keeper_name;
  try
    match keeper_bot_identity ~clock ~slack_app ~bot_token:tokens.bot_token with
    | Error error ->
      if not (is_stopped ()) then begin
        (* RFC §3.3: a failure that does not pass closes the app. *)
        Slack_apps.set_connection slack_app (Gw.Failed (Slack_app.Rejected error));
        Log.Server.error "Slack app of keeper=%s closed before opening: %s" keeper_name
          (Slack_app.call_error_to_string error)
      end
    | Ok bot ->
      if not (is_stopped ()) then begin
        Slack_apps.set_workspace_id slack_app (Some bot.team_id);
        learn_channel_names ~sw ~clock ~app:slack_app ~bot_token:tokens.bot_token;
        run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
          ~app:(Keeper_gateway { keeper_name; team_id = bot.team_id; bot_token = tokens.bot_token })
          ~identity:(Slack_socket_client.Keeper_identity { keeper_name; bot })
          ~app_token:tokens.app_token ~team_id:bot.team_id
          ~user_directory:(user_directory_of ~clock ~bot_token:tokens.bot_token) ()
      end
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    if not (is_stopped ()) then begin
      (* Nothing receives for this app any more: its status says so. *)
      Slack_apps.set_connection slack_app (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error "Slack app gateway of keeper=%s crashed: %s" keeper_name
        (Printexc.to_string exn)
    end

let start_supervised_keeper_gateway (sup : supervisor)
    (keeper_name, (tokens : Server_slack_keeper_apps.tokens)) =
  if Option.is_some (Eio.Switch.get_error sup.sw) then ()
  else begin
    stop_keeper_controller ~keeper_name;
    if Option.is_some (Eio.Switch.get_error sup.sw) then ()
    else begin
      let generation = Atomic.fetch_and_add next_controller_gen 1 + 1 in
      let stopped = Atomic.make false in
      let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
      let done_p, resolve_done = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let finish_once () =
        if Atomic.compare_and_set resolved false true then
          Eio.Promise.resolve resolve_done ()
      in
      let cancel () =
        Atomic.set stopped true;
        match Atomic.exchange cancel_fn None with
        | Some fn -> fn ()
        | None -> ()
      in
      let controller = { generation; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        Hashtbl.replace keeper_controllers keeper_name controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match Hashtbl.find_opt keeper_controllers keeper_name with
          | Some current when current.generation = generation ->
            Hashtbl.remove keeper_controllers keeper_name
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:sup.sw (fun () ->
          Fun.protect
            ~finally:(fun () ->
              clear_if_current ();
              finish_once ())
            (fun () ->
              if is_stopped () then ()
              else
                try
                  Eio.Switch.run (fun child_sw ->
                    Eio.Switch.on_release child_sw (fun () -> Atomic.set cancel_fn None);
                    Atomic.set cancel_fn
                      (Some
                         (fun () ->
                            match Eio.Switch.get_error child_sw with
                            | Some _ -> ()
                            | None -> Eio.Switch.fail child_sw Keeper_app_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    (* Yield after wiring the child switch so hot-reload callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    run_keeper_gateway_on_switch ~is_stopped ~sw:child_sw ~env:sup.env
                      ~state:sup.state ~ingress:sup.ingress ~clock:sup.clock
                      ~gateway_base_path:sup.gateway_base_path
                      ~context_cache:sup.context_cache (keeper_name, tokens))
                with
                | Keeper_app_stopped ->
                  Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Keeper_app_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end

let reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token =
  match Env_config_slack.unavailable_reason () with
  | Some reason ->
    stop_keeper_controller ~keeper_name;
    Error reason
  | None ->
    stop_keeper_controller ~keeper_name;
    let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
    match current with
    | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      let gateway_base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      start_supervised_keeper_gateway { sup with state; gateway_base_path }
        (keeper_name, { Server_slack_keeper_apps.app_token; bot_token });
      Ok ()
    | Never_started ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      Log.Server.info
        "Slack app of keeper=%s updated in state without an active gateway supervisor"
        keeper_name;
      Ok ()
    | Running _ | Stopped ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name })
        (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error
        "Slack app of keeper=%s saved, but gateway supervisor is stopped or unavailable"
        keeper_name;
      Error
        "Slack gateway supervisor is unavailable; app configuration was saved \
         but its live socket could not be started"

let reload_keeper_app ~state ~keeper_name ~app_token ~bot_token =
  (* [sup.sw] and each Keeper's [child_sw] belong to the owner domain, while
     HTTP routes may execute on the isolated serving domain. Dispatch switch
     operations onto the owner domain and await prior fiber teardown before
     updating [Slack_apps] and spawning the replacement fiber. *)
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token))

let stop_keeper_app ~keeper_name =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_keeper_controller ~keeper_name;
      Slack_apps.remove_keeper_app ~keeper_name))

let reconcile_rows_remain_keeper_apps_locked ~state =
  if
    Slack_apps.discovery_pending ()
    || Option.is_some (Slack_apps.find Slack_app.Shared).Slack_apps.startup_error
    || Option.is_some (Env_config_slack.unavailable_reason ())
  then ()
  else
    let rows_remain_keepers =
      List.filter_map
        (fun (snap : Slack_apps.keeper_app_snapshot) ->
           match snap.entry with
           | Slack_app.Not_started
               (Slack_app.Rows_remain { channels; direct_messages }) ->
             Some (snap.keeper_name, channels, direct_messages)
           | Slack_app.Not_started (Slack_app.Refused (Slack_app.Rows_unreadable _)) ->
             (* Retry only binding-read failures. Any remaining row replaces
                the stale error, and an empty result continues to app loading. *)
             Some (snap.keeper_name, [], [])
           | Slack_app.Not_started
               (Slack_app.Refused
                  ( Slack_app.Invalid_file _ | Slack_app.Missing_token _
                  | Slack_app.Same_token_as _ ))
           | Slack_app.Started _ ->
             None)
        (Slack_apps.snapshot ()).keepers
    in
    match rows_remain_keepers with
    | [] -> ()
    | _ :: _ ->
      let config = Mcp_server.workspace_config state in
      let base_path = config.Workspace.base_path in
      let shared =
        { Server_slack_keeper_apps.shared_app_token = Env_config_slack.app_token_opt ()
        ; shared_bot_token = Env_config_slack.bot_token_opt ()
        }
      in
      (match Server_slack_keeper_apps.declared_keeper_names config with
       | Error detail ->
         Log.Server.warn
           "skipping Slack rows_remain reconciliation because Keeper names could not be read: %s"
           detail
       | Ok declared_keepers ->
         List.iter
           (fun (keeper_name, prev_channels, prev_direct_messages) ->
              if not (List.exists (String.equal keeper_name) declared_keepers) then (
                Slack_apps.remove_keeper_app ~keeper_name;
                Log.Server.info
                  "removed stale Slack rows_remain entry for undeclared keeper=%s"
                  keeper_name)
              else
                match Server_slack_keeper_apps.binding_rows_for ~keeper_name with
                | Error err ->
                  Slack_apps.upsert_keeper_app ~keeper_name
                    (Slack_apps.Not_starting
                       (Slack_app.Refused (Slack_app.Rows_unreadable err)))
                | Ok { Server_slack_keeper_apps.channels; direct_messages }
                  when not (List.is_empty channels && List.is_empty direct_messages) ->
                  if
                    not
                      (List.equal String.equal channels prev_channels
                       && List.equal String.equal direct_messages prev_direct_messages)
                  then
                    Slack_apps.upsert_keeper_app ~keeper_name
                      (Slack_apps.Not_starting
                         (Slack_app.Rows_remain { channels; direct_messages }))
                | Ok _ ->
                  let path = Slack_apps.app_file ~base_path ~keeper_name in
                  (match Server_slack_keeper_apps.read_app_file_if_present path with
                   | Ok None -> Slack_apps.remove_keeper_app ~keeper_name
                   | Error refusal ->
                     Slack_apps.upsert_keeper_app ~keeper_name
                       (Slack_apps.Not_starting (Slack_app.Refused refusal))
                   | Ok (Some ({ Server_slack_keeper_apps.app_token; bot_token } as tokens)) ->
                     (match
                        Server_slack_keeper_apps.find_duplicate_token ~base_path
                          ~shared ~except_keeper:keeper_name tokens
                      with
                      | Error detail ->
                        Slack_apps.upsert_keeper_app ~keeper_name
                          (Slack_apps.Not_starting
                             (Slack_app.Refused (Slack_app.Invalid_file detail)))
                      | Ok (Some other) ->
                        Slack_apps.upsert_keeper_app ~keeper_name
                          (Slack_apps.Not_starting
                             (Slack_app.Refused (Slack_app.Same_token_as other)))
                      | Ok None ->
                        (match reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token with
                         | Ok () ->
                           Log.Server.info
                             "auto-started Slack app of keeper=%s after shared rows cleared"
                             keeper_name
                         | Error detail ->
                           Log.Server.warn
                             "Slack app of keeper=%s cleared rows_remain but could not start: %s"
                             keeper_name detail))))
           rows_remain_keepers)

let reconcile_rows_remain_keeper_apps ~state =
  (* File reads may yield. Keep the snapshot and every app update under the
     lifecycle lock, and finish before the route releases its CRUD lock. *)
  Eio_context.run_on_owner_domain_joined (fun () ->
    with_lifecycle_lock (fun () -> reconcile_rows_remain_keeper_apps_locked ~state))

let reload_shared_credentials () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_shared_controller ();
      Slack_apps.reset_shared_app ();
      match Env_config_slack.connector_state () with
      | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ ->
        Ok ()
      | Env_config_slack.Enabled ->
        (match Env_config_slack.app_token_opt () with
         | None ->
           Log.Server.info
             "shared Slack app credentials cleared; shared Slack gateway stopped";
           Ok ()
         | Some app_token ->
           let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
           (match current with
            | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
              start_supervised_shared_gateway sup ~app_token;
              Ok ()
            | Never_started ->
              Ok ()
            | Running _ | Stopped ->
              Error
                "Slack gateway supervisor is unavailable; shared credentials were saved \
                 but the shared socket could not be started"))))
(* RFC a-keeper-has-its-own-slack-app §3.1, §3.7: what each app file becomes,
   once per start. Each app that does not start says why in the log and in
   the connector's error ({!Slack_apps.keeper_app_problems}). *)
let load_keeper_apps ~state =
  let shared =
    { Server_slack_keeper_apps.shared_app_token = Env_config_slack.app_token_opt ()
    ; shared_bot_token = Env_config_slack.bot_token_opt ()
    }
  in
  match Server_slack_keeper_apps.load ~config:(Mcp_server.workspace_config state) ~shared with
  | Error detail ->
    Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread detail ] [];
    Log.Server.error "Slack app files unread; no Keeper app starts: %s" detail;
    []
  | Ok { decisions; stray_files } ->
    Slack_apps.set_keeper_apps
      ~folder_problems:(List.map (fun name -> Slack_apps.Stray_file name) stray_files)
      (List.map
         (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
            match decision with
            | Server_slack_keeper_apps.Stays_shared reason -> (keeper_name, Slack_apps.Not_starting reason)
            | Server_slack_keeper_apps.Starts { bot_token; _ } ->
              (keeper_name, Slack_apps.Starting { bot_token }))
         decisions);
    List.iter
      (fun name -> Log.Server.error "Slack app file %s names no Keeper; it is not opened" name)
      stray_files;
    List.filter_map
      (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
         match decision with
         | Server_slack_keeper_apps.Stays_shared reason ->
           Log.Server.error "Slack app of keeper=%s not started: %s" keeper_name
             (Slack_app.not_started_to_string reason);
           None
         | Server_slack_keeper_apps.Starts tokens -> Some (keeper_name, tokens))
      decisions

let ensure_ingress (host : host_runtime) =
  match host.ingress with
  | Some ingress -> ingress
  | None ->
    let ingress =
      Connector_ingress_lane.create ~sw:host.sw
        ~on_failure:(fun failure ->
          Log.Server.error "Slack ingress callback failed lane=%s event=%s: %s"
            (Connector_ingress_lane.lane_to_string failure.lane)
            (Connector_ingress_lane.event_id_to_string failure.event_id)
            (Connector_ingress_lane.failure_reason_to_string failure.reason))
        ()
    in
    host.ingress <- Some ingress;
    ingress

let start_supervisor_for_host (host : host_runtime) =
  let shared_app_token = Env_config_slack.app_token_opt () in
  (* The log judges the same app token the supervisor starts from below. A
     switched-off connector is logged where the gateway is enabled, and a
     missing bot token where the shared identity is resolved. *)
  (match
     State.credentials_of_tokens ~app_token:shared_app_token
       ~bot_token:(Env_config_slack.bot_token_opt ())
   with
   | State.Shared_app_unused ->
     Log.Server.info "No shared Slack app tokens are set; only Keeper apps start"
   | State.Credential_error State.Missing_app_token ->
     Log.Server.warn
       "SLACK_BOT_TOKEN is set but SLACK_APP_TOKEN is unset; the shared Slack app is not started"
   | State.Credentials_ready
   | State.Credential_error (State.Missing_bot_token | State.Connector_unavailable _) -> ());
  Slack_apps.begin_keeper_app_load ();
  let keeper_apps =
    try load_keeper_apps ~state:host.state with
    | Eio.Cancel.Cancelled _ as e ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      raise e
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Printexc.raise_with_backtrace exn bt
  in
  (* One clock and supervisor for every gateway: bounds the opening calls,
     durable accept, outbound ACK sends, and live hot-reload fibers even
     when no app is configured yet at server startup. *)
  let ingress = ensure_ingress host in
  let gateway_base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
  let sup =
    { sw = host.sw
    ; env = host.env
    ; state = host.state
    ; ingress
    ; clock = host.clock
    ; gateway_base_path
    ; context_cache = host.context_cache
    }
  in
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Running sup);
  Option.iter
    (fun app_token -> start_supervised_shared_gateway sup ~app_token)
    shared_app_token;
  List.iter (start_supervised_keeper_gateway sup) keeper_apps

let set_enabled ?commit_order ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      let superseded =
        match commit_order, !last_enabled_commit_order with
        | Some order, Some prev -> Runtime.compare_config_commit_order order prev < 0
        | Some _, None | None, (Some _ | None) -> false
      in
      if superseded then Ok ()
      else begin
        (match commit_order with
         | Some order -> last_enabled_commit_order := Some order
         | None -> ());
        if enabled then begin
          Env_config_slack.configure_connector Env_config_slack.Enabled;
          let host_opt =
            Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
          in
          match host_opt with
          | None ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Error "Slack gateway host switch is shutting down"
          | Some host -> (
            let base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
            match resolved_trigger_policy_for_base_path ~base_path with
            | Error error ->
              let detail = trigger_policy_load_error_to_string error in
              State.record_startup_error detail;
              Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
              Log.Server.error
                "Slack trigger-policy configuration rejected during hot-enable (%s)"
                detail;
              Error detail
            | Ok configured ->
              apply_trigger_policy ?commit_order configured;
              State.clear_startup_error ();
              let already_running =
                Stdlib.Mutex.protect controller_mu (fun () ->
                  match !supervisor_state with
                  | Running sup -> Option.is_none (Eio.Switch.get_error sup.sw)
                  | Never_started | Stopped -> false)
              in
              try
                if not already_running then start_supervisor_for_host host;
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Ok ()
              with
              | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
              | exn ->
                let detail = Printexc.to_string exn in
                cancel_all_controllers_nowait ();
                State.record_startup_error ("Slack gateway hot-enable failed: " ^ detail);
                Slack_apps.set_keeper_apps ~folder_problems:[] [];
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Error detail)
        end else begin
          Env_config_slack.configure_connector Env_config_slack.Disabled;
          stop_all_controllers ();
          Slack_apps.set_keeper_apps ~folder_problems:[] [];
          Slack_apps.reset_shared_app ();
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
          Ok ()
        end
      end))

let prepare_without_gateway ~state =
  (* stdio restores the same Owner queues, but runs no socket. Resolve
     shared routes and explicitly close apps that cannot receive hello. *)
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
  match Env_config_slack.connector_state () with
  | Disabled | Invalid_configuration _ ->
    Slack_apps.set_keeper_apps ~folder_problems:[] []
  | Enabled ->
    List.iter
      (fun (keeper_name, _) ->
        Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name })
          (Gw.Failed Slack_app.Gateway_unavailable))
      (load_keeper_apps ~state)

let start_gateways ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_all_controllers ();
    let clock = Eio.Stdenv.clock env in
    let context_cache = Slack_context_cache.create () in
    let host = { sw; env; state; clock; context_cache; ingress = None } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    match resolved_trigger_policy_for_base_path ~base_path with
    | Error error ->
      let detail = trigger_policy_load_error_to_string error in
      Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      State.record_startup_error detail;
      Log.Server.error
        "Slack trigger-policy configuration rejected; gateway not \
         started (%s)"
        detail
    | Ok configured ->
      (* Publish configuration before disabled/token admission; transport state
         must not substitute a baseline for the operator's configured policy.
         Once for every app: the policy is not per app (RFC
         a-keeper-has-its-own-slack-app §3.3). *)
      apply_trigger_policy configured;
      State.clear_startup_error ();
      match Env_config_slack.connector_state () with
      | Invalid_configuration detail ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        State.record_startup_error detail;
        Log.Server.error "%s; Slack gateway not started" detail
      | Disabled ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        Log.Server.info "Slack connector disabled by [slack] enabled=false"
      | Enabled -> start_supervisor_for_host host)

let start ~sw ~env ~state =
  match start_gateways ~sw ~env ~state with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* The auxiliary supervisor isolates startup exceptions. Release any
       restored replies and settle pending discovery before returning the
       original cause to it. *)
    cancel_all_controllers_nowait ();
    State.record_startup_error "Slack gateway startup failed";
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Printexc.raise_with_backtrace exn backtrace
