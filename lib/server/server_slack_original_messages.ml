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

(* A reaction checks its registration again after its Slack reads. Until
   then, keep a newly learned name out of both directories. *)
type channel_label =
  | Unchanged of string option
  | Learned of string * (unit -> unit)

let remember_channel_name = function
  | Unchanged name -> name
  | Learned (name, remember) -> remember (); Some name
;;

let prepare_channel_name ~writer ~conversation ~base_dir
    ~(app : Server_slack_gateway_app.gateway_app) ~channel_id ~read =
  let module Channels = Keeper_slack_channel_names in
  (* Capture this opening before a lookup can yield. A guest may use
     the app's own label but never reads the workspace or calls Slack. *)
  let team_id = app.team_id in
  let directory = Channels.for_app ~keeper_name:app.keeper_name ~team_id in
  let remember name =
    Option.iter (fun book -> Channels.remember book ~channel_id ~name) directory
  in
  let from_slack () =
    (* A DM may already have a local label, but conversations.info has
       no channel name to add for it. Do not infer the kind from an ID. *)
    match conversation with
    | Some (Gw.Direct_message | Gw.App_home_messages) -> None
    | None | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) ->
      Option.bind (read ()) (fun (info : Slack_rest_client.conversation_info_ok) ->
        if String.equal info.channel_id channel_id && info.is_im <> Some true
        then Option.bind info.channel_name Keeper_connector_names.sanitize_display_name
        else None)
  in
  match writer, Option.bind directory (fun book -> Channels.lookup book ~channel_id) with
  | Server_slack_keeper_queue_entry.Guest_message, known -> Unchanged known
  | Owner_message, (Some _ as known) -> Unchanged known
  | Owner_message, None ->
    match Keeper_connector_names.recall_slack_channel ~base_dir ~team_id:(Some team_id) ~channel_id with
    | Some name -> Learned (name, fun () -> remember name)
    | None ->
      match from_slack () with
      | None -> Unchanged None
      | Some name ->
        Learned (name, fun () ->
          Keeper_connector_names.remember_slack_channels ~base_dir ~team_id [ channel_id, name ];
          remember name)
;;

let resolve_channel_name ~writer ~conversation ~clock ~base_dir
    ~(app : Server_slack_gateway_app.gateway_app) ~channel_id =
  (* The label is optional. A failed lookup before the acknowledgement
     leaves the ID in place and a later message can try again. *)
  let read () =
    let answer = Server_slack_names.channel_before_ack ~clock (fun ~timeout_sec ->
      Slack_rest_client.conversations_info ~clock ~timeout_sec ~token:app.bot_token ~channel_id ())
    in
    Option.bind answer Result.to_option
  in
  prepare_channel_name ~writer ~conversation ~base_dir ~app ~channel_id ~read
  |> remember_channel_name
;;

let slack_attention_surface ~(app : Server_slack_gateway_app.gateway_app) ~channel_id ~channel_name ~thread_ts =
  Keeper_external_attention.Slack
    { team_id = Some app.team_id; channel_id; channel_name; thread_ts }

let slack_attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id) ts

(* What the timeline lists for the message's files: never their permalink. *)
let attention_attachments files =
  List.map
    (fun (file : Gw.inbound_file) ->
       let observed = Keeper_slack_inbound_files.slack_file_of_object file in
       Keeper_external_attention.attachment ~name:observed.name ~media_type:observed.mimetype
         ~bytes:observed.size
       |> Keeper_external_attention.with_file_id observed.file_id)
    files

(* Writes [item] once and gives back the row the log holds for its event:
   the first one, also when Slack sends the event again. *)
let record_original_attention ?once ?reserved_notice ?authored_text ~activity_text ~base_dir ~channel_id
    (item : Keeper_external_attention.item) =
  match Keeper_external_attention.record_original ?once ?reserved_notice ?authored_text
          ~activity_text ~base_path:base_dir item with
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
    { conversation; registration; is_app_mention; sender_team_id = writer; viewing_context }
  in
  match Slack_message_admission.fields metadata with
  | Error detail -> Server_slack_gateway_app.ingress_refusal detail
  | Ok (fields, registration) -> read fields registration

(* The timeline shows the message before its file lines, beside the files. *)
let record_external_attention ~bot_id ~(app : Server_slack_gateway_app.gateway_app) ~admission ~base_dir ~channel_id
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~reading ~files ~mentions_bot ~route ~urgency =
  let { Server_slack_names.authored_text; written_text; content; has_secondary_content; named_mentions } = reading in
  let surface =
    slack_attention_surface ~app ~channel_id ~channel_name ~thread_ts
  in
  let conversation_id = Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id in
  let dedupe_key = slack_attention_key ~channel_id ~ts in
  let event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key in
  let item : Keeper_external_attention.item =
    { event_id
    ; dedupe_key
    ; keeper_name = app.keeper_name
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
        ; "slack_team_id", app.team_id
        ]
        @ metadata_opt "slack_thread_ts" thread_ts
        @ Slack_message_admission.bot_id_metadata bot_id
        @ metadata_bool Slack_message_admission.secondary_content_key has_secondary_content
        @ Keeper_external_attention.named_mentions_metadata named_mentions
        @ admission_metadata ~app admission
    ; attachments = Some (attention_attachments files)
    }
  in
  (* The Keeper log is already scoped by base directory and Keeper. Apps
     share one handoff, even across retries, restarts or list edits. *)
  let once =
    if Option.is_some bot_id then
      Some (Slack_message_admission.bot_thread_key ~team_id:app.team_id ~channel_id ~thread_ts ~ts)
    else None
  in
  let reserved_notice =
    Option.bind once (fun _ ->
      Result.to_option (Slack_ts.of_string ts)
      |> Option.map (fun message_ts -> External_activity.Bot_thread_reserved message_ts))
  in
  record_original_attention ?once ?reserved_notice ~authored_text ~activity_text:written_text ~base_dir ~channel_id item

type message_context =
  { mentions : Keeper_external_attention.named_mention list
  ; secondary : bool option
  ; bot_id : Authz_types.Slack_bot_id.t option
  }

type context_error =
  | Attention_unavailable of Keeper_external_attention.read_error
  | Inconsistent_origin

type message_origin =
  { channel_id : string
  ; ts : string
  ; team_id : string option
  ; user_id : string
  }

let message_context { channel_id; ts; team_id; user_id } (item : Keeper_external_attention.item) =
  match item.conversation.surface, item.external_message with
  | Slack { team_id = team; channel_id = channel; _ }, Some message
    when Option.equal String.equal team_id team && String.equal channel_id channel
         && String.equal message.message_id ts && item.actor.actor_id = Some user_id ->
    let+ bot_id = Slack_message_admission.bot_id item
      |> Result.map_error (fun _ -> Inconsistent_origin) in
    { mentions = Keeper_external_attention.named_mentions item
    ; secondary = Slack_message_admission.secondary_content item.metadata
    ; bot_id }
  | (Slack _ | Discord _ | Webhook _ | Dashboard _ | Agent | Broadcast | Gate _), _ ->
    Error Inconsistent_origin
;;

let with_recorded_contexts ~base_path ~keeper_name entries =
  let key ({ channel_id; ts; _ } as origin) =
    Keeper_external_attention.event_id_of_dedupe_key (slack_attention_key ~channel_id ~ts), origin
  in
  let entries = List.map (fun (entry, origin) -> entry, Option.map key origin) entries in
  let event_ids = List.filter_map (fun (_, origin) -> Option.map fst origin) entries in
  let* items =
    match event_ids with
    | [] -> Ok []
    | first_id :: _ ->
      Keeper_external_attention.recorded_items_by_event_ids ~base_path ~keeper_name ~event_ids
      |> Result.map_error (fun error ->
        Log.Server.warn "slack: could not read originals (keeper=%s first_event_id=%s): %s"
          keeper_name first_id (Keeper_external_attention.read_error_to_string error);
        Attention_unavailable error)
  in
  (* [recorded_items_by_event_ids] already indexed the originals. It
     returns them in request order, leaving out only missing IDs. *)
  let rec collect acc entries items =
    match entries, items with
    | [], [] -> Ok (List.rev acc)
    | [], _ :: _ -> Error Inconsistent_origin
    | (entry, Some (id, origin)) :: rest, (found, item) :: tail when String.equal id found ->
      let* context = message_context origin item in
      collect ((entry, Some context) :: acc) rest tail
    | (entry, _) :: rest, _ -> collect ((entry, None) :: acc) rest items
  in
  collect [] entries items
;;

let recorded_message_context ~base_path ~keeper_name ~channel_id ~ts ~team_id ~user_id =
  match with_recorded_contexts ~base_path ~keeper_name [ (), Some { channel_id; ts; team_id; user_id } ] with
  | Ok [ (), context ] -> Ok context
  | Ok ([] | _ :: _ :: _) -> Error Inconsistent_origin
  | Error error -> Error error
;;

(* A person's emoji on a message of this app's bot. It is no message, so
   [external_message] is [None]: the message it names is the Keeper's own,
   and nobody else is to be cited for it. The thread to answer in is kept on
   the surface. *)
let record_reaction_attention ~(app : Server_slack_gateway_app.gateway_app) ~admission ~base_dir ~channel_name
    ~root_ts ~user_name ~content ~urgency (reaction : Server_slack_reaction_turn.t) =
  let channel_id = reaction.channel_id in
  let dedupe_key = Server_slack_reaction_turn.attention_key reaction in
  let item : Keeper_external_attention.item =
    { event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key
    ; dedupe_key
    ; keeper_name = app.keeper_name
    ; conversation =
        { conversation_id = Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id
        ; surface =
            slack_attention_surface ~app ~channel_id ~channel_name ~thread_ts:(Some root_ts)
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
        ; "slack_team_id", app.team_id
        ]
        @ admission_metadata ~app admission
    ; attachments = None
    }
  in
  record_original_attention ~activity_text:content ~base_dir ~channel_id item

let restore_original_source ~(app : Server_slack_gateway_app.gateway_app) ~event_team_id ~channel_id ~thread_ts ~ts
    ~user_id ~sender_team_id
    (original : Keeper_external_attention.item) =
  let* channel_name = match original.conversation.surface, original.actor.actor_id, original.external_message with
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
        && surface.team_id = Some app.team_id
        && String.equal message.message_id ts
        && message.reply_to_message_id = thread_ts
        && Surface_ref.equal message.surface original.conversation.surface ->
      Ok surface.channel_name
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
      | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _),
      (Some _ | None), (Some _ | None) ->
      Server_slack_gateway_app.ingress_refusal "original attention does not identify this Slack source and Keeper"
  in
  let* mentioned = match List.filter (fun (key, _) -> String.equal key "mentions_bot") original.metadata with
    | [(_, "true")] -> Ok true | [(_, "false")] -> Ok false
    | [] | _ :: _ -> Server_slack_gateway_app.ingress_refusal "original Slack attention has no unique boolean mention fact" in
  let* () =
    if Option.for_all (String.equal app.team_id) event_team_id then Ok ()
    else Server_slack_gateway_app.ingress_refusal "Slack event workspace differs from the original observation"
  in
  let+ admission = read_admission ~app ~sender_team_id original.metadata in
  channel_name, mentioned, admission

let ambient_delivery_key (original : Keeper_external_attention.item) =
  let+ request_id = Keeper_chat_delivery_identity.Request_id.of_string original.event_id
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  Keeper_chat_delivery_identity.Connector_message request_id

(* [answer_user_id] and [answer_thread_ts] are the account and the thread the
   turn answers with. The writer stays on the transcript line. The result is
   [None] when the observation wakes nobody. *)
let observe_original ~base_dir ~(app : Server_slack_gateway_app.gateway_app) ~registration ~conversation ~channel_id
    ~ts ~user_id ~answer_user_id ~answer_thread_ts ~sender_team_id
    (original : Keeper_external_attention.item) =
  let keeper_name = app.keeper_name in
  let* delivery_key = ambient_delivery_key original in
  let* appended = Keeper_chat_store.append_user_message_once
    ~base_dir ~keeper_name ~content:original.content_preview
    ~mention_policy:Keeper_chat_store.Supplied_mentions
    ~extra_mentions:(Keeper_external_attention.authored_mentions original)
    ~delivery_key
    ~surface:original.conversation.surface
    ~conversation_id:original.conversation.conversation_id ~external_message_id:ts
    ?sender_workspace_id:sender_team_id
    ?slack_secondary_content:(Slack_message_admission.secondary_content original.metadata)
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
      let* channel = Server_slack_keeper_queue_entry.slack_continuation ~app ~registration ~conversation ~channel_id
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

let finish_ambient_original ~base_dir ~app ~registration ~conversation ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id original =
  let+ (_ : Server_connector_attention_delivery.delivered option) =
    observe_original ~base_dir ~app ~registration ~conversation ~channel_id
      ~ts ~user_id ~answer_user_id:user_id ~answer_thread_ts:thread_ts ~sender_team_id original
  in
  Gw.Durable_accepted
