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
   [Connector_attention] stimulus and a best-effort wake hint. A person's
   reaction on a message the bot wrote is a turn. Other reactions are counted. *)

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

let slack_delivery ~app ~registration ~bot_user_id ~conversation ~is_app_mention ~team_id ~channel_id
    ~channel_name ~reply_to_thread_ts ~user_id ~sender_team_id ~ts ~mentions ~source_has_attachments
    ~attachments
  : (Gate_keeper_backend.connector_delivery, string) result
  =
  let open Result.Syntax in
  let eligible =
    fork_conversation ~conversation ~is_app_mention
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
  [Server_slack_joined_threads.admission_key, Yojson.Safe.to_string (`Assoc fields)]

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
  match Server_slack_joined_threads.admission_fields metadata with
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
        [ "route", "triggered"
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

let finish_ambient_original ~base_dir ~app ~registration ~keeper_name ~conversation ~team_id ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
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
  let* () =
    match Runtime_account_access.engine_keeper_admission keeper_name with
    | Registered_operator_keeper ->
      (* Only the transcript speaks for the verified writer. *)
      let* channel = slack_continuation ~app ~registration ~conversation ~team_id ~channel_id ~thread_ts ~user_id
        ~sender_team_id:None
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      Server_connector_attention_delivery.deliver ~base_path:base_dir
        ~keeper_name ~event_id:original.event_id ~channel
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
    | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper -> Ok ()
    | Authz_uncertain -> ingress_refusal "cannot verify Slack ambient wake eligibility"
  in
  Slack_observability.record_ambient Slack_observability.Ambient_recorded;
  Ok Gw.Durable_accepted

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

(* A refusal can explain how to obtain access without disclosing a
   Keeper decision. Private follow-ups also require a fresh speaker check.
   Neither callback can undo the decision already recorded on disk. *)
let same_installation (app : gateway_app) check () =
  Slack_apps.permits_delivery ~keeper_name:app.keeper_name ~token:app.bot_token
    (fun ~app_workspace -> String.equal app_workspace app.team_id && check ())

let installation_current app = same_installation app (fun () -> true)
let refusal_notice = installation_current

let from_current_socket ~app submit =
  if installation_current app () then submit ()
  else Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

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
    let admitted =
      Connector_laws.admit_control (Slack_sender_access.role decision)
        (current_control_app app ~event_team_id)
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

let schedule_suggested_prompts ~(app : gateway_app) ~authorize ?set_suggested_prompts ~ingress ~clock
    ~base_dir ~channel_id ~keeper_name ~context_entities () =
  let token = app.bot_token in
  let send =
    match set_suggested_prompts with
    | Some fn -> fn
    | None ->
      fun ~token ~channel_id ~title ~prompts ->
        Slack_chat_stream.set_suggested_prompts ~authorize ~clock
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
             { file_id; name = file.name; mimetype = file.media_type; size = file.bytes; url = None }
           :: refs )
       | None | Some _ -> seen, refs)
    (Ids.empty, []) (Option.value ~default:[] original.attachments)
  |> snd
  |> List.rev

let record_inbound ~(app : gateway_app) ~registration ~context_cache ~clock
    ~base_dir ~team_id ~event_team_id ~channel_id
    ~thread_ts ~user_id ~sender_team_id ~user_name ~text ~authored_text ~written_text ~files ~ts ~mentions_bot
    ~is_app_mention ~conversation ~context_entities =
  let keeper_name = app.keeper_name in
  let effective_context_entities =
    match context_entities, is_app_mention, conversation with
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
  let channel_name = resolve_channel_name ~clock ~base_dir ~app ~channel_id in
  record_external_attention ~admission ~base_dir ~keeper_name ~team_id ~channel_id
    ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~authored_text ~text:written_text ~files
    ~mentions_bot:(mentions_bot || is_app_mention) ~route:"triggered" ~urgency

(* The mark a message gets when its Keeper's queue takes it, as on Discord:
   the turn posts the answer when it runs, so the queue receipt is not text.
   The turn's later states replace it (Server_slack_turn_reactions). *)
let receipt_reaction = Server_slack_turn_reactions.reaction Server_slack_turn_reactions.Received

type reply_failure =
  | Reply_too_long
  | Reply_app_unreachable of Slack_app.token_error
  | Reply_not_sent of Slack_rest_client.error

let reply_failure_to_string = function
  | Reply_too_long -> "the guest answer exceeds one Slack message"
  | Reply_app_unreachable error -> Slack_app.token_error_to_string error
  | Reply_not_sent error -> Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error error

(* The bot token of the Keeper's own app: a Keeper whose app is gone or not
   open has none, and nothing else stands in for it. *)
let send_reply ~authorize ~keeper_name ~clock ~channel_id ~thread_ts ~text =
  match Slack_apps.bot_token_for ~keeper_name with
  | Error error -> Error (Reply_app_unreachable error)
  | Ok token ->
    let current () = Slack_apps.permits_delivery ~keeper_name ~token authorize in
    let module Reply = Keeper_chat_slack.Guest_reply in
    let post body = Slack_rest_client.post_message_body ~authorize:current ~clock ~token body in
    Reply.send ~channel:channel_id ~thread_ts ~post ~text
    |> Result.map_error (function
      | Reply.Too_long -> Reply_too_long
      | Reply.Send_failed error -> Reply_not_sent error)

let send_ephemeral ~authorize ~keeper_name ~clock ~channel_id ~user_id ~thread_ts ~text =
  match Slack_apps.bot_token_for ~keeper_name with
  | Error error -> Error (Reply_app_unreachable error)
  | Ok token ->
    let current () = Slack_apps.permits_delivery ~keeper_name ~token authorize in
    Slack_rest_client.post_ephemeral ~authorize:current ~clock ~token ~channel_id ~user_id ?thread_ts ~text ()
    |> Result.map_error (fun error -> Reply_not_sent error)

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

let record_event ~app ~registration ~context_cache ~clock
    ~base_dir ~team_id (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts; user_id; user_name; text; figures; ts; mentions_bot
      ; bot_id; files; conversation; team_id = event_team_id; parent_user_id = _
      ; mentioned_user_ids = _; context_entities; sender_team_id } -> (
    (* Files posted with no message arrive with [text] empty; the files are
       then the whole message. Both lanes compose the same body. *)
    let authored_text = text in
    let written_text = Keeper_chat_slack.with_figures ~figures authored_text in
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
        (record_inbound ~app ~registration ~context_cache ~clock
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
      { channel_id; thread_ts; user_id; text; figures; ts; bot_id = None; files; team_id = event_team_id
      ; sender_team_id } ->
    let authored_text = text in
    let written_text = Keeper_chat_slack.with_figures ~figures authored_text in
    let text = Gw.text_with_files ~text:written_text ~files in
    Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
      Slack_observability.App_mention;
    Some
      (record_inbound ~app ~registration ~context_cache ~clock
         ~base_dir ~team_id ~event_team_id ~channel_id
         ~thread_ts ~user_id ~sender_team_id ~user_name:None ~text ~authored_text ~written_text ~files ~ts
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

let resolve_event_identity ?user_directory (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = resolved_user_name ?user_directory ~user_id user_name }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev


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
let render_text ~(app : gateway_app) ~base_dir ?user_directory ?bot_user_id text =
  let keeper_name = app.keeper_name in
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

let remember_resolved_names ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) ->
    Gw.Message_create
      { message with user_name = remembered_user_name ~base_dir ~user_id user_name }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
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

(* A person pressed the stop button of an agent session (RFC
   a-slack-app-is-one-keepers-agent §3.3). The session is the Keeper's whose
   app received the press. The stop itself reaches only that Keeper's work
   whose source answers this thread. A store that cannot answer withholds
   the ACK so Slack sends the stop again. *)
let stop_agent_session ~(app : gateway_app) ~base_dir ~user_id ~registration ~authorize
    ~channel_id ~thread_ts ~pressed_at =
  let keeper_name = app.keeper_name in
  match
    Server_slack_session_stop.stop ~base_path:base_dir ~keeper_name ~team_id:app.team_id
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
      | None, Not_authorized -> refusal_notice app
      | None, (Recorded | Already_answered | Withdrawn | Not_this_message | Invalid_answer
              | Retry | Unconfirmed) ->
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
let handle_tool_approval_action ~(app : gateway_app) ~ingress ~clock ~base_dir
    ~approval_registry ~approval_late_store ~presser
    ~operator_keeper_authorized ~check_registration ~edit_message ~post_ephemeral ~channel_id
    ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision =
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
  let expired_notice = "이미 처리되었거나 만료된 도구 승인 요청입니다." in
  let earlier_registration_notice =
    "Slack 앱을 다시 연결하기 전에 시작한 작업이라 여기서 답할 수 없습니다. 아직 기다리고 있으면 대시보드에서 그 작업을 중지하고 다시 요청하세요."
  in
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
           (* The prompt carries the registration of the original turn. Read
              permission before claiming that exact prompt, outside the CAS. *)
           let current = check_registration prompt.registration in
           let* allowed =
             current () |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
           in
           if not allowed then (
             Log.Server.info
               "Slack tool approval ignored: prompt of an earlier registration keeper=%s approval_id=%s channel=%s"
               keeper_name approval_id channel_id;
             send_ephemeral ~reply_thread_ts ~text:earlier_registration_notice;
             Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed))
           else
           let authorize () = Result.value (current ()) ~default:false in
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
               if authorize () then
               match edit_message authorize ~channel_id ~ts:message_ts ~text ~blocks with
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
                 ~now:(Eio.Time.now clock)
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
                Slack_tool_approval.claim_late_settlement ~now:(Eio.Time.now clock) ~prompt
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
                  (Slack_tool_approval.claim_slack_settlement ~prompt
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
                else if authorize () && try_remember_late () then (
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

(* At boot the runner itself wakes the inboxes. On hot enable or app
   registration, a previous wake may have found no app to answer with.
   The runner waits for verification outside its shared slots. *)
let wake_guest_inbox ~base_path ~keeper_name =
  match Atomic.get guest_runner with
  | Not_running -> ()
  | Running wake ->
    let engine_name = keeper_name in
    if Sys.file_exists (Keeper_slack_guest_inbox.path ~base_path ~engine_name) then
      wake ~engine_name
;;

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
let admission_current ~(app : gateway_app) ~user_id ~channel_id ~team_id ~event_team_id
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
  | Linked_and_allowed _ -> Ok (installation_current app ())
  | Test_operator -> Ok (Option.is_none admission.registration)
  | Zone_uncertain uncertain -> ingress_refusal (Authz_zone.uncertain_to_string uncertain)
  | Wrong_installation | Guest _ | Guest_refused _ | Not_linked | Linked_not_allowed _
  | No_access_environment -> Ok false

(* The [received] row of an admitted guest's message. The event id is the
   one the Keeper's attention record would give the same message, so the
   [message] and [app_mention] events of one mention are one row. A
   channel message is its guest's conversation in its thread, whose root
   is the message itself when it opens one (the Keeper answers in that
   thread); a direct message, and a message in the app's Messages tab, is
   the conversation of its channel (RFC a-keeper-answers-its-slack-guests
   §3.5). *)
let guest_received ~keeper_name ~grant_id ~conversation ~team_id ~channel_id ~thread_ts ~ts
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
let guest_joined_thread ~base_dir ~keeper_name ~grant_id ~team_id ~channel_id ~root_ts =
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
          Ok (Keeper_slack_guest_inbox.joined_thread inbox ~grant_id ~team_id ~channel_id ~thread_ts:root_ts)))

(* An admitted guest's message goes to the Keeper's guest inbox, not to its
   attention record or its chat queue, and Slack is ACKed only once the row
   is written. A message with no text is not written: the guest is told
   that only text is answered. A message longer than a connector message
   may be is not written either, and nothing is told, as on the owner's
   turn path. What the guest is told is a guest notice, through the
   gate's [tell]. *)
let receive_guest ~app ~base_dir ~tell ~user_directory ~bot_user_id ~keeper_name ~grant_id
    ~conversation ~event_team_id ~gateway_team_id ~channel_id ~thread_ts ~ts ~user_id
    ~sender_team_id ~text ~figures =
  let tell notice = tell (Server_slack_sender_gate.Information (Server_slack_guest_notice.text notice)) in
  let grant = Authz_types.Slack_guest_grant_id.to_string grant_id in
  let text = render_text ~app ~base_dir ?user_directory ?bot_user_id text
    |> Keeper_chat_slack.with_figures ~figures in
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
          guest_received ~keeper_name ~grant_id ~conversation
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

(* A reaction the Keeper is to be asked about, with everything read from
   Slack for it. *)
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
       (* The path that takes no guest and tells nothing: the guest inbox
          holds messages, and a notice for an emoji is noise. *)
       (match
          Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:None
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
         Eio.Time.with_timeout clock (Env_config_slack.read_before_ack_sec ()) (fun () ->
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
let dispatch_original ~app ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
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
    slack_delivery ~app ~registration:admission.registration ~bot_user_id ~conversation:admission.conversation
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
  (match receipt with
   | Gw.Intentionally_ignored _ -> ()
   | Gw.Durable_accepted ->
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

let finish_original ~app ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
    ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id original =
  let* (team_id, channel_name), mentioned, admission =
    restore_original_source ~app ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = original_route original in
  let* current =
    match admission with
    | None -> Ok true (* Receipt inspection only. *)
    | Some saved when not (Option.equal String.equal saved.registration registration) -> Ok false
    | Some saved -> admission_current ~app ~user_id ~channel_id ~team_id ~event_team_id saved
  in
  if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  else
    match route, admission with
    | Triggered_route, Some admission ->
      dispatch_original ~app ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock ~base_dir
        ~team_id ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned admission original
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

type prior_join =
  | Owner_join of string option
  | Guest_join of Authz_types.Slack_guest_grant_id.t

let submit_event ~(app : gateway_app) ?prior_join ?deliver ?team_id ?user_directory ?bot_user_id
    ~context_cache ?set_suggested_prompts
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
      ~sender_team_id ~text ~figures =
    let admit registration =
      let ev = render_event_text ~app ~base_dir ?user_directory ?bot_user_id (named ev) in
      match record_event ~app ~registration ~context_cache ~clock ~base_dir ~team_id ev with
      | None -> Ok (Gw.Intentionally_ignored Gw.Bot_echo)
      | Some (Error detail) -> ingress_refusal detail
      | Some (Ok original) ->
        finish_original ~app ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
          ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts:event_id ~user_id
          ~sender_team_id original
    in
    let tell notice =
      let authorize =
        same_installation app (fun () ->
          Server_slack_sender_gate.notice_current ~keeper_name ~app_workspace:app.team_id
            ~sender_team_id ~user_id notice)
      in
      tell_sender ~ingress ~post_ephemeral:(ephemeral authorize) ~keeper_name ~channel_id
        ~thread_ts ~event_id ~user_id (Server_slack_sender_gate.notice_text notice)
    in
    let place =
      guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id
    in
    match
      Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Turn ~tell ~keeper_name
        ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text:(Some text)
    with
    | Server_slack_sender_gate.Admitted, registration ->
      (match prior_join with
       | None -> admit registration
       | Some (Owner_join scope) when Option.equal String.equal scope registration -> admit registration
       | Some (Owner_join _ | Guest_join _) -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed))
    | Server_slack_sender_gate.Guest_admitted grant_id, _ ->
      let permitted = function
        | None -> true
        | Some (Guest_join grant) -> Authz_types.Slack_guest_grant_id.equal grant grant_id
        | Some (Owner_join _) -> false
      in
      if not (permitted prior_join) then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
      else
        receive_guest ~app ~base_dir ~tell ~user_directory ~bot_user_id ~keeper_name ~grant_id
          ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id ~thread_ts
          ~ts:event_id ~user_id ~sender_team_id ~text ~figures
    | Server_slack_sender_gate.Turned_away { receipt; notice = _ }, _ -> receipt
  in
  match ev with
  | Gw.Message_create { bot_id = Some _; _ } | Gw.App_mention { bot_id = Some _; _ } ->
    ignore
      (record_event ~app ~registration:None ~context_cache ~clock ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Message_create
      { channel_id; ts; bot_id = None; conversation; team_id = event_team_id; user_id; thread_ts
      ; sender_team_id; text; figures; _ } ->
    submit ~channel_id ~conversation ~event_team_id ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id ~text ~figures
  | Gw.App_mention
      { channel_id; ts; bot_id = None; user_id; thread_ts; team_id = event_team_id; sender_team_id
      ; text; figures; _ } ->
    (* Slack sends app_mention only from conversations the app was invited
       to; a direct message arrives as message.im instead. *)
    submit ~channel_id ~conversation:None ~event_team_id ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id ~text ~figures
  | Gw.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_stopped;
    let current = control_authority app ~event_team_id:team_id ~sender_team_id:team_id ~user_id in
    (match current () with
     | Error detail -> ingress_refusal detail
     | Ok (false, _, _) | Ok (true, None, _) -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
     | Ok (true, Some registration, _) ->
       let authorize () =
         Result.map (fun (admitted, live, _) ->
           admitted && Slack_sender_access.same_registration (Some registration) live) (current ())
       in
       stop_agent_session ~app ~base_dir ~user_id ~registration ~authorize ~channel_id ~thread_ts
         ~pressed_at:event_ts)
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
    when not (current_control_app app ~event_team_id:team_id)
         || Option.exists (fun sender -> not (String.equal app.team_id sender)) user_team_id ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts; user_id; keeper_name = payload_keeper; approval_id
      ; decision; team_id; user_team_id } ->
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
    let post_ephemeral =
      match Slack_tool_approval.authorize_actor ~presser ~operator_keeper_authorized
              ~clicking_user_id:user_id with
      | Authorized -> ephemeral authorize
      | Unauthorized _ -> ephemeral (refusal_notice app)
    in
    let check_registration original () =
      control_authority app ~event_team_id:team_id ~sender_team_id:user_team_id ~user_id ()
      |> Result.map (fun (admitted, live, operator) ->
        admitted && operator && Slack_sender_access.same_registration original live)
    in
    handle_tool_approval_action ~app ~ingress ~clock ~base_dir
      ~approval_registry ~approval_late_store ~presser
      ~operator_keeper_authorized ~check_registration ~edit_message:edit ~post_ephemeral ~channel_id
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
    if Option.is_some opener && String.equal tab "messages"
       && not (String.equal (String.trim channel_id) "")
    then begin
      let authorize =
        same_installation app (fun () ->
          let place = Slack_sender_access.Direct_message
              (receiver_team app ~event_team_id ~gateway_team_id:team_id) in
          let decision =
            Slack_sender_access.decide_saved (Runtime_account_access.keeper_access_environment ())
              ~keeper:keeper_name ~sender_team_id:event_team_id ~sender_user_id:user_id
              ~place ~registration:(Option.join opener)
          in
          Connector_laws.permit_delivery (Slack_sender_access.role decision)
            (Option.equal String.equal event_team_id (Some app.team_id))
            Connector_laws.Home_suggestions)
      in
      schedule_suggested_prompts ~app ?set_suggested_prompts ~ingress ~clock
        ~authorize ~base_dir ~channel_id ~keeper_name ~context_entities ()
    end;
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
    ignore
      (record_event ~app ~registration:None ~context_cache ~clock ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

(* The sender gate runs before recording an ambient observation.
   A writer turned away leaves no row, stimulus, name or wake, and
   receives no notice. [finish_ambient_original] decides wake eligibility. *)
let handle_ambient ~(app : gateway_app) ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock
    ~base_dir ~team_id ~channel_id ~thread_ts ~user_id ~user_name ~text ~figures ~files ~ts
    ~mentions_bot ~conversation ~event_team_id
    ~sender_team_id () =
  let keeper_name = app.keeper_name in
  (match
     Server_slack_sender_gate.gate ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:(Some text)
       ~keeper_name ~channel_id ~event_id:ts ~user_id ~sender_team_id
       ~place:(guest_place ~app ~conversation ~event_team_id ~gateway_team_id:team_id ~channel_id)
   with
   | Server_slack_sender_gate.Turned_away { receipt; notice = _ }, _ -> receipt
   | Server_slack_sender_gate.Admitted, registration ->
     let finish =
       finish_original ~app ~registration ~bot_user_id ~deliver:None ~ingress ~dispatch_for_delivery ~clock
         ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id
     in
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
         (resolved_user_name ?user_directory ~user_id user_name)
     in
     let authored_text = render_text ~app ~base_dir ?user_directory ?bot_user_id text in
     let written_text = Keeper_chat_slack.with_figures ~figures authored_text in
     let text = Gw.text_with_files ~text:written_text ~files in
     if String.equal (String.trim text) "" then
       recover_or_ignore Slack_observability.Ambient_dropped_empty Gw.Empty_message
     else if String.length text > Channel_gate.max_content_length () then
       recover_or_ignore Slack_observability.Ambient_dropped_too_long Gw.Oversized_message
     else
       let channel_name = resolve_channel_name ~clock ~base_dir ~app ~channel_id in
       let admission = admission_metadata ~app
           { conversation; registration; sender_team_id; is_app_mention = false; viewing_context = None } in
       let* original = record_external_attention ~admission ~base_dir ~keeper_name ~team_id ~channel_id
         ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
         ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~authored_text ~text:written_text ~files
         ~mentions_bot ~route:"ambient" ~urgency:Keeper_external_attention.Ambient
         |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
       finish original)

let submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache:_ ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create {channel_id; thread_ts; user_id; user_name; text; figures; ts;
      mentions_bot; bot_id=None; files; conversation; team_id=event_team_id; sender_team_id; _} ->
    handle_ambient ~app ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock ~base_dir ~team_id
      ~channel_id ~thread_ts ~user_id ~user_name ~text ~figures ~files ~ts
      ~mentions_bot ~conversation ~event_team_id ~sender_team_id ()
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

   A reply in a thread the Keeper has not joined, and that mentions no
   other app's bot, goes to the guest inbox only when its writer is a guest
   of the Keeper and called the Keeper in that thread under the same grant (RFC
   a-keeper-answers-its-slack-guests §3.1): the guest calls the Keeper once
   per thread. The writer is judged first, without a notice, and the guest
   inbox is read only for a guest, so every other writer's reply keeps the
   ambient route and no failure of the inbox reaches it. *)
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
      | Slack_sender_access.Guest { grant; _ }, _ ->
        let* guest_called =
          guest_joined_thread ~base_dir ~keeper_name ~grant_id:grant
            ~team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
            ~channel_id ~root_ts
        in
        (* A joined thread establishes the destination only. Recheck the
           account and handle reserved codes before writing any guest row. *)
        if guest_called then turn ~prior_join:(Guest_join grant) () else ambient ()
      | (Slack_sender_access.Linked_and_allowed _ | Slack_sender_access.Test_operator), registration ->
        let* joined =
          Server_slack_joined_threads.joined ~base_dir ~keeper_name { registration; channel_id; root_ts }
          |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
        in
        if joined then turn ~prior_join:(Owner_join registration) () else ambient ()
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
  let wake_guest_inbox = wake_guest_inbox
  let from_current_socket = from_current_socket
  let submit_event = submit_event ?prior_join:None
  let with_sender_team = with_sender_team
  let submit_ambient_event = submit_ambient_event
  let submit_thread_message = submit_thread_message
  let suggested_prompts_for_keeper = suggested_prompts_for_keeper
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
      wake_guest_inbox ~base_path:gateway_base_path ~keeper_name;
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

let start_supervisor_for_host ~resuming (host : host_runtime) =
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
  List.iter (fun pair -> start_supervised_keeper_gateway sup (From_file pair)) keeper_apps;
  if resuming then
    List.iter (fun (keeper_name, _) ->
      wake_guest_inbox ~base_path:gateway_base_path ~keeper_name) keeper_apps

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
                if not already_running then start_supervisor_for_host ~resuming:true host;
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
      | Enabled -> start_supervisor_for_host ~resuming:false host)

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
