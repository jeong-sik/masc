(* See .mli for high-level shape.

   The in-process Slack Socket Mode gateway. Mirrors
   {!Server_discord_in_process_gateway}: fork a long-running fiber per
   Keeper's own app that runs {!Slack_socket_client.run} and, for each
   triggered event, durably accepts the exact event for that Keeper before
   the socket callback returns. The connector lane then marks the source message with a
   receipt reaction; the durable queue consumer owns the Keeper turn and final
   reply.

   An admitted ambient message leaves an external attention item and one
   transcript line. Only operator Keepers also receive a durable
   [Connector_attention] stimulus and a best-effort wake hint. Someone else's
   channel post that calls the registered owner does the same when a cable from
   [out.owner_mention] brings that channel's posts. A person's
   reaction on a message the bot wrote is a turn. Other reactions are counted. *)

module State = Channel_gate_slack_state
module Gw = Slack_gateway_state

open Result.Syntax
let ingress_refusal detail = Error (Gw.Retryable_refusal detail)

type original_route = Slack_message_admission.route =
  | Triggered_route
  | Ambient_route
  | Owner_mention_route

let original_route original =
  Slack_message_admission.route original
  |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)


(* ---------------------------------------------------------------- *)
(* Config                                                           *)
(* ---------------------------------------------------------------- *)

(* Each Keeper's own app takes its tokens from its app file once, at start
   ({!Server_slack_keeper_apps}), so this gateway reads no process
   environment. *)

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
let last_slack_policy_commit_order : Runtime_config_projection.config_commit_order option ref = ref None
let last_slack_override_clear_order : Runtime_config_projection.config_commit_order option ref = ref None

let apply_trigger_policy ?commit_order ?clear_override_for_base_path ?actor policy =
  Cross_context_mutex.with_lock trigger_policy_sync_mu (fun () ->
    let apply_in_order latest apply =
      match commit_order, !latest with
      | Some order, Some prev when Runtime_config_projection.compare_config_commit_order order prev < 0 -> ()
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

(* Slack threads share the parent channel id, so the conversation id is keyed
   on the channel alone (unlike Discord's guild:channel). Consumed by the gate
   recorder to thread the persisted user line. *)
let slack_conversation_id ~channel_id = Printf.sprintf "slack:channel:%s" channel_id

(* The app a gateway serves: a Keeper's own app (RFC
   a-keeper-has-its-own-slack-app §3.3, §3.4). Every event it receives is
   that Keeper's, and it calls Slack with its own bot token. [team_id] is
   the workspace its [auth.test] named at start. *)
type gateway_app = { keeper_name : string; team_id : string; bot_token : string }

(* RFC a-keeper-has-its-own-slack-app §3.8: every DM of a Keeper's own app
   is that Keeper's, so a DM carries the app's workspace in its
   continuation and [keeper_surface_post] can answer in it. [app_mention]
   carries no conversation kind; Slack sends a DM as [message.im], so
   [None] is a channel. *)
let slack_continuation ~(app : gateway_app) ~registration ~conversation ~team_id ~channel_id ~thread_ts
    ~user_id ~sender_team_id =
  let* channel =
    match (conversation : Gw.conversation_kind option) with
    | Some (Gw.Direct_message | Gw.App_home_messages) ->
      Keeper_continuation_channel.slack_direct_message ~sender_team_id
        ~direct_messages_team_id:app.team_id ~team_id ~channel_id ~thread_ts ~user_id
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)
    | None ->
      Keeper_continuation_channel.slack ~sender_team_id ~team_id ~channel_id ~thread_ts ~user_id
  in
  match registration with
  | Some id -> Keeper_continuation_channel.with_slack_registration channel id
  | None -> Ok channel

(* A fork answers in a channel thread, so only a channel message is a
   candidate. A DM, a group DM and the app's Home tab stay ordinary turns.
   [None] is a channel only for an [app_mention]: the event carries no
   [channel_type], and Slack does not send it for a DM
   (docs.slack.dev/reference/events/app_mention). A message event whose
   [channel_type] is absent or unnamed is not known to be a channel. *)
let fork_conversation ~conversation ~is_app_mention =
  match conversation, is_app_mention with
  | Some (Gw.Public_channel | Gw.Private_channel), _ -> true
  | Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages), _ -> false
  | None, true -> true
  | None, false -> false

(* A guest enters the Keeper's ordinary queue. Forks cannot carry guest
   authority, and only an owner's message brings what its writer was viewing,
   gets a receipt reaction, or makes the app ask Slack for a name. A guest's
   reads by the names on record. *)
type writer = Owner_message | Guest_message

let slack_delivery ~app ~writer ~registration ~bot_user_id ~conversation ~is_app_mention ~team_id ~channel_id
    ~channel_name ~reply_to_thread_ts ~user_id ~sender_team_id ~ts ~mentions ~source_has_attachments
    ~attachments
  : (Gate_keeper_backend.connector_delivery, string) result
  =
  let open Result.Syntax in
  let eligible =
    writer = Owner_message && fork_conversation ~conversation ~is_app_mention
    && not source_has_attachments && attachments = []
  in
  let* fork_candidate =
    if not eligible then Ok None
    else
      match team_id, bot_user_id with
      | Some workspace, Some receiver ->
        Keeper_fork_dialogue.address
          ~route:(Keeper_fork_dialogue.Slack
                    { root = reply_to_thread_ts; sender_team = sender_team_id })
          ~workspace ~channel:channel_id ~speaker:user_id ~receiver ~message:ts
        |> Result.map Option.some
      | Some _, None | None, _ -> Ok None
  in
  Result.map
    (fun continuation_channel ->
       { Gate_keeper_backend.continuation_channel
       ; fork_candidate
       ; mention_source = Gate_keeper_backend.Recorded_mentions mentions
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
    (slack_continuation ~app ~registration ~conversation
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
let resolve_channel_name ~clock ~base_dir ~(app : gateway_app) ~channel_id =
  let name =
    match
      Keeper_connector_names.recall ~base_dir ~connector:State.channel
        ~scope:Keeper_connector_names.Channel ~id:channel_id
    with
    | Some _ as known -> known
    | None -> (
      (* The lookup runs before the event is acknowledged, and Slack sends an
         event again when no acknowledgement comes in 3 s. It gets the same
         deadline as the other reads made before the acknowledgement. *)
      match
        Slack_rest_client.conversations_info ~clock
          ~timeout_sec:(Env_config_slack.read_before_ack_sec ()) ~token:app.bot_token
          ~channel_id ()
      with
      | Error _ ->
        (* A missing scope, a rate limit, a private channel the bot is not in,
           or no answer by the deadline. None of those stops a message: the id
           keeps standing in, and the next inbound retries. A reaction is read
           under its own deadline, which a late answer can still pass. *)
        None
      | Ok { channel_name = None; _ } -> None
      | Ok { channel_name = Some name; _ } ->
        Keeper_connector_names.remember ~base_dir ~connector:State.channel
          ~scope:Keeper_connector_names.Channel ~id:channel_id ~name ();
        Some name)
  in
  (* The app's bot was just reached from this channel, so it is in it: a
     later mention of the channel to this Keeper may read by the name (RFC
     a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D4). *)
  Option.iter
    (fun name -> Keeper_slack_channel_names.remember ~keeper_name:app.keeper_name ~channel_id ~name)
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
       let observed = Server_slack_inbound_files.slack_file_of_object file in
       Keeper_external_attention.attachment ~name:observed.name ~media_type:observed.mimetype
         ~bytes:observed.size
       |> Keeper_external_attention.with_file_id observed.file_id)
    files

(* Writes [item] once and gives back the row the log holds for its event:
   the first one, also when Slack sends the event again. *)
let record_original_attention ?authored_text ~activity_team_id ~activity_text ~base_dir ~channel_id
    (item : Keeper_external_attention.item) =
  match Keeper_external_attention.record_original ?authored_text
          ?slack_activity_team_id:activity_team_id ~activity_text ~base_path:base_dir item with
  | Ok (`Recorded original | `Duplicate original) -> Ok original
  | Error detail as failed ->
    Log.Server.warn "slack external attention record failed (channel=%s keeper=%s): %s"
      channel_id item.keeper_name detail;
    failed

(* The surface identifies the message, but does not distinguish an IM
   from a channel or carry the writer's own workspace. Save the facts
   needed by the gate alongside the observation, before the first dispatch.
   A null value records an observed absence, including an empty context.
   Never store the app token, a file URL or the raw event here. *)
type message_admission =
  { conversation : Gw.conversation_kind option
  ; registration : string option
  ; is_app_mention : bool
  ; sender_team_id : string option
  ; viewing_context : string option
  }

let admission_metadata ~(app : gateway_app) admission =
  let fields =
    [ "app_team_id", `String app.team_id
    ; Json_util.string_opt_field "registration" admission.registration
    ; Json_util.string_opt_field "sender_team_id" admission.sender_team_id
    ; Json_util.string_opt_field "channel_type"
        (Option.map Gw.channel_type_of_conversation_kind admission.conversation)
    ; "is_app_mention", `Bool admission.is_app_mention
    ; Json_util.string_opt_field "viewing_context" admission.viewing_context
    ]
  in
  [Slack_message_admission.key, Yojson.Safe.to_string (`Assoc fields)]

let read_admission ~(app : gateway_app) ~sender_team_id metadata =
  let invalid () = ingress_refusal "incomplete or invalid Slack message admission" in
  let read fields registration =
    let nullable key =
      match List.assoc_opt key fields with
      | Some `Null -> Ok None
      | Some (`String value) when String.trim value <> "" -> Ok (Some value)
      | None | Some _ -> invalid ()
    in
    let* writer = nullable "sender_team_id" in
    let* () =
      if List.assoc_opt "app_team_id" fields = Some (`String app.team_id)
         && Option.equal String.equal writer sender_team_id
      then Ok ()
      else ingress_refusal "Slack message changed writer workspace or receiving app workspace"
    in
    let* conversation =
      match List.assoc_opt "channel_type" fields with
      | Some `Null -> Ok None
      | Some (`String value) ->
        (match Gw.conversation_kind_of_channel_type value with
         | Some kind -> Ok (Some kind)
         | None -> invalid ())
      | None | Some _ -> invalid ()
    in
    let* is_app_mention =
      match List.assoc_opt "is_app_mention" fields with
      | Some (`Bool value) -> Ok value
      | None | Some _ -> invalid ()
    in
    let+ viewing_context = nullable "viewing_context" in
    Some { conversation; registration; is_app_mention; sender_team_id = writer; viewing_context }
  in
  match Slack_message_admission.fields metadata with
  | Error detail -> ingress_refusal detail
  | Ok None -> Ok None
  | Ok (Some (fields, registration)) -> read fields registration

(* [content] is what the Keeper reads, with a line per file; [text] is the
   message before those lines, which the timeline shows beside the files. *)
let record_external_attention ~admission ~activity_team_id ~base_dir ~keeper_name ~team_id ~channel_id
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~authored_text ~text ~files ~mentions_bot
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
        @ admission
    ; attachments = Some (attention_attachments files)
    }
  in
  record_original_attention ~authored_text ~activity_team_id ~activity_text:text ~base_dir ~channel_id item

(* A person's emoji on a message of this app's bot. It is no message, so
   [external_message] is [None]: the message it names is the Keeper's own,
   and nobody else is to be cited for it. The thread to answer in is kept on
   the surface. *)
let record_reaction_attention ~admission ~activity_team_id ~base_dir ~keeper_name ~team_id ~channel_name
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
        [ "route", Slack_message_admission.route_name Triggered_route
        ; "mentions_bot", string_of_bool false
        ; "slack_channel_id", channel_id
        ; "slack_thread_ts", root_ts
        ]
        @ metadata_opt "slack_team_id" team_id
        @ admission
    ; attachments = None
    }
  in
  record_original_attention ~activity_team_id ~activity_text:content ~base_dir ~channel_id item

let restore_original_source ~(app : gateway_app) ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
    ~user_id ~sender_team_id
    (original : Keeper_external_attention.item) =
  let* source = match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some stored_user, Some message
      when String.equal original.keeper_name app.keeper_name
        && String.equal original.dedupe_key (slack_attention_key ~channel_id ~ts)
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key original.dedupe_key)
        && original.actor.authority = Keeper_chat_store.External
        && String.equal original.source_label State.channel
        && String.equal original.conversation.conversation_id (slack_conversation_id ~channel_id)
        && String.equal stored_user user_id
        && surface.thread_ts = thread_ts
        && String.equal surface.channel_id channel_id
        && String.equal message.message_id ts
        && message.reply_to_message_id = thread_ts
        && Surface_ref.equal message.surface original.conversation.surface
        && (match team_id, surface.team_id with
            | Some expected, Some observed -> String.equal expected observed
            | Some expected, None -> String.equal expected app.team_id
            | None, (Some _ | None) -> true) ->
      Ok (surface.team_id, surface.channel_name)
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
      | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _),
      (Some _ | None), (Some _ | None) ->
      ingress_refusal "original attention does not identify this Slack source and Keeper"
  in
  let* mentioned = match List.filter (fun (key, _) -> String.equal key "mentions_bot") original.metadata with
    | [(_, "true")] -> Ok true | [(_, "false")] -> Ok false
    | [] | _ :: _ -> ingress_refusal "original Slack attention has no unique boolean mention fact" in
  let* admission = read_admission ~app ~sender_team_id original.metadata in
  let* () =
    match Keeper_external_attention.activity_channel original with
    | Some (External_activity.Slack { team_id = observed })
      when Option.for_all (fun expected -> observed = Some expected) event_team_id
           && (Option.is_some admission || observed = Some app.team_id) -> Ok ()
    | None | Some (Slack _ | Discord _ | Telegram | Imessage) ->
      ingress_refusal "Slack event workspace differs from the original observation"
  in
  Ok (source, mentioned, admission)

let ambient_delivery_key (original : Keeper_external_attention.item) =
  let+ request_id = Keeper_chat_delivery_identity.Request_id.of_string original.event_id
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  Keeper_chat_delivery_identity.Connector_message request_id

(* [answer_user_id] and [answer_thread_ts] are the account and the thread the
   turn answers with. The writer stays on the transcript line. The result is
   [None] when the observation wakes nobody. *)
let observe_original ~base_dir ~app ~registration ~keeper_name ~conversation ~team_id ~channel_id
    ~ts ~user_id ~answer_user_id ~answer_thread_ts ~sender_team_id
    (original : Keeper_external_attention.item) =
  let* delivery_key = ambient_delivery_key original in
  let* appended = Keeper_chat_store.append_user_message_once
    ~base_dir ~keeper_name ~content:original.content_preview
    ~mention_policy:Keeper_chat_store.Supplied_mentions
    ~extra_mentions:(Keeper_external_attention.authored_mentions original)
    ~delivery_key
    ~surface:original.conversation.surface
    ~conversation_id:original.conversation.conversation_id ~external_message_id:ts
    ?sender_workspace_id:sender_team_id
    ~speaker:{Keeper_chat_store.speaker_id=Some user_id;
      speaker_name=original.actor.display_name; speaker_authority=original.actor.authority} ()
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* () = Keeper_chat_store.confirm_user_append
      ~base_dir ~keeper_name ~delivery_key appended
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  (* The owner's observation does not authorize a personal Keeper's
     autonomous turn. Check again on replay before admitting any wake. *)
  let+ delivered =
    match Runtime_account_access.engine_keeper_admission keeper_name with
    | Registered_operator_keeper ->
      (* Only the transcript speaks for the verified writer. *)
      let* channel = slack_continuation ~app ~registration ~conversation ~team_id ~channel_id
        ~thread_ts:answer_thread_ts ~user_id:answer_user_id ~sender_team_id:None
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      Server_connector_attention_delivery.deliver ~base_path:base_dir
        ~keeper_name ~event_id:original.event_id ~channel
        |> Result.map Option.some
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
    | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper -> Ok None
    | Authz_uncertain -> ingress_refusal "cannot verify Slack ambient wake eligibility"
  in
  Slack_observability.record_ambient Slack_observability.Ambient_recorded;
  delivered

let finish_ambient_original ~base_dir ~app ~registration ~keeper_name ~conversation ~team_id ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id original =
  let+ (_ : Server_connector_attention_delivery.delivered option) =
    observe_original ~base_dir ~app ~registration ~keeper_name ~conversation ~team_id ~channel_id
      ~ts ~user_id ~answer_user_id:user_id ~answer_thread_ts:thread_ts ~sender_team_id original
  in
  Gw.Durable_accepted

(* ---------------------------------------------------------------- *)
(* Inbound delivery                                                 *)
(* ---------------------------------------------------------------- *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; reaction_target : Server_slack_turn_reactions.target option
  ; operation_id : string
  }

let effective_team_id ~(app : gateway_app) ~event_team_id ~gateway_team_id =
  match event_team_id with
  | Some _ as id -> id
  | None ->
    (match gateway_team_id with
     | Some _ as id -> id
     | None -> if String.equal (String.trim app.team_id) "" then None else Some app.team_id)

let viewing_context_metadata = function
  | None -> []
  | Some formatted ->
    [ "slack.viewing_context", formatted
    ; "viewing_context", formatted
    ]

(* A refusal can explain how to obtain access without disclosing a
   Keeper decision. Private follow-ups also require a fresh speaker check.
   Neither callback can undo the decision already recorded on disk. *)
let same_installation (app : gateway_app) check () =
  Slack_apps.permits_delivery ~keeper_name:app.keeper_name ~token:app.bot_token
    (fun ~app_workspace -> String.equal app_workspace app.team_id && check ())

let installation_current app = same_installation app (fun () -> true)
let refusal_notice = installation_current

let socket_status (app : gateway_app) =
  Slack_apps.socket_status ~keeper_name:app.keeper_name ~token:app.bot_token ~team_id:app.team_id

let from_current_socket ~app submit =
  match socket_status app with
  | Current -> submit ()
  | Rechecking -> ingress_refusal "Slack app verification pending"
  | Displaced -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

(* Controls are not new messages. The caller is the event actor, never the
   app's bot. A missing team in a block action cannot be filled with the
   installation's workspace. Check again after waiting for the Owner. *)
let current_control_app (app : gateway_app) ~event_team_id =
  Option.equal String.equal event_team_id (Some app.team_id)
  && installation_current app ()

let control_authority (app : gateway_app) ~event_team_id ~sender_team_id ~user_id () =
  let { Slack_sender_access.decision; operator_keeper }, registration =
    Slack_sender_access.decide_presser_with_registration (Runtime_account_access.keeper_access_environment ())
      ~keeper:app.keeper_name ~sender_team_id ~sender_user_id:user_id
  in
  match decision with
  | Zone_uncertain uncertain -> Error (Authz_zone.uncertain_to_string uncertain)
  | Linked_and_allowed _ | Linked_not_allowed _ | Guest _ | Guest_refused _
  | Not_linked | Test_operator | No_access_environment | Wrong_installation ->
    let same_team = Option.equal String.equal event_team_id (Some app.team_id) in
    match socket_status app with
    | Rechecking when same_team -> Error "Slack app verification pending"
    | (Current | Rechecking | Displaced) as status ->
      let admitted =
        Connector_laws.admit_control (Slack_sender_access.role decision)
          (same_team && status = Current)
          (Option.equal String.equal sender_team_id (Some app.team_id))
      in
      Ok (admitted, registration, operator_keeper)

let admit_control app ~event_team_id ~sender_team_id ~user_id () =
  control_authority app ~event_team_id ~sender_team_id ~user_id ()
  |> Result.map (fun (admitted, _, _) -> admitted)

let private_follow_up (app : gateway_app) ~sender_team_id ~user_id what =
  same_installation app (fun () ->
    let { Slack_sender_access.decision; operator_keeper } =
      Slack_sender_access.decide_presser (Runtime_account_access.keeper_access_environment ())
        ~keeper:app.keeper_name ~sender_team_id ~sender_user_id:user_id
    in
    Connector_laws.permit_delivery (Slack_sender_access.role decision)
      (Option.equal String.equal sender_team_id (Some app.team_id))
      (what ~operator_keeper))

(* The original observation is authoritative even after a crash between
   recording it and dispatching the operation. Slack may omit or add files
   on the second envelope. Never borrow an ID from that envelope for a
   legacy observation, or carry a private URL across the queue. *)
let slack_file_refs (original : Keeper_external_attention.item) =
  let module Ids = Set.Make (String) in
  List.fold_left
    (fun (seen, refs) (file : Keeper_external_attention.attachment) ->
       match file.file_id with
       | Some file_id when String.trim file_id <> "" && not (Ids.mem file_id seen) ->
         ( Ids.add file_id seen
         , Keeper_chat_operation_payload.Slack_file
             { file_id; name = file.name; mimetype = file.media_type; size = file.bytes }
           :: refs )
       | None | Some _ -> seen, refs)
    (Ids.empty, []) (Option.value ~default:[] original.attachments)
  |> snd
  |> List.rev

let record_inbound ~(app : gateway_app) ~writer ~registration ~context_cache ~clock
    ~base_dir ~team_id ~event_team_id ~channel_id
    ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts ~mentions_bot
    ~is_app_mention ~conversation ~context_entities =
  let keeper_name = app.keeper_name in
  let effective_context_entities =
    if writer = Guest_message then []
    else match context_entities, is_app_mention, conversation with
    | _ :: _, _, _ -> context_entities
    | [], false, Some (Gw.Direct_message | Gw.App_home_messages) ->
      Slack_context_cache.lookup ?registration context_cache ~keeper_name ~team_id:sender_team_id ~user_id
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
  let viewing_context =
    match effective_context_entities with
    | [] -> None
    | entities ->
      let redaction = Keeper_secret_redaction.snapshot ~base_path:base_dir ~keeper_name in
      String.concat ", " (List.map Gw.format_app_context_entity entities)
      |> Keeper_secret_redaction.redact_text redaction
      |> Option.some
  in
  let admission =
    admission_metadata ~app { conversation; registration; is_app_mention; sender_team_id; viewing_context }
  in
  let urgency =
    match mentions_bot || is_app_mention, conversation with
    | true, _ -> Keeper_external_attention.Mention
    | false, Some (Gw.Direct_message | Gw.App_home_messages) -> Keeper_external_attention.Direct_message
    | false, (None | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)) ->
      Keeper_external_attention.Ambient
  in
  let channel_name =
    match writer with
    | Owner_message -> resolve_channel_name ~clock ~base_dir ~app ~channel_id
    | Guest_message -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id
  in
  record_external_attention ~admission ~base_dir ~keeper_name ~team_id ~channel_id
    ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~authored_text ~text:written_text ~files
    ~mentions_bot:(mentions_bot || is_app_mention)
    ~route:(Slack_message_admission.route_name Triggered_route) ~urgency

(* The mark a message gets when its Keeper's queue takes it, as on Discord:
   the turn posts the answer when it runs, so the queue receipt is not text.
   The turn's later states replace it (Server_slack_turn_reactions). *)
let receipt_reaction = Server_slack_turn_reactions.reaction Server_slack_turn_reactions.Received

(* The receipt runs on the ingress lane, so the Owner may claim the turn
   before 👀 lands, and the turn's own projection then finds no 👀 to take
   off (Server_slack_turn_reactions). The Owner answers this read in the
   order it claims: a read after the claim sees the turn started, and a
   read before it means the turn's projection comes after 👀 landed. *)
let take_back_receipt_if_started ~authorize ~clock ~token ~name ~base_dir accepted =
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
      Slack_rest_client.remove_reaction ~authorize ~clock ~token ~channel_id ~timestamp:message_ts ~name ()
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

(* Runs only after [operation_receipt] answered [Durable_accepted], so the
   operation is in the Keeper's queue. A refused reaction is logged and
   counted as a failed receipt. *)
let mark_receipt ~(app : gateway_app) ~clock ~base_dir accepted =
  let { channel_id; message_ts; keeper_name; operation_id; _ } = accepted in
  let token = app.bot_token in
  let authorize () =
    match accepted.reaction_target with
    | None -> false
    | Some target -> Slack_sender_access.authorize_reply ~keeper:keeper_name ~token target.route ()
  in
  let marked =
    match receipt_reaction with
    | Error detail -> Error detail
    | Ok name ->
      Slack_rest_client.add_reaction ~authorize ~clock ~token ~channel_id ~timestamp:message_ts
        ~name ()
      |> Result.map (fun outcome -> token, name, outcome)
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_add_reaction_error)
  in
  match marked with
  | Ok (token, name, (Slack_rest_client.Reaction_added | Slack_rest_client.Reaction_already_present)) ->
    Slack_observability.record_inbound_dispatch Slack_observability.Receipt_reacted;
    take_back_receipt_if_started ~authorize ~clock ~token ~name ~base_dir accepted
  | Error detail ->
    Slack_observability.record_inbound_dispatch
      Slack_observability.Receipt_reaction_error;
    Log.Server.warn
      "slack receipt reaction failed (channel=%s message=%s keeper=%s operation=%s): %s"
      channel_id message_ts keeper_name operation_id detail

let record_event ~app ~writer ~registration ~render ~context_cache ~clock
    ~base_dir ~team_id (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts; user_id; user_name; text; blocks; ts; mentions_bot
      ; bot_id; files; conversation; team_id = event_team_id; parent_user_id = _
      ; mentioned_user_ids = _; context_entities; sender_team_id } -> (
    (* Files posted with no message arrive with [text] empty; the files are
       then the whole message. Both lanes compose the same body. *)
    let authored_text = render text in
    let written_text = Keeper_chat_slack_blocks.shown_text ~render ~text blocks in
    let text = Gw.text_with_files ~text:written_text ~files in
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
      Some
        (record_inbound ~app ~writer ~registration ~context_cache ~clock
           ~base_dir ~team_id ~event_team_id ~channel_id
           ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts
           ~mentions_bot ~is_app_mention:false ~conversation ~context_entities))
  | Gw.App_mention { bot_id = Some _; _ } ->
    (* The same loop guard: an app's answer may mention whoever asked, so two
       apps could otherwise go on answering each other. *)
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None
  | Gw.App_mention
      { channel_id; thread_ts; user_id; user_name; text; blocks; ts; bot_id = None; files; team_id = event_team_id
      ; sender_team_id } ->
    let authored_text = render text in
    let written_text = Keeper_chat_slack_blocks.shown_text ~render ~text blocks in
    let text = Gw.text_with_files ~text:written_text ~files in
    Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
      Slack_observability.App_mention;
    Some
      (record_inbound ~app ~writer ~registration ~context_cache ~clock
         ~base_dir ~team_id ~event_team_id ~channel_id
         ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts
         ~mentions_bot:true
         ~is_app_mention:true
         ~conversation:None ~context_entities:[])
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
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
   keeps. On a guest's account nobody is asked, and the names on record are
   the ones that stand. *)
let render_text ~(app : gateway_app) ~base_dir ~writer ?user_directory ?bot_user_id text =
  let keeper_name = app.keeper_name in
  let directory =
    match writer with
    | Owner_message -> user_directory
    | Guest_message -> None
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
    | Owner_message -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id
    | Guest_message -> None
  in
  let usergroup ~usergroup_id =
    Keeper_slack_usergroup_names.recall ~base_dir ~usergroup_id
  in
  Slack_user_directory.render_text directory ~self
    ~known_keeper_of_bot:(fun user_id -> Slack_apps.keeper_name_of_bot_user_id ~user_id)
    ~remembered:(remembered_user_name ~base_dir) ~usergroup ~channel text

let remember_resolved_names ~base_dir ev =
  map_event_name (remembered_user_name ~base_dir) ev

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

(* A person pressed the stop button of an agent session (RFC
   a-slack-app-is-one-keepers-agent §3.3). The session is the Keeper's whose
   app received the press. The stop itself reaches only that Keeper's work
   whose source answers this thread. A store that cannot answer withholds
   the ACK so Slack sends the stop again. *)
let stop_agent_session ~(app : gateway_app) ~base_dir ~user_id ~sender_team_id ~registration ~authorize
    ~channel_id ~thread_ts ~pressed_at =
  let keeper_name = app.keeper_name in
  match
    Server_slack_session_stop.stop ~base_path:base_dir ~keeper_name ~team_id:app.team_id ~sender_team_id
      ~user_id ~registration ~authorize ~channel_id ~thread_ts
      ~pressed_at
  with
  | Error detail ->
    Log.Server.error "Slack session stop failed keeper=%s channel=%s thread=%s: %s"
      keeper_name channel_id thread_ts detail;
    ingress_refusal detail
  | Ok { Server_slack_session_stop.interrupted; cancelled } ->
    Log.Server.info
      "Slack session stopped keeper=%s channel=%s thread=%s interrupted=%b cancelled=%d"
      keeper_name channel_id thread_ts interrupted cancelled;
    Ok Gw.Durable_accepted

let default_edit_message ~(app : gateway_app) ~authorize ~clock ~channel_id ~ts ~text ~blocks =
  Slack_rest_client.edit_message ~authorize ~clock ~token:app.bot_token ~channel_id ~ts ~text ~blocks ()
  |> Result.map_error (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let default_post_ephemeral ~(app : gateway_app) ~authorize ~clock ~channel_id ~user_id ?thread_ts ~text () =
  Slack_rest_client.post_ephemeral ~authorize ~clock ~token:app.bot_token ~channel_id ~user_id ?thread_ts
    ~text ()
  |> Result.map_error (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let question_notice ~(app : gateway_app) ~clock ?post_ephemeral ?authorize (press : Slack_ask_choice.press)
    (outcome : Keeper_ask_interaction.outcome) =
  let failed () = Log.Server.warn "Slack question notice unavailable keeper=%s" app.keeper_name in
  try
    let authorize =
      match authorize, outcome with
      | Some check, _ -> check
      (* These two notices disclose no answer. The verified click fixes the
         recipient and thread. Recheck the installation on each attempt even
         when the account records that prevented intake are still unreadable. *)
      | None, (Not_authorized | Retry) -> refusal_notice app
      | None, (Recorded | Already_answered | Withdrawn | Not_this_message | Invalid_answer
              | Unconfirmed) ->
        private_follow_up app ~sender_team_id:(Some press.user_team_id) ~user_id:press.user_id
          (fun ~operator_keeper:_ -> Connector_laws.Question_receipt)
    in
    let send = Option.value post_ephemeral ~default:(default_post_ephemeral ~app ~clock) in
    match send ~authorize ~channel_id:press.channel_id ~user_id:press.user_id
            ?thread_ts:press.thread_ts ~text:(Keeper_ask_interaction.notice outcome) () with
    | Ok () -> ()
    | Error _ -> failed ()
  with exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    failed ()

(* Socket Mode has already acknowledged question controls. The host may
   have recorded the answer before failing, so never submit it a second
   time or expose the exception, selected labels or message body. *)
let after_question_ack ~(app : gateway_app) ~bot_user_id ~clock ?post_ephemeral submit event =
  match (event : Gw.slack_event) with
  | Gw.Question_submitted press ->
    let failed () =
      Log.Server.warn "Slack question outcome unavailable after ACK keeper=%s" app.keeper_name;
      if bot_user_id = Some press.bot_user_id && String.equal app.team_id press.team_id
         && String.equal app.team_id press.user_team_id && installation_current app ()
      then question_notice ~app ~clock ?post_ephemeral press Unconfirmed;
      Ok (Gw.Intentionally_ignored Gw.Observational_event)
    in
    (match submit event with
     | Ok _ as result -> result
     | Error _ -> failed ()
     | exception exn ->
       Llm_provider.Reserved_exn.reraise_if_reserved exn;
       failed ())
  | Gw.Message_create _ | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> submit event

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
   1. The click must arrive on the Slack app of [keeper_name]: that Keeper's
      own app.
   2. The clicked [(keeper_name, approval_id, channel_id, message_ts)] must
      match an active or recently timed-out prompt MASC actually posted into
      Slack (blocks forged button payloads and arbitrary message overwrites).
   3. Only the registered owner of an Operator Keeper may settle the
      exact prompt. Message triggers never grant this authority. *)
let handle_tool_approval_action ~(app : gateway_app) ~ingress ~clock ~base_dir ~user_team_id
    ~approval_registry ~approval_late_store ~presser
    ~operator_keeper_authorized ~owner_registration ~edit_message ~post_ephemeral ~notice_authorized
    ~channel_id
    ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision =
  Slack_observability.record_gateway_event ~route:Slack_observability.Control
    Slack_observability.Tool_approval_answered;
  let handoff = function
    | Ok () -> ()
    | Error error ->
      Log.Server.warn ~keeper_name "Slack approval UI handoff failed: %s"
        (Connector_ingress_lane.submit_error_to_string error)
  in
  let schedule_slack_ui ~opaque_id run =
    let lane = Connector_ingress_lane.Keeper_lane keeper_name in
    let event_id =
      Connector_ingress_lane.{ source = "slack_tool_approval"; opaque_id }
    in
    handoff (Connector_ingress_lane.submit ingress ~lane ~event_id run)
  in
  let send_if authorize ~reply_thread_ts ~text =
    schedule_slack_ui ~opaque_id:(approval_id ^ ":ephemeral") (fun () ->
      match
        post_ephemeral authorize ~channel_id ~user_id ?thread_ts:reply_thread_ts ~text ()
      with
      | Ok () -> ()
      | Error detail ->
        Log.Server.warn
          "Slack tool approval ephemeral notice failed keeper=%s approval_id=%s channel=%s: %s"
          keeper_name approval_id channel_id detail)
  in
  let send_ephemeral = send_if notice_authorized in
  let expired_notice = "이미 처리되었거나 만료된 도구 승인 요청입니다." in
  let now = Eio.Time.now clock in
  if not (String.equal app.keeper_name keeper_name) then begin
    Log.Server.warn
      "Slack tool approval rejected: payload names keeper=%s but the app of keeper=%s \
       received it (channel=%s)"
      keeper_name app.keeper_name channel_id;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  end
  else
    (match Slack_tool_approval.find_prompt ~now ~approval_id with
     | None ->
       Log.Server.info
         "Slack tool approval ignored: no active prompt keeper=%s approval_id=%s channel=%s"
         keeper_name approval_id channel_id;
       let notice =
         match
           Slack_tool_approval.authorize_actor ~presser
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
           Slack_tool_approval.authorize_actor ~presser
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
           (* A different registration cannot answer this prompt. Bind the
              private explanation to the pressing owner's current registration,
              never to the previous one or to the next one. *)
           let still_owner expected () =
             match owner_registration () with
             | Ok live -> Slack_sender_access.same_registration expected live
             | Error _ -> false
           in
           let may_settle () =
             let* live =
               owner_registration () |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
             in
             match Connector_laws.bind_prompt String.equal prompt.registration live with
             | Matching_prompt -> Ok true
             | Unknown_prompt_binding -> Ok false
             | Earlier_prompt recipient ->
               Log.Server.info ~keeper_name
                 "Slack approval ignored because the original registration changed";
               send_if (still_owner (Some recipient)) ~reply_thread_ts:prompt.thread_ts
                 ~text:"이 버튼은 이전 Slack 앱 연결에서 만든 요청이라 승인하거나 거절할 수 없습니다. 아직 작업이 대기 중이면 대시보드에서 중지하고 다시 요청하세요.";
               Ok false
           in
           let* allowed = may_settle () in
           if not allowed then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
           else
           let authorize = still_owner prompt.registration in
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
             Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~keeper_name ~clock
               ~token:app.bot_token ~opaque_id:(approval_id ^ opaque_suffix) ~authorize
               ~edit:(fun ~authorize ->
                 edit_message authorize ~channel_id ~ts:message_ts ~text ~blocks)
             |> handoff
           in
           let reviewer = Outside_text_laws.Slack_account (user_team_id, user_id) in
           let retry () = ingress_refusal "tool approval authority pending" in
           let refuse () =
             send_ephemeral ~reply_thread_ts ~text:"이 도구 요청에 응답할 권한이 없습니다.";
             Ok (Gw.Intentionally_ignored Gw.Observational_event)
           in
           let already_decided () =
             send_ephemeral ~reply_thread_ts ~text:expired_notice;
             Ok (Gw.Intentionally_ignored Gw.Observational_event)
           in
           let expired () =
             schedule_update ~opaque_suffix:":stale_update"
               ~outcome_label:"이미 처리됨 / 만료됨" ~actor:None;
             already_decided ()
           in
           let late ~on_missing =
             (* A timeout can win during the original reviewer check.
                Only the journal knows whether the click can still count. *)
             let claim () =
               Slack_tool_approval.claim_late_settlement ~now:(Eio.Time.now clock) ~prompt
             in
             let* allowed = may_settle () in
             if not allowed then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
             else match Keeper_late_approval.remember_late approval_late_store
                     ~now:(Eio.Time.now clock) ~base_path:base_dir ~keeper_name
                     ~tool_call_id:prompt.tool_call_id ~approval_id ~reviewer ~claim
                     ~actor:("slack:" ^ user_id) registry_decision () with
             | Review_pending -> retry ()
             | Reviewer_unauthorized -> refuse ()
             | No_matching_ask -> on_missing claim
             | Remembered _ ->
               let outcome_label = tool_approval_late_outcome_label decision in
               Log.Server.info
                 "Slack late tool approval remembered keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                 keeper_name prompt.tool_call_name approval_id
                 (Slack_tool_approval.decision_to_string decision) user_id;
               schedule_update ~opaque_suffix:":late_update" ~outcome_label ~actor:(Some user_id);
               Ok Gw.Durable_accepted
           in
           (match prompt.settlement with
            | Slack_tool_approval.Settled_via_slack _ -> already_decided ()
            | Slack_tool_approval.Timed_out_pending_late _ ->
              late ~on_missing:(fun _ -> already_decided ())
            | Slack_tool_approval.Open ->
              let outcome_label = tool_approval_outcome_label decision in
              (* A rejected reviewer must never take the shared prompt, even
                 briefly. Claim it after the check but before waking the adapter. *)
              let claim () =
                installation_current app () &&
                Slack_tool_approval.claim_slack_settlement ~prompt ~actor:user_id ~outcome_label
              in
              match
                Keeper_tool_approval_registry.settle_reviewed ~reviewer ~claim
                  ~base_path:base_dir approval_registry ~keeper_name
                  ~tool_call_id:prompt.tool_call_id ~approval_id registry_decision
              with
              | Review_pending -> retry ()
              | Reviewer_unauthorized -> refuse ()
              | Claim_lost -> from_current_socket ~app already_decided
              | Settled ->
                Log.Server.info
                  "Slack tool approval settled keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                  keeper_name prompt.tool_call_name approval_id
                  (Slack_tool_approval.decision_to_string decision)
                  user_id;
                schedule_update ~opaque_suffix:":update" ~outcome_label
                  ~actor:(Some user_id);
                Ok Gw.Durable_accepted
              | No_waiter ->
                late ~on_missing:(fun claim -> if claim () then expired () else already_decided ())
              | Question_obsolete -> expired ()))

(* The ephemeral a writer the sender gate turns away is told, posted on the
   Keeper's lane like every other notice of the gateway. *)

let tell_sender ~ingress ~post_ephemeral ~keeper_name ~channel_id ~thread_ts ~event_id ~user_id
    ~after_notice text =
  let run () =
    (match post_ephemeral ~channel_id ~user_id ?thread_ts ~text () with
     | Ok () -> ()
     | Error _ ->
       Log.Server.warn "Slack sender notice failed keeper=%s channel=%s event=%s"
         keeper_name channel_id event_id);
    after_notice ()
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
(* Slack guest and owner admissions                                  *)
(* ---------------------------------------------------------------- *)

(* The verified socket's workspace is independent of the sender's own.
   A wrapper can omit its team, but cannot redirect this installation. *)
let receiver_team (app : gateway_app) ~event_team_id ~gateway_team_id =
  let agrees = Option.fold ~none:true ~some:(String.equal app.team_id) in
  if agrees event_team_id && agrees gateway_team_id && not (String.equal app.team_id "")
  then Some app.team_id
  else None

let guest_place ~app ~conversation ~event_team_id ~gateway_team_id ~channel_id =
  let team_id = receiver_team app ~event_team_id ~gateway_team_id in
  match conversation with
  | Some (Gw.Direct_message | Gw.App_home_messages) -> Slack_sender_access.Direct_message team_id
  | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) | None ->
    Slack_sender_access.Channel { team_id; channel_id }

(* Reading Slack or committing the observation can outlive a registration.
   The old observation cannot authorize delivery to the replacement. *)
let admission_current ?(writer = Owner_message) ~(app : gateway_app) ~user_id ~channel_id ~team_id ~event_team_id
    (admission : message_admission) =
  let place =
    guest_place ~app ~conversation:admission.conversation ~event_team_id
      ~gateway_team_id:team_id ~channel_id
  in
  match
    Slack_sender_access.decide_saved (Runtime_account_access.keeper_access_environment ())
      ~keeper:app.keeper_name ~sender_team_id:admission.sender_team_id
      ~sender_user_id:user_id ~place ~registration:admission.registration
  with
  | Linked_and_allowed _ -> Ok (writer = Owner_message && installation_current app ())
  | Guest _ -> Ok (writer = Guest_message && installation_current app ())
  | Test_operator -> Ok (writer = Owner_message && Option.is_none admission.registration)
  | Zone_uncertain uncertain -> ingress_refusal (Authz_zone.uncertain_to_string uncertain)
  | Wrong_installation | Guest_refused _ | Not_linked | Linked_not_allowed _
  | No_access_environment -> Ok false

type admitted_reaction =
  { conversation : Gw.conversation_kind option
  ; registration : string option
  ; info : Slack_rest_client.user_info_ok
  ; reactor_team_id : string
  ; root_ts : string
  ; content : string
  ; channel_name : string option
  }

type judged_reaction =
  | Settled of Gw.ingress_receipt  (* ACKed, and no turn *)
  | Admitted_reaction of admitted_reaction

let default_reaction_reads ~(app : gateway_app) ~clock : Server_slack_reaction_turn.reads =
  let ask request =
    Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_error) (request app.bot_token)
  in
  { channel =
      (fun ~channel_id ->
        ask (fun token -> Slack_rest_client.conversations_info ~clock ~token ~channel_id ()))
  ; message =
      (fun ~channel_id ~ts ->
        ask (fun token -> Slack_rest_client.thread_message_at ~clock ~token ~channel_id ~ts ()))
  }

(* Who reacted, and where and on what. The event names
   neither the reactor's workspace nor the thread, so Slack is asked. Nothing
   of the reaction is kept yet. A read that fails refuses the event, so
   Slack sends it again. *)
let judge_reaction ~(app : gateway_app) ~team_id ~user_directory ~clock ~base_dir ~conversation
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
  match user_directory with
  | None ->
    (* No directory: nothing can say who reacted. *)
    ignored Gw.Sender_unjudged
  | Some directory ->
    let keeper_name = app.keeper_name in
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
       (* A guest can send messages. Reactions never grant a turn. *)
       (match
          Server_slack_sender_gate.gate ~base_path:base_dir ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:None
            ~keeper_name ~channel_id ~event_id:event_ts ~user_id
            ~sender_team_id:(Some reactor_team_id)
            ~place:
              (guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
        with
        | Server_slack_sender_gate.Turned_away { receipt; notice = _ }, _ -> settled receipt
        | Server_slack_sender_gate.Admitted, registration ->
          let* page =
            from_slack "conversations.replies" (reads.message ~channel_id ~ts:message_ts)
          in
          (match Server_slack_reaction_turn.thread_root ~message_ts page with
           | None ->
             (* Slack has no such message now: nothing to answer under. *)
             ignored Gw.Observational_event
           | Some root_ts ->
             Ok
               (Admitted_reaction
                  { conversation
                  ; registration
                  ; info
                  ; reactor_team_id
                  ; root_ts
                  ; content = Server_slack_reaction_turn.content reaction
                  ; channel_name =
                      (match conversation with
                       | Some (Gw.Direct_message | Gw.App_home_messages) -> None (* Slack names none. *)
                       | None | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) ->
                         resolve_channel_name ~clock ~base_dir ~app ~channel_id)
                  }))))

(* Records the reaction and hands it to the Keeper's queue. An event Slack
   sends again gives the first row back, so its operation has the same id,
   text and thread, and the queue takes it once. No turn mark is placed: the
   message is the Keeper's own, and without [external_message_id] neither the
   receipt nor the turn's later states have one to mark. *)
let accept_reaction ~(app : gateway_app) ~team_id ~dispatch_for_delivery ~base_dir ~event_team_id
    ~(admission : message_admission)
    (admitted : admitted_reaction) (reaction : Server_slack_reaction_turn.t) =
  let keeper_name = app.keeper_name in
  let { Server_slack_reaction_turn.channel_id; user_id; _ } = reaction in
  let conversation = admitted.conversation in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  let user_name =
    remembered_user_name ~base_dir ~user_id
      (Slack_user_directory.label_of_user_info admitted.info)
  in
  let urgency =
    match conversation with
    | Some (Gw.Direct_message | Gw.App_home_messages) -> Keeper_external_attention.Direct_message
    | None
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)
      -> Keeper_external_attention.Mention
  in
  let* (original : Keeper_external_attention.item) =
    record_reaction_attention ~base_dir ~keeper_name ~team_id
      ~admission:(admission_metadata ~app admission)
      ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
      ~channel_name:admitted.channel_name ~root_ts:admitted.root_ts ~user_name
      ~content:admitted.content ~urgency reaction
    |> retryable
  in
  let* route = original_route original in
  let dedupe_key = Server_slack_reaction_turn.attention_key reaction in
  let* team_id, channel_name, root_ts =
    match original.conversation.surface with
    | Surface_ref.Slack { team_id = saved; channel_id = channel; channel_name; thread_ts = Some root_ts }
      when route = Triggered_route && String.equal channel_id channel
        && String.equal original.keeper_name keeper_name && String.equal original.dedupe_key dedupe_key
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key dedupe_key)
        && String.equal original.source_label State.channel && original.external_message = None
        && String.equal original.conversation.conversation_id (slack_conversation_id ~channel_id)
        && String.equal original.content_preview admitted.content
        && original.actor.actor_id = Some user_id && original.actor.authority = Keeper_chat_store.External
        && Option.for_all (fun team -> String.equal team (Option.value saved ~default:app.team_id)) team_id ->
      Ok (saved, channel_name, root_ts)
    | Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
    | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
      ingress_refusal "original reaction attention does not match this Slack reaction"
  in
  let* admission = read_admission ~app ~sender_team_id:(Some admitted.reactor_team_id) original.metadata in
  match admission with
  | None -> ingress_refusal "no matching committed Slack reaction admission"
  | Some saved when not (Option.equal String.equal saved.registration admitted.registration) ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Some saved ->
    let* current = admission_current ~app ~user_id ~channel_id ~team_id ~event_team_id saved in
    if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    else
      let registration = saved.registration in
      let* continuation_channel =
        slack_continuation ~app ~registration ~conversation:saved.conversation ~team_id ~channel_id
          ~thread_ts:(Some root_ts) ~user_id ~sender_team_id:saved.sender_team_id
        |> retryable
      in
      (* The row is in the log now, so the table takes the thread, as for a
         message. *)
      Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name { registration; channel_id; root_ts };
      let thread_ts = Some root_ts in
      let conversation_id = slack_conversation_id ~channel_id in
      let delivery =
        { Gate_keeper_backend.continuation_channel
        ; fork_candidate = None
        ; mention_source = Gate_keeper_backend.Recorded_mentions []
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
            @ metadata_opt "slack.team_id" team_id
            @ metadata_opt "slack.thread_ts" thread_ts
        }
      in
      Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
      |> operation_receipt ~keeper_name ~operation_id

(* A person's emoji on a message this app's bot wrote (RFC
   a-keeper-uses-slack-to-the-full §3.3): a turn of the Keeper, answered in
   the message's thread. *)
let submit_reaction ~(app : gateway_app) ~team_id ~user_directory ~reads ~dispatch_for_delivery
    ~clock ~base_dir ~conversation ~event_team_id (reaction : Server_slack_reaction_turn.t) =
  Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
    Slack_observability.Reaction_added;
  (* The marks another Keeper's app puts on, told without asking Slack. *)
  if Slack_apps.bot_of_another_app ~keeper_name:app.keeper_name ~user_id:reaction.user_id then
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  else
    let* judged =
      match
        Eio.Time.with_timeout clock (Env_config_slack.read_before_ack_sec ()) (fun () ->
          Ok
            (judge_reaction ~app ~team_id ~user_directory ~clock ~base_dir ~conversation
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
      (* The read of the original message happens after the sender gate.
         A replacement during that read must leave no row or name behind. *)
      let admission =
        { conversation = admitted.conversation; registration = admitted.registration
        ; sender_team_id = Some admitted.reactor_team_id; is_app_mention = false; viewing_context = None }
      in
      let* current =
        admission_current ~app ~user_id:reaction.user_id ~channel_id:reaction.channel_id
          ~team_id ~event_team_id admission
      in
      if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
      else accept_reaction ~app ~team_id ~dispatch_for_delivery ~base_dir ~event_team_id
          ~admission admitted reaction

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
        ingress_refusal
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

(* Without the original admission, the attention row alone cannot justify a
   new delivery. A committed turn can still prove receipt. Its own source
   carries the original file IDs and any download address it once needed.
   Use it in place, never copy those fields from the retry or requeue them. *)
let confirm_recorded_operation ~base_dir ~(app : gateway_app) ~registration ~team_id ~channel_id ~thread_ts
    ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
  let module Op = Keeper_chat_operation in
  let module Payload = Keeper_chat_operation_payload in
  let keeper_name = app.keeper_name in
  let unproven () = ingress_refusal "no matching committed Slack admission" in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  let* operation_id =
    Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id ~message:ts
    |> Op.Operation_id.of_string |> retryable
  in
  let* stored =
    Keeper_owner_registry.exact_operation ~base_path:base_dir ~keeper_name operation_id
    |> Result.map_error (fun error ->
         Gw.Retryable_refusal (Keeper_owner_registry.command_error_to_string error))
  in
  match stored with
  | None -> unproven ()
  | Some operation ->
    let* source = Payload.source_of_json operation.source |> retryable in
    let* () =
      match source.continuation_channel with
      | Keeper_continuation_channel.Slack route
        when route.team_id = team_id
          && Option.equal String.equal route.registration registration
          && route.sender_team_id = sender_team_id
          && Option.for_all (String.equal app.team_id) route.direct_messages_team_id
          && String.equal route.channel_id channel_id
          && String.equal route.user_id user_id
          && route.thread_ts = Some (Option.value thread_ts ~default:ts)
          && source.conversation_id = Some original.conversation.conversation_id
          && source.external_message_id = Some ts
          && String.equal source.thread_id (Ag_ui.keeper_thread_id keeper_name) -> Ok ()
      | Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
        unproven ()
    in
    (* A terminal operation no longer has an input. Only acknowledge when
       the original body still proves its immutable admission digest. *)
    let* surface_context =
      match operation.input with
      | None -> Ok None
      | Some input ->
        let+ input = Payload.input_of_json input |> retryable in
        input.surface_context
    in
    let input =
      Payload.input_to_json ~message:original.content_preview ~user_blocks:[]
        ~turn_instructions:None ~surface_context ~attachments:[]
    in
    let* digest = Op.admission_digest ~source:operation.source ~input |> retryable in
    if String.equal digest operation.admission_digest then Ok Gw.Durable_accepted
    else unproven ()

(* Older ambient receipts have a writer on the accepted transcript row,
   and an independent durable queue receipt. Neither alone proves admission. *)
let confirm_recorded_ambient ~base_dir ~(app : gateway_app) ~registration ~team_id ~channel_id ~thread_ts
    ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
  let module Chat = Keeper_chat_store in
  let keeper_name = app.keeper_name in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  let unproven () = ingress_refusal "no matching committed ambient Slack admission" in
  let* delivery_key = ambient_delivery_key original in
  let* row_id = Chat.accepted_user_row_id ~base_dir ~keeper_name ~delivery_key |> retryable in
  let* row_id = match row_id with Some id -> Ok id | None -> unproven () in
  let* rows = Chat.load_captured_result ~base_dir ~keeper_name
      ~select:(fun row -> String.equal row.id row_id)
    |> Result.map_error (fun error -> Gw.Retryable_refusal (Chat.strict_decode_error_to_string error))
  in
  let content, _ = Chat.project_user_input ~base_dir ~keeper_name
      ~content:original.content_preview ~attachments:[] in
  let* () =
    match List.map Chat.captured_row_message rows with
    | [ { speaker = Some { speaker_id = Some speaker; speaker_authority; _ }
        ; surface = Some surface; sender_workspace_id; external_message_id; content = body; _ } ]
      when speaker_authority = Chat.External && String.equal speaker user_id
        && sender_workspace_id = sender_team_id
        && Surface_ref.equal surface original.conversation.surface
        && external_message_id = Some ts && String.equal content body ->
      Chat.confirm_user_append ~base_dir ~keeper_name ~delivery_key (Chat.Already_present { row_id })
      |> retryable
    | [] | _ :: _ -> unproven ()
  in
  (* A pending entry or unprojected receipt still distinguishes a DM
     from a channel. Ask the queue's identity check which it holds. Once
     projected, delivery evidence is keyed by event ID and stimulus kind. *)
  let module Queue = Keeper_event_queue_state in
  let event_id = original.event_id in
  let stimulus channel : Keeper_event_queue.stimulus =
    { post_id = event_id; urgency = Low; arrived_at = original.received_at
    ; payload = Connector_attention { event_id; channel } }
  in
  let* state = Keeper_registry_event_queue.durable_state_result
      ~base_path:base_dir keeper_name |> retryable in
  let continuation conversation =
    slack_continuation ~app ~registration ~conversation ~team_id ~channel_id ~thread_ts
      ~sender_team_id:None ~user_id |> retryable
  in
  let* direct = continuation (Some Gw.Direct_message) in
  let* dm = Queue.plan_admission Queue.By_event (stimulus direct) state |> retryable in
  let* channel =
    match dm with
    | Queue.Accounted_for -> Ok direct
    | Queue.Admit _ -> continuation None
  in
  let* delivered = Keeper_registry_event_queue.prior_delivery_result ~not_before:original.received_at
      ~base_path:base_dir keeper_name (stimulus channel) |> retryable in
  if delivered then Ok Gw.Durable_accepted else unproven ()

(* Both lanes finish the first observation directly. A rendered file line
   or display name must never be resubmitted as a wire message to the
   account-link or invitation-code gate. *)
let dispatch_original ~app ~writer ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
    ~base_dir ~team_id ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned
    (admission : message_admission) (original : Keeper_external_attention.item) =
  let keeper_name = original.keeper_name in
  let reply_to_thread_ts = Option.value thread_ts ~default:ts in
  Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name
    { registration = admission.registration; channel_id; root_ts = reply_to_thread_ts };
  let operation_id =
    Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id ~message:ts
  in
  let metadata =
    [ "conversation_id", original.conversation.conversation_id
    ; "external_message_id", ts
    ; "slack.channel_id", channel_id
    ; "slack.message_ts", ts
    ]
    @ metadata_opt "slack.team_id" team_id
    @ metadata_opt "slack.thread_ts" thread_ts
    @ viewing_context_metadata admission.viewing_context
    @ metadata_bool "slack.is_app_mention" admission.is_app_mention
    @ metadata_bool "slack.mentions_bot" mentioned
    @ metadata_bool "mentions_bound_keeper" mentioned
  in
  let msg : Channel_gate.inbound_message =
    { channel = State.channel
    ; channel_user_id = user_id
    (* The gate needs a nonempty label. Attention retains the actual option. *)
    ; channel_user_name = Option.value original.actor.display_name ~default:user_id
    ; channel_workspace_id = Option.value team_id ~default:""
    ; keeper_name
    ; content = original.content_preview
    ; idempotency_key = operation_id
    ; metadata
    }
  in
  let* delivery =
    slack_delivery ~app ~writer ~registration:admission.registration ~bot_user_id ~conversation:admission.conversation
      ~is_app_mention:admission.is_app_mention ~team_id ~channel_id ~channel_name
      ~reply_to_thread_ts ~user_id ~sender_team_id:admission.sender_team_id ~ts
      ~mentions:(Keeper_external_attention.authored_mentions original)
      ~source_has_attachments:(original.attachments <> Some [])
      ~attachments:(slack_file_refs original)
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
  in
  let* receipt =
    Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
    |> operation_receipt ~keeper_name ~operation_id
  in
  (match writer, receipt with
   | _, Gw.Intentionally_ignored _ | Guest_message, Gw.Durable_accepted -> ()
   | Owner_message, Gw.Durable_accepted ->
     let lane = Connector_ingress_lane.Keeper_lane keeper_name in
     let event_id = Connector_ingress_lane.{ source = "slack_triggered"; opaque_id = ts } in
     let delivery =
       match deliver with
       | Some deliver -> deliver
       | None ->
         let reaction_target =
           Server_slack_turn_reactions.target ~message_ts:ts delivery.continuation_channel
         in
         fun () -> mark_receipt ~app ~clock ~base_dir
           { channel_id; message_ts = ts; keeper_name; operation_id; reaction_target }
     in
     (* The durable operation owns the reply. This lane marks its receipt. *)
     match Connector_ingress_lane.submit ingress ~lane ~event_id delivery with
     | Ok () -> ()
     | Error error ->
       Log.Server.error "Slack receipt mark handoff failed after durable accept: %s"
         (Connector_ingress_lane.submit_error_to_string error));
  Ok receipt

let finish_original ~app ~writer ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
    ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id original =
  let* (team_id, channel_name), mentioned, admission =
    restore_original_source ~app ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = original_route original in
  let* current =
    match admission with
    | None -> Ok (writer = Owner_message) (* Receipt inspection only. *)
    | Some saved when not (Option.equal String.equal saved.registration registration) -> Ok false
    | Some saved -> admission_current ~writer ~app ~user_id ~channel_id ~team_id ~event_team_id saved
  in
  if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  else
    match route, admission with
    | Triggered_route, Some admission ->
      dispatch_original ~app ~writer ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock ~base_dir
        ~team_id ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned admission original
    | Ambient_route, Some _ when writer = Guest_message ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    | Ambient_route, Some admission ->
      finish_ambient_original ~base_dir ~app ~registration:admission.registration ~keeper_name:app.keeper_name
        ~conversation:admission.conversation ~team_id ~channel_id ~thread_ts ~ts ~user_id
        ~sender_team_id:admission.sender_team_id original
    | Triggered_route, None ->
      confirm_recorded_operation ~base_dir ~app ~registration ~team_id ~channel_id ~thread_ts ~ts
        ~user_id ~sender_team_id original
    | Ambient_route, None ->
      confirm_recorded_ambient ~base_dir ~app ~registration ~team_id ~channel_id ~thread_ts ~ts
        ~user_id ~sender_team_id original
    (* Someone else's post keeps its own route. Whoever wrote it cannot turn
       it into a request or an observation of their own. *)
    | Owner_mention_route, (Some _ | None) ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

let submit_event ~(app : gateway_app) ?prior_join ?deliver ?team_id ?user_directory ?bot_user_id
    ~context_cache
    ?approval_registry ?approval_late_store
    ?approval_operator_keeper_authorized
    ?edit_message ?post_ephemeral ?reaction_reads ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  let ephemeral authorize =
    Option.value post_ephemeral ~default:(default_post_ephemeral ~app ~clock) ~authorize
  in
  let edit authorize =
    Option.value edit_message ~default:(default_edit_message ~app ~authorize ~clock)
  in
  (* A writer's name is looked up and written down only for an event the
     sender gate admits, so nothing of a writer turned away is kept. *)
  let named ev = remember_resolved_names ~base_dir (resolve_event_identity ?user_directory ev) in
  let keeper_name = app.keeper_name in
  (* Both App Home events identify a viewer through event.user and the
     wrapper workspace. Neither the installation nor the gateway's team
     supplies a missing identity. Context changes have no channel id. *)
  let viewer_admitted ~user_id ~sender_team_id =
    let environment = Runtime_account_access.keeper_access_environment () in
    let place =
      Slack_sender_access.Direct_message
        (receiver_team app ~event_team_id:sender_team_id ~gateway_team_id:team_id)
    in
    let decision, registration =
      Slack_sender_access.decide_with_registration environment ~keeper:keeper_name ~sender_team_id
        ~sender_user_id:user_id ~place
    in
    match
      Server_slack_sender_gate.verdict ~path:Server_slack_sender_gate.Home
        ~asked:(Server_slack_sender_gate.asked ~environment ~keeper_name ~sender_team_id ~place)
        decision
    with
    | Server_slack_sender_gate.Admitted ->
      (match decision, registration with
       | Linked_and_allowed _, Some _ | Test_operator, None -> Ok (Some registration)
       | Linked_and_allowed _, None | Test_operator, Some _
       | (Guest _ | Guest_refused _ | Not_linked | Linked_not_allowed _ | Zone_uncertain _
         | Wrong_installation | No_access_environment), _ -> Ok None)
    | Server_slack_sender_gate.Turned_away { receipt; notice = _ } ->
      Result.map (fun _ -> None) receipt
  in
  let submit ~channel_id ~conversation ~event_team_id ~event_id ~user_id ~thread_ts
      ~sender_team_id ~text =
    let admit writer registration =
      let ev =
        match writer with
        | Owner_message -> named ev
        | Guest_message -> ev
      in
      let render = render_text ~app ~base_dir ~writer ?user_directory ?bot_user_id in
      match record_event ~app ~writer ~registration ~render ~context_cache ~clock ~base_dir ~team_id ev with
      | None -> Ok (Gw.Intentionally_ignored Gw.Bot_echo)
      | Some (Error detail) -> ingress_refusal detail
      | Some (Ok original) ->
        finish_original ~app ~writer ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
          ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts:event_id ~user_id
          ~sender_team_id original
    in
    let tell notice =
      let authorize =
        same_installation app (fun () ->
          Server_slack_sender_gate.notice_current ~keeper_name ~app_workspace:app.team_id
            ~sender_team_id ~user_id notice)
      in
      (* Resolve an invited person's display name only after their welcome,
         on this lane. A revoked grant or a replaced app cannot supply it. *)
      let after_notice () =
        match notice, sender_team_id with
        | Guest_by_code grant_id, Some sender_team_id ->
          Server_slack_guest_names.learn
            ~base_path:base_dir ~team_id:app.team_id ~bot_token:app.bot_token
            ~authorize ~directory:user_directory
            { keeper_name; grant_id; sender_team_id; user_id }
        | Guest_by_code _, None | (Information _ | Linked_by_code _ | Owner_by_code _), _ -> ()
      in
      tell_sender ~ingress ~post_ephemeral:(ephemeral authorize) ~keeper_name ~channel_id
        ~thread_ts ~event_id ~user_id ~after_notice (Server_slack_sender_gate.notice_text notice)
    in
    let place =
      guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id
    in
    match
      Server_slack_sender_gate.gate ~base_path:base_dir ~path:Server_slack_sender_gate.Turn ~tell ~keeper_name
        ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text:(Some text)
    with
    | (Admitted | Guest_admitted _), registration
      when Option.exists (fun previous -> not (Option.equal String.equal previous registration)) prior_join ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    | Admitted, registration -> admit Owner_message registration
    | Guest_admitted _, (Some _ as registration) -> admit Guest_message registration
    | Guest_admitted _, None -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    | Server_slack_sender_gate.Turned_away { receipt; notice = _ }, _ -> receipt
  in
  match ev with
  | Gw.Message_create { bot_id = Some _; _ } | Gw.App_mention { bot_id = Some _; _ } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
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
  | Gw.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_stopped;
    let refused = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) in
    if not (current_control_app app ~event_team_id:team_id) then refused
    else
      let* sender = lookup_sender_team ~clock ~user_directory ~channel_id ~user_id in
      (match sender with
       | None -> refused
       | Some sender_team_id ->
         let current () =
           if not (current_control_app app ~event_team_id:team_id) then Ok None
           else
             Slack_sender_access.may_stop_own (Runtime_account_access.keeper_access_environment ())
               ~keeper:keeper_name ~sender_team_id:sender ~sender_user_id:user_id
               ~place:(Channel { team_id; channel_id })
         in
         match current () with
         | Error detail -> ingress_refusal detail
         | Ok None -> refused
         | Ok (Some registration) ->
           let authorize () =
             Result.map (Slack_sender_access.same_registration (Some registration)) (current ())
           in
           stop_agent_session ~app ~base_dir ~user_id ~sender_team_id ~registration ~authorize
             ~channel_id ~thread_ts ~pressed_at:event_ts)
  | Gw.Feedback_given
      { feedback; channel_id; message_ts; team_id; user_id; user_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Feedback_given;
    (* This rating is a metric only. The Socket Mode receipt went out before
       dispatch. An unverified rating contributes nothing to the count. *)
    let count =
      if not (String.equal keeper_name feedback.keeper_name) then false
      else match admit_control app ~event_team_id:team_id ~sender_team_id:user_team_id ~user_id () with
        | Ok allowed -> allowed
        | Error detail ->
          Log.Server.warn "Slack feedback owner unavailable keeper=%s: %s" keeper_name detail;
          false
    in
    if count then begin
      Slack_observability.record_feedback feedback;
      Log.Server.info "Slack feedback keeper=%s turn=%s rating=%s channel=%s message=%s"
        feedback.keeper_name
        (Ids.Turn_ref.to_string feedback.turn)
        (Slack_feedback.rating_label feedback.rating)
        channel_id message_ts
    end;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Question_submitted press
    when not (String.equal app.team_id press.user_team_id
              && current_control_app app ~event_team_id:(Some press.team_id)) ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Gw.Question_submitted press ->
    let module Answer = Keeper_ask_interaction in
    let role (saved : Keeper_continuation_channel.t) =
      match saved with
      | Slack { registration; user_id; _ }
        when String.equal user_id press.user_id
             && String.equal press.user_team_id app.team_id
             && current_control_app app ~event_team_id:(Some press.team_id) ->
        let { Slack_sender_access.decision; operator_keeper } =
          Slack_sender_access.decide_saved_presser
            (Runtime_account_access.keeper_access_environment ())
            ~keeper:keeper_name ~sender_team_id:(Some press.user_team_id)
            ~sender_user_id:press.user_id ~registration
        in
        (match decision with
         | Zone_uncertain _ -> Error ()
         | Linked_and_allowed _ | Linked_not_allowed _ | Guest _ | Guest_refused _
         | Not_linked | Test_operator | No_access_environment | Wrong_installation ->
           Ok (if operator_keeper then Slack_sender_access.role decision else Connector_laws.Outside))
      | Slack _ | Dashboard _ | Discord _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ ->
        Ok Connector_laws.Outside
    in
    let outcome =
      Answer.slack ~base_path:base_dir ~keeper_name ~app_team_id:app.team_id ~bot_user_id
        ~role ~now:(Eio.Time.now clock) press
    in
    let notify ?authorize () = question_notice ~app ~clock ?post_ephemeral ?authorize press outcome in
    if Answer.closed outcome then (
      let authorize () =
        (* A second update can follow a failed notification or rate-limit wait.
           The closed question still has to belong to this exact message. *)
        match Keeper_ask_store.same_delivery ~base_path:base_dir ~keeper_name
                ~ask_id:press.ask_id ~message_id:press.message_ts with
        | Error _ | Ok false -> false
        | Ok true ->
          (match Keeper_ask_store.rows_result ~base_path:base_dir ~keeper_name with
           | Error _ | Ok Missing_log -> false
           | Ok (Stored_rows rows) ->
             match List.assoc_opt press.ask_id rows with
             | None | Some (_, Open) -> false
             | Some (ask, (Answered_by _ | Withdrawn_because _)) ->
               match role ask.continuation with
               | Error () -> false
               | Ok who ->
                 let same_conversation = Keeper_ask_slack_message.same_conversation
                     ~app_team_id:app.team_id ~channel_id:press.channel_id ~thread_ts:press.thread_ts
                     ask.continuation in
                 Connector_laws.permit_delivery who same_conversation Connector_laws.Question_receipt)
      in
      let question_edit = Option.map (fun send ~channel_id ~ts ~text ~blocks ->
          send ~channel_id ~ts ~text ~blocks |> Result.map_error (fun reason -> Slack_rest_client.Other reason))
          edit_message in
      if not (Keeper_ask_slack_message.retire_controls ?edit:question_edit ~clock
                ~token:app.bot_token ~authorize ~channel_id:press.channel_id ~ts:press.message_ts
                ~body:press.body ~notice:(Answer.notice outcome) ~on_failure:(notify ~authorize) ()) then
        Log.Server.warn "Slack question settled but message edit failed keeper=%s" keeper_name)
    else notify ();
    (match outcome with
     | Recorded -> Ok Gw.Durable_accepted
     | Already_answered | Withdrawn | Not_authorized | Not_this_message | Invalid_answer
     | Retry | Unconfirmed -> Ok (Gw.Intentionally_ignored Gw.Observational_event))
  | Gw.Tool_approval_action { team_id; user_team_id; _ }
    when not (Option.equal String.equal team_id (Some app.team_id))
         || Option.exists (fun sender -> not (String.equal app.team_id sender)) user_team_id ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts; user_id; keeper_name = payload_keeper; approval_id
      ; decision; team_id; user_team_id } ->
    from_current_socket ~app @@ fun () ->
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
    let* { Server_slack_sender_gate.presser; operator_keeper } =
      Server_slack_sender_gate.judge_presser ~keeper_name:payload_keeper ~user_team_id ~user_id
    in
    let operator_keeper_authorized =
      match approval_operator_keeper_authorized with
      | Some authorized -> authorized
      | None -> operator_keeper
    in
    let authorize =
      private_follow_up app ~sender_team_id:user_team_id ~user_id
        (fun ~operator_keeper -> Connector_laws.Approval_update operator_keeper)
    in
    let notice_authorized =
      match Slack_tool_approval.authorize_actor ~presser ~operator_keeper_authorized
              ~clicking_user_id:user_id with
      | Authorized -> authorize
      | Unauthorized _ -> refusal_notice app
    in
    let owner_registration () =
      control_authority app ~event_team_id:team_id ~sender_team_id:user_team_id ~user_id ()
      |> Result.map (fun (admitted, live, operator) ->
        if admitted && operator then live else None)
    in
    handle_tool_approval_action ~app ~ingress ~clock ~base_dir ~user_team_id
      ~approval_registry ~approval_late_store ~presser
      ~operator_keeper_authorized ~owner_registration ~edit_message:edit ~post_ephemeral:ephemeral
      ~notice_authorized ~channel_id
      ~message_ts ~thread_ts ~user_id ~keeper_name:payload_keeper ~approval_id ~decision
  | Gw.App_home_opened { channel_id; user_id; tab; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_home_opened;
    let* opener = viewer_admitted ~user_id ~sender_team_id:event_team_id in
    Option.iter (fun registration ->
      if String.equal tab "messages" || context_entities <> [] then
        Slack_context_cache.update ?registration context_cache ~keeper_name ~team_id:event_team_id
          ~user_id context_entities)
      opener;
    Log.Server.info "Slack app_home_opened tab=%s channel=%s user=%s context_entities=%d"
      tab channel_id user_id (List.length context_entities);
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.App_context_changed { user_id; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_context_changed;
    let* () =
      match user_id with
      | None -> Ok ()
      | Some user_id ->
        let* admitted = viewer_admitted ~user_id ~sender_team_id:event_team_id in
        Option.iter (fun registration ->
          Slack_context_cache.update ?registration context_cache ~keeper_name ~team_id:event_team_id
            ~user_id context_entities) admitted;
        Ok ()
    in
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
    submit_reaction ~app ~team_id ~user_directory ~reads
      ~dispatch_for_delivery ~clock ~base_dir ~conversation ~event_team_id
      { Server_slack_reaction_turn.channel_id; message_ts; user_id; emoji; event_ts }
  | Gw.Ignored_event _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

type owner_mention =
  { owner : Slack_sender_access.registered_owner
  ; brought_by : Patchbay_connector_path.owner_mention
  }

(* Whether a cable brings this post to the Keeper (RFC
   a-cable-brings-the-posts-that-call-the-owner). The patches are read only
   for a post that calls the owner. The writer gets nothing from it: no turn,
   no guest standing. *)
let find_owner_mention ~config ~(app : gateway_app) ~conversation ~event_team_id ~gateway_team_id
    ~channel_id ~user_id ~mentioned_user_ids ~mentions_bot =
  let keeper_name = app.keeper_name in
  let* registered =
    match
      receiver_team app ~event_team_id ~gateway_team_id,
      Runtime_account_access.engine_keeper_admission keeper_name
    with
    | Some app_workspace, Registered_operator_keeper ->
      Slack_sender_access.registered_owner (Runtime_account_access.keeper_access_environment ())
        ~keeper:keeper_name ~app_workspace
      |> Result.map_error (fun uncertain ->
        Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
    | Some _, Authz_uncertain -> ingress_refusal "cannot verify Slack ambient wake eligibility"
    | Some _, (Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper) | None, _ -> Ok None
  in
  let post : (string, string) Connector_laws.channel_post =
    { post_channel = channel_id
    ; post_in_channel =
        (match (conversation : Gw.conversation_kind option) with
         | Some (Gw.Public_channel | Gw.Private_channel) -> true
         | Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages) | None -> false)
    ; post_by_person = true
    ; post_writer = user_id
    ; post_calls = mentioned_user_ids
    ; post_calls_keeper = mentions_bot
    }
  in
  match registered with
  | Some (owner : Slack_sender_access.registered_owner)
    when Connector_laws.calls_owner String.equal owner.user_id post ->
    let+ cable =
      Patchbay_connector_gate.owner_mention_cable ~config ~keeper_name ~channel_id
      |> Result.map_error (fun (_ : Patchbay_connector_gate.connector_path_shut) ->
        Gw.Retryable_refusal "cannot read which cable brings a post that calls the owner")
    in
    Option.bind cable (fun (brought_by : Patchbay_connector_path.owner_mention) ->
      match
        Connector_laws.owner_call_for String.equal String.equal (Some brought_by.channels)
          owner.user_id post
      with
      | Connector_laws.Owner_call_observed -> Some { owner; brought_by }
      | Owner_call_dropped -> None)
  | Some _ | None -> Ok None

(* The Keeper reads the post as an observation and answers in its thread. The
   route it answers with is the owner's, as for the owner's own ambient post;
   the writer is on the transcript line and in the recorded item. *)
let finish_owner_mention ~config ~base_dir ~(app : gateway_app) ~team_id ~event_team_id ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id { owner; brought_by }
    (original : Keeper_external_attention.item) =
  let* (team_id, _), _, admission =
    restore_original_source ~app ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = original_route original in
  match route, admission with
  | Owner_mention_route, Some admission
    when installation_current app ()
         && Option.equal String.equal admission.registration (Some owner.registration) ->
    let+ delivered =
      observe_original ~base_dir ~app ~registration:admission.registration
        ~keeper_name:app.keeper_name ~conversation:admission.conversation ~team_id ~channel_id
        ~ts ~user_id ~answer_user_id:owner.user_id
        ~answer_thread_ts:(Some (Option.value thread_ts ~default:ts))
        ~sender_team_id:admission.sender_team_id original
    in
    let row_id = original.event_id in
    let passed =
      Patchbay_connector_gate.record_owner_mention ~config ~keeper_name:app.keeper_name ~channel_id
        ~event_id:row_id brought_by
    in
    (match delivered with
     | Some Server_connector_attention_delivery.Enqueued ->
       passed (Patchbay_passage.Delivered { row_id = Some row_id })
     | Some Already_present -> passed (Patchbay_passage.Already_held { row_id })
     | None -> passed (Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent));
    Gw.Durable_accepted
  | (Triggered_route | Ambient_route | Owner_mention_route), (Some _ | None) ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

(* The sender gate runs before recording an ambient observation.
   A writer turned away leaves no row, stimulus, name or wake, and
   receives no notice, unless their post calls the owner and a cable brings
   it. [observe_original] decides wake eligibility. *)
let handle_ambient ~(app : gateway_app) ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock
    ~base_dir ~team_id ~channel_id ~thread_ts ~user_id ~user_name ~text ~blocks ~files ~ts
    ~mentions_bot ~mentioned_user_ids ~conversation ~event_team_id
    ~sender_team_id () =
  let keeper_name = app.keeper_name in
  (* A post a cable brings reads like a guest's message: Slack is asked for no
     name on its writer's account, and the names on record stand. *)
  let observe ~writer ~route ~registration ~finish =
    (* A malformed redelivery must not acknowledge an unfinished original.
       Only a genuinely new empty or oversized message can be ignored. *)
    let recover_or_ignore observation reason =
      let event_id = slack_attention_key ~channel_id ~ts
        |> Keeper_external_attention.event_id_of_dedupe_key in
      let* stored = Keeper_external_attention.confirm_original ~base_path:base_dir
          ~keeper_name ~event_id
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      match stored with
      | Some original -> finish original
      | None ->
        Slack_observability.record_ambient observation;
        Ok (Gw.Intentionally_ignored reason)
    in
    let user_name =
      remembered_user_name ~base_dir ~user_id
        (match writer with
         | Owner_message -> resolved_user_name ?user_directory ~user_id user_name
         | Guest_message -> user_name)
    in
    let render = render_text ~app ~base_dir ~writer ?user_directory ?bot_user_id in
    let authored_text = render text in
    let written_text = Keeper_chat_slack_blocks.shown_text ~render ~text blocks in
    let text = Gw.text_with_files ~text:written_text ~files in
    if String.equal (String.trim text) "" then
      recover_or_ignore Slack_observability.Ambient_dropped_empty Gw.Empty_message
    else if String.length text > Channel_gate.max_content_length () then
      recover_or_ignore Slack_observability.Ambient_dropped_too_long Gw.Oversized_message
    else
      let channel_name =
        match writer with
        | Owner_message -> resolve_channel_name ~clock ~base_dir ~app ~channel_id
        | Guest_message -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id
      in
      let admission = admission_metadata ~app
          { conversation; registration; sender_team_id; is_app_mention = false; viewing_context = None } in
      let* original = record_external_attention ~admission ~base_dir ~keeper_name ~team_id ~channel_id
        ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
        ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~authored_text ~text:written_text ~files
        ~mentions_bot ~route:(Slack_message_admission.route_name route)
        ~urgency:Keeper_external_attention.Ambient
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      finish original
  in
  (match
     Server_slack_sender_gate.gate ~base_path:base_dir ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:(Some text)
       ~keeper_name ~channel_id ~event_id:ts ~user_id ~sender_team_id
       ~place:(guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
   with
   | Server_slack_sender_gate.Turned_away { receipt = Error _ as refused; notice = _ }, _ -> refused
   | Server_slack_sender_gate.Turned_away { receipt = Ok _ as ignored; notice = _ }, _ ->
     let config = Workspace.default_config base_dir in
     let* mention =
       find_owner_mention ~config ~app ~conversation ~event_team_id ~gateway_team_id:team_id
         ~channel_id ~user_id ~mentioned_user_ids ~mentions_bot
     in
     (match mention with
      | None -> ignored
      | Some ({ owner; brought_by } as mention) ->
        (match Patchbay_connector_gate.owner_mention_withheld ~config brought_by with
         | Some reason ->
           (* The gate is shut. The record names the message by the id it
              would have, and nothing of the message is kept. *)
           let event_id =
             slack_attention_key ~channel_id ~ts
             |> Keeper_external_attention.event_id_of_dedupe_key
           in
           Patchbay_connector_gate.record_owner_mention ~config ~keeper_name ~channel_id ~event_id
             brought_by (Patchbay_passage.Not_delivered reason);
           ignored
         | None ->
           observe ~writer:Guest_message ~route:Owner_mention_route ~registration:(Some owner.registration)
             ~finish:(finish_owner_mention ~config ~base_dir ~app ~team_id ~event_team_id
                        ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id mention)))
   | Server_slack_sender_gate.Admitted, registration ->
     observe ~writer:Owner_message ~route:Ambient_route ~registration
       ~finish:(finish_original ~app ~writer:Owner_message ~registration ~bot_user_id ~deliver:None ~ingress ~dispatch_for_delivery ~clock
                  ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id))

let submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache:_ ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create {channel_id; thread_ts; user_id; user_name; text; blocks; ts;
      mentions_bot; mentioned_user_ids; bot_id=None; files; conversation; team_id=event_team_id; sender_team_id; _} ->
    handle_ambient ~app ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock ~base_dir ~team_id
      ~channel_id ~thread_ts ~user_id ~user_name ~text ~blocks ~files ~ts
      ~mentions_bot ~mentioned_user_ids ~conversation ~event_team_id ~sender_team_id ()
  | Gw.Message_create {bot_id=Some _;_} | Gw.App_mention _ ->
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Agent_session_stopped _ | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _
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

(* A person's reply in a channel thread that does not mention this app's bot
   (RFC a-keeper-has-its-own-slack-app §3.5). It is a turn when the
   app's Keeper has joined the thread (this app's bot opened it, or the
   Keeper received a turn under this registration) and the reply mentions no other app's bot.
   Otherwise it is ambient. Only an operator Keeper can wake on it.

   A guest and an owner each join a thread under their own registration.
   Revocation, a new invitation or another app cannot inherit the join. *)
let submit_thread_message ~(app : gateway_app) ?deliver ?team_id ?user_directory ?bot_user_id
    ~context_cache ?post_ephemeral ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts = Some root_ts; parent_user_id; mentioned_user_ids; conversation
      ; team_id = event_team_id; bot_id = None; user_id; sender_team_id; _ } -> (
    let opened_by_this_bot =
      match bot_user_id, parent_user_id with
      | Some bot, Some parent -> String.equal bot parent
      | Some _, None | None, (Some _ | None) -> false
    in
    (* RFC a-keeper-has-its-own-slack-app §3.5: a reply that mentions
       another app's bot is for that app's Keeper; here it is ambient. *)
    let addressed_elsewhere =
      List.exists
        (fun user_id -> Slack_apps.bot_of_another_app ~keeper_name:app.keeper_name ~user_id)
        mentioned_user_ids
    in
    let keeper_name = app.keeper_name in
    let turn ?prior_join () =
      submit_event ~app ?prior_join ?deliver ?team_id ?user_directory ?bot_user_id
        ~context_cache ?post_ephemeral ingress ~dispatch_for_delivery ~clock ~base_dir ev
    in
    let ambient () =
      submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id
        ~context_cache ingress ~dispatch_for_delivery ~clock ~base_dir ev
    in
    if addressed_elsewhere then ambient ()
    else if opened_by_this_bot then turn ()
    else
      match
        Slack_sender_access.decide_with_registration
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id
          ~place:(guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
      with
      | (Slack_sender_access.Guest _ | Slack_sender_access.Linked_and_allowed _
         | Slack_sender_access.Test_operator), registration ->
        let* joined =
          Server_slack_joined_threads.joined ~base_dir ~keeper_name { registration; channel_id; root_ts }
          |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
        in
        if joined then turn ~prior_join:registration () else ambient ()
      | (Slack_sender_access.Not_linked | Slack_sender_access.Linked_not_allowed _
        | Slack_sender_access.Guest_refused _ | Slack_sender_access.Zone_uncertain _
        | Slack_sender_access.No_access_environment | Slack_sender_access.Wrong_installation), _ -> ambient ())
  | Gw.Message_create { thread_ts = None; _ }
  | Gw.Message_create { bot_id = Some _; _ }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ ->
    (* Unreachable: the FSM hands over only a person's channel thread reply
       ([Slack_gateway_state.Emit_thread_message]). *)
    Log.Server.error "Slack thread lane got an event that is not a person's thread reply";
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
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

(* How long a Slack app waits before it opens again, from [slack_socket] in
   runtime.toml. *)
let reconnect_waits () : Gw.reconnect_waits =
  { first_wait_sec = Env_config_slack.reconnect_first_wait_sec ()
  ; max_wait_sec = Env_config_slack.reconnect_max_wait_sec ()
  }
;;

(* A Keeper's own app reads its bot before it opens (RFC
   a-keeper-has-its-own-slack-app §3.3 step 2): [auth.test] for the bot user,
   workspace and bot id and the workspace name, then [bots.info] for the app
   the bot token belongs to and the bot's name. A failure that may pass is
   retried in the app's own fiber. The scopes Slack names for the token are
   written before [bots.info]: without [users:read] that call closes the app,
   and its card should still say what the token holds. *)
let keeper_bot_identity ~clock ~bot_token ~on_scopes =
  let sleep = Eio.Time.sleep clock in
  let waits = reconnect_waits () in
  Server_slack_open_call.identify
    ~on_scopes
    ~auth_test:(fun () ->
      Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep ~call:(fun () ->
        Slack_rest_client.auth_test ~clock ~token:bot_token ()))
    ~bots_info:(fun ~bot_id ->
      Server_slack_open_call.until_settled ~what:"bots.info" ~waits ~sleep ~call:(fun () ->
        Slack_rest_client.bots_info ~clock ~token:bot_token ~bot_id ()))
  |> Result.map (fun bot -> bot.Server_slack_open_call.identity)

module For_testing = struct
  let after_question_ack = after_question_ack
  let from_current_socket = from_current_socket
  let submit_event = submit_event ?prior_join:None
  let with_sender_team = with_sender_team
  let submit_ambient_event = submit_ambient_event
  let submit_thread_message = submit_thread_message
  (* A message without files: the Keeper reads what was written. *)
  let record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id ~channel_name
      ~thread_ts ~ts ~user_id ~user_name ~content ~mentions_bot ~route ~urgency =
    record_external_attention ~admission:[] ~activity_team_id:None ~base_dir ~keeper_name ~team_id
      ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~authored_text:content ~text:content
      ~files:[] ~mentions_bot ~route ~urgency
  let resolve_event_identity = resolve_event_identity
end

(* ---------------------------------------------------------------- *)
(* Start                                                            *)
(* ---------------------------------------------------------------- *)

let workspace_moved =
  "Slack gateway workspace changed; reconnect its owner before accepting events"

(* One app's socket. Its events reach the receiving sites with this app's
   Keeper, bot and token (RFC a-keeper-has-its-own-slack-app §3.3). *)
let run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
    ~app ~(identity : Slack_socket_client.identity) ~app_token ?initial ?team_id ?user_directory () =
  let bot_user_id = Some identity.bot.Slack_app.bot_user_id in
  let with_config submit ev =
    let config = Mcp_server.workspace_config state in
    if not (String.equal config.Workspace.base_path gateway_base_path) then
      ingress_refusal workspace_moved
    else
      from_current_socket ~app @@ fun () ->
      let* ev = with_sender_team ~clock ?user_directory ev in
      (* A users.info lookup may have yielded during an app replacement. *)
      from_current_socket ~app @@ fun () ->
      submit
        ~dispatch_for_delivery:(fun delivery ->
          Gate_keeper_backend.accept_connector ~delivery ~clock ~config)
        ~base_dir:config.base_path ev
  in
  Slack_socket_client.run ~sw ~env ~identity ~app_token ?initial
    ~ping_every_s:(Env_config_slack.ping_interval_sec ())
    ~reconnect_waits:(reconnect_waits ())
    ~trigger_policy:current_trigger_policy
    ~on_event:
      (after_question_ack ~app ~clock ~bot_user_id
         (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
            submit_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
              ~dispatch_for_delivery ~clock ~base_dir ev)))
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

let approval_ingress () =
  Stdlib.Mutex.protect controller_mu (fun () ->
    match !supervisor_state with
    | Running sup -> Some sup.ingress
    | Never_started | Stopped -> None)
;;

let keeper_controllers : (string, fiber_controller) Hashtbl.t = Hashtbl.create 8
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime_config_projection.config_commit_order option ref = ref None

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
  active_keepers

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

type launch =
  | From_file of (string * Server_slack_keeper_apps.tokens)
  | From_save of Server_slack_app_token_check.checked

let assignment = function
  | From_file pair -> pair
  | From_save checked -> checked.keeper_name, checked.tokens

let run_keeper_gateway_on_switch ~is_stopped ~sw ~env ~state ~ingress ~clock
    ~gateway_base_path ~context_cache launch =
  let keeper_name, tokens = assignment launch in
  Log.Server.info "starting the Slack app of keeper=%s" keeper_name;
  try
    let checked =
      match launch with
      | From_file _ ->
        Slack_apps.verify_file_bot ~keeper_name ~bot_token:tokens.bot_token
          ~identify:(keeper_bot_identity ~clock)
        |> Option.map (Result.map (fun bot -> bot, None))
      | From_save checked -> Some (Ok (checked.bot.identity, Some checked.opening))
    in
    match checked with
    | None -> ()
    | Some (Error error) ->
      if not (is_stopped ()) then begin
        (* RFC §3.3: a failure that does not pass closes the app. *)
        Slack_apps.set_connection ~keeper_name (Gw.Failed (Slack_app.Rejected error));
        Log.Server.error "Slack app of keeper=%s closed before opening: %s" keeper_name
          (Slack_app.call_error_to_string error)
      end
    | Some (Ok (bot, initial)) ->
      if not (is_stopped ()) then begin
        Slack_apps.set_workspace_id ~keeper_name (Some bot.team_id);
        learn_channel_names ~sw ~clock ~keeper_name ~bot_token:tokens.bot_token;
        learn_usergroup_names ~sw ~clock ~base_dir:gateway_base_path ~keeper_name
          ~bot_token:tokens.bot_token;
        run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
          ~app:{ keeper_name; team_id = bot.team_id; bot_token = tokens.bot_token }
          ~identity:{ Slack_socket_client.keeper_name; bot }
          ~app_token:tokens.app_token ?initial ~team_id:bot.team_id
          ~user_directory:(user_directory_of ~clock ~bot_token:tokens.bot_token) ()
      end
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    if not (is_stopped ()) then begin
      (* Nothing receives for this app any more: its status says so. *)
      Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error "Slack app gateway of keeper=%s crashed: %s" keeper_name
        (Printexc.to_string exn)
    end

let start_supervised_keeper_gateway (sup : supervisor) launch =
  let keeper_name, _ = assignment launch in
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
                      ~context_cache:sup.context_cache launch)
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

let reload_keeper_app_locked ~state (checked : Server_slack_app_token_check.checked) =
  let keeper_name = checked.keeper_name in
  match Env_config_slack.unavailable_reason () with
  | Some reason ->
    stop_keeper_controller ~keeper_name;
    Error reason
  | None ->
    stop_keeper_controller ~keeper_name;
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Bot_checked { bot_token = checked.tokens.bot_token; bot = checked.bot.identity });
    Slack_apps.set_granted_scopes ~keeper_name checked.bot.granted_scopes;
    let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
    match current with
    | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
      let gateway_base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      start_supervised_keeper_gateway { sup with state; gateway_base_path } (From_save checked);
      Ok ()
    | Never_started ->
      Log.Server.info
        "Slack app of keeper=%s updated in state without an active gateway supervisor"
        keeper_name;
      Ok ()
    | Running _ | Stopped ->
      Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error
        "Slack app of keeper=%s saved, but gateway supervisor is stopped or unavailable"
        keeper_name;
      Error
        "Slack gateway supervisor is unavailable; app configuration was saved \
         but its live socket could not be started"

let reload_keeper_app ~state checked =
  (* [sup.sw] and each Keeper's [child_sw] belong to the owner domain, while
     HTTP routes may execute on the isolated serving domain. Dispatch switch
     operations onto the owner domain and await prior fiber teardown before
     updating [Slack_apps] and spawning the replacement fiber. *)
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      reload_keeper_app_locked ~state checked))

let stop_keeper_app ~keeper_name =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_keeper_controller ~keeper_name;
      Slack_apps.remove_keeper_app ~keeper_name))

(* RFC a-keeper-has-its-own-slack-app §3.1, §3.7: what each app file becomes,
   once per start. Each app that does not start says why in the log and in
   the connector's error ({!Slack_apps.keeper_app_problems}). *)
let load_keeper_apps ~state =
  match Server_slack_keeper_apps.load ~config:(Mcp_server.workspace_config state) with
  | Error detail ->
    Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread detail ] [];
    Log.Server.error "Slack app files unread; no Keeper app starts: %s" detail;
    []
  | Ok { decisions; stray_files; reservations } ->
    Slack_apps.set_keeper_apps ~reservations
      ~folder_problems:(List.map (fun name -> Slack_apps.Stray_file name) stray_files)
      (List.map
         (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
            match decision with
            | Server_slack_keeper_apps.Refused refusal -> (keeper_name, Slack_apps.Not_starting refusal)
            | Server_slack_keeper_apps.Starts { bot_token; _ } ->
              (keeper_name, Slack_apps.Starting { bot_token }))
         decisions);
    List.iter
      (fun name -> Log.Server.error "Slack app file %s names no Keeper; it is not opened" name)
      stray_files;
    List.filter_map
      (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
         match decision with
         | Server_slack_keeper_apps.Refused refusal ->
           Log.Server.error "Slack app of keeper=%s not started: %s" keeper_name
             (Slack_app.refusal_to_string refusal);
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
  List.iter (fun pair -> start_supervised_keeper_gateway sup (From_file pair)) keeper_apps

let set_enabled ?commit_order ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      let superseded =
        match commit_order, !last_enabled_commit_order with
        | Some order, Some prev -> Runtime_config_projection.compare_config_commit_order order prev < 0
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
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
          Ok ()
        end
      end))

let prepare_without_gateway ~state =
  (* stdio restores the same Owner queues, but runs no socket. Load the
     Keeper apps and close each one: no socket receives its hello. *)
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
  match Env_config_slack.connector_state () with
  | Disabled | Invalid_configuration _ ->
    Slack_apps.set_keeper_apps ~folder_problems:[] []
  | Enabled ->
    List.iter
      (fun (keeper_name, _) ->
        Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable))
      (load_keeper_apps ~state)

let start_gateways ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_all_controllers ();
    let clock = Eio.Stdenv.clock env in
    let context_cache =
      Slack_context_cache.create ~max_entries:(Env_config_slack.context_max_entries ()) ()
    in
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
