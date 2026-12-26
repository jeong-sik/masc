module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

type original_route = Slack_message_admission.route =
  | Triggered_route
  | Ambient_route
  | Owner_mention_route

let original_route original =
  Slack_message_admission.route original
  |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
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

(* ---------------------------------------------------------------- *)
(* Ambient lane (parity with the Discord gateway)                   *)
(* ---------------------------------------------------------------- *)

(* The receiving app supplies the workspace. Guests can use its in-memory
   label for this conversation but cannot initiate a lookup. *)
let resolve_channel_name ~writer ~clock ~base_dir ~(app : Server_slack_gateway_app.gateway_app)
    ~channel_id =
  let module Channels = Keeper_slack_channel_names in
  let directory = Channels.for_app ~keeper_name:app.keeper_name ~team_id:app.team_id in
  let from_workspace () =
    match
      Keeper_connector_names.recall_slack_channel ~base_dir ~team_id:(Some app.team_id) ~channel_id
    with
    | Some _ as known -> known
    | None -> (
      (* The lookup runs before the event is acknowledged, and Slack sends an
         event again when no acknowledgement comes in 3 s. It gets the same
         deadline as the other reads made before the acknowledgement. *)
      match
        Slack_rest_client.conversations_info ~clock
          ~timeout_sec:(Env_config_slack.read_before_ack_sec ()) ~token:app.Server_slack_gateway_app.bot_token
          ~channel_id ()
      with
      | Error _ ->
        (* A missing scope, a rate limit, a private channel the bot is not in,
           or no answer by the deadline. None of those stops a message: the id
           keeps standing in, and the next inbound retries. A reaction is read
           under its own deadline, which a late answer can still pass. *)
        None
      | Ok { channel_name = None; _ } -> None
      | Ok { channel_name = Some raw; _ } ->
        Option.map
          (fun name ->
             Keeper_connector_names.remember_slack_channels ~base_dir ~team_id:app.team_id
               [ channel_id, name ];
             name)
          (Keeper_connector_names.sanitize_display_name raw))
  in
  match writer, Option.bind directory (fun book -> Channels.lookup book ~channel_id) with
  | Server_slack_keeper_queue_entry.Guest_message, known -> known
  | Owner_message, (Some _ as known) -> known
  | Owner_message, None ->
    let name = from_workspace () in
    (* A lookup can yield. Only the opening that received the message
       can learn its name, even on replacement within the same team. *)
    (match directory, name with
     | Some book, Some name -> Channels.remember book ~channel_id ~name
     | _ -> ());
    name

let slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts =
  Keeper_external_attention.Slack
    { team_id; channel_id; channel_name; thread_ts }

let slack_attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id) ts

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

let admission_metadata ~(app : Server_slack_gateway_app.gateway_app) admission =
  let fields =
    [ "app_team_id", `String app.Server_slack_gateway_app.team_id
    ; Json_util.string_opt_field "registration" admission.registration
    ; Json_util.string_opt_field "sender_team_id" admission.sender_team_id
    ; Json_util.string_opt_field "channel_type"
        (Option.map Gw.channel_type_of_conversation_kind admission.conversation)
    ; "is_app_mention", `Bool admission.is_app_mention
    ; Json_util.string_opt_field "viewing_context" admission.viewing_context
    ]
  in
  [Slack_message_admission.key, Yojson.Safe.to_string (`Assoc fields)]

let read_admission ~(app : Server_slack_gateway_app.gateway_app) ~sender_team_id metadata =
  let invalid () = Server_slack_gateway_app.ingress_refusal "incomplete or invalid Slack message admission" in
  let read fields registration =
    let nullable key =
      match List.assoc_opt key fields with
      | Some `Null -> Ok None
      | Some (`String value) when String.trim value <> "" -> Ok (Some value)
      | None | Some _ -> invalid ()
    in
    let* writer = nullable "sender_team_id" in
    let* () =
      if List.assoc_opt "app_team_id" fields = Some (`String app.Server_slack_gateway_app.team_id)
         && Option.equal String.equal writer sender_team_id
      then Ok ()
      else Server_slack_gateway_app.ingress_refusal "Slack message changed writer workspace or receiving app workspace"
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
  | Error detail -> Server_slack_gateway_app.ingress_refusal detail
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
  let conversation_id = Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id in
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
        { conversation_id = Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id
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

let restore_original_source ~(app : Server_slack_gateway_app.gateway_app) ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
    ~user_id ~sender_team_id
    (original : Keeper_external_attention.item) =
  let* source = match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some stored_user, Some message
      when String.equal original.keeper_name app.Server_slack_gateway_app.keeper_name
        && String.equal original.dedupe_key (slack_attention_key ~channel_id ~ts)
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key original.dedupe_key)
        && original.actor.authority = Keeper_chat_store.External
        && String.equal original.source_label State.channel
        && String.equal original.conversation.conversation_id (Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id)
        && String.equal stored_user user_id
        && surface.thread_ts = thread_ts
        && String.equal surface.channel_id channel_id
        && String.equal message.message_id ts
        && message.reply_to_message_id = thread_ts
        && Surface_ref.equal message.surface original.conversation.surface
        && (match team_id, surface.team_id with
            | Some expected, Some observed -> String.equal expected observed
            | Some expected, None -> String.equal expected app.Server_slack_gateway_app.team_id
            | None, (Some _ | None) -> true) ->
      Ok (surface.team_id, surface.channel_name)
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
      | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _),
      (Some _ | None), (Some _ | None) ->
      Server_slack_gateway_app.ingress_refusal "original attention does not identify this Slack source and Keeper"
  in
  let* mentioned = match List.filter (fun (key, _) -> String.equal key "mentions_bot") original.metadata with
    | [(_, "true")] -> Ok true | [(_, "false")] -> Ok false
    | [] | _ :: _ -> Server_slack_gateway_app.ingress_refusal "original Slack attention has no unique boolean mention fact" in
  let* admission = read_admission ~app ~sender_team_id original.metadata in
  let* () =
    match Keeper_external_attention.activity_channel original with
    | Some (External_activity.Slack { team_id = observed })
      when Option.for_all (fun expected -> observed = Some expected) event_team_id
           && (Option.is_some admission || observed = Some app.Server_slack_gateway_app.team_id) -> Ok ()
    | None | Some (Slack _ | Discord _ | Telegram | Imessage) ->
      Server_slack_gateway_app.ingress_refusal "Slack event workspace differs from the original observation"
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
      let* channel = Server_slack_keeper_queue_entry.slack_continuation ~app ~registration ~conversation ~team_id ~channel_id
        ~thread_ts:answer_thread_ts ~user_id:answer_user_id ~sender_team_id:None
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      Server_connector_attention_delivery.deliver ~base_path:base_dir
        ~keeper_name ~event_id:original.event_id ~channel
        |> Result.map Option.some
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
    | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper -> Ok None
    | Authz_uncertain -> Server_slack_gateway_app.ingress_refusal "cannot verify Slack ambient wake eligibility"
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
