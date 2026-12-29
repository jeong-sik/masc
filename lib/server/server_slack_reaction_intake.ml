module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

type admitted_reaction =
  { conversation : Gw.conversation_kind option
  ; registration : string option
  ; info : Slack_rest_client.user_info_ok
  ; reactor_team_id : string
  ; root_ts : string
  ; content : string
  ; channel_label : Server_slack_original_messages.channel_label option
  }

type judged_reaction =
  | Settled of Gw.ingress_receipt  (* ACKed, and no turn *)
  | Admitted_reaction of admitted_reaction

let default_reaction_reads ~(app : Server_slack_gateway_app.gateway_app) ~clock : Server_slack_reaction_turn.reads =
  let ask request =
    Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_error) (request app.Server_slack_gateway_app.bot_token)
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
   of the reaction is kept yet. Failed identity and thread reads ask Slack
   to send the event again. A missing channel label alone is harmless. *)
let judge_reaction ~(app : Server_slack_gateway_app.gateway_app) ~user_directory ~base_dir ~conversation ~before_label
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
  (* Only a missing conversation kind makes this read mandatory. If a
     label is needed too, use the same answer, including an absent name. *)
  let channel_info = lazy (
    let* info = reads.channel ~channel_id in
    if String.equal info.channel_id channel_id then Ok info
    else Error "Slack returned a different channel")
  in
  let* conversation =
    match conversation with
    | Some (_ : Gw.conversation_kind) -> Ok conversation
    | None ->
      let* (channel : Slack_rest_client.conversation_info_ok) =
        from_slack "conversations.info" (Lazy.force channel_info)
      in
      (match channel.is_im with
       | Some true -> Ok (Some Gw.Direct_message)
       | Some false | None -> Ok None)
  in
  match Option.map (fun directory -> Slack_user_directory.user_info directory ~user_id) user_directory with
  | None | Some (Error Slack_user_directory.Different_user) -> ignored Gw.Sender_unjudged
  | Some (Error (Slack_user_directory.Lookup_failed error)) ->
    from_slack "users.info" (Error (Format.asprintf "%a" Slack_rest_client.pp_error error))
  | Some (Ok info) ->
    let keeper_name = app.Server_slack_gateway_app.keeper_name in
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
          Server_slack_sender_gate.gate ~direct_mention:false ~base_path:base_dir ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:None
            ~keeper_name ~channel_id ~event_id:event_ts ~user_id
            ~sender_team_id:(Some reactor_team_id)
            ~place:
              (Server_slack_original_dispatch.guest_place ~app ~conversation ~event_team_id ~channel_id)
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
             let admitted =
               { conversation; registration; info; reactor_team_id; root_ts
               ; content = Server_slack_reaction_turn.content reaction
               ; channel_label = None }
             in
             before_label admitted;
             let label =
               Server_slack_original_messages.prepare_channel_name
                 ~writer:Server_slack_keeper_queue_entry.Owner_message ~conversation
                 ~base_dir ~app ~channel_id ~read:(fun () -> Result.to_option (Lazy.force channel_info))
             in
             Ok (Admitted_reaction { admitted with channel_label = Some label }))))

(* Records the reaction and hands it to the Keeper's queue. An event Slack
   sends again gives the first row back, so its operation has the same id,
   text and thread, and the queue takes it once. No turn mark is placed: the
   message is the Keeper's own, and without [external_message_id] neither the
   receipt nor the turn's later states have one to mark. *)
let accept_reaction ~(app : Server_slack_gateway_app.gateway_app) ~dispatch_for_delivery ~base_dir ~event_team_id
    ~(admission : Server_slack_original_messages.message_admission)
    (admitted : admitted_reaction) (reaction : Server_slack_reaction_turn.t) =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let { Server_slack_reaction_turn.channel_id; user_id; _ } = reaction in
  let conversation = admitted.conversation in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  let user_name =
    let display = Slack_user_directory.display_of_profile ~team_id:None ~user_id (Some admitted.info) in
    Keeper_connector_names.slack_person_name ~base_dir ~team_id:display.workspace ~user_id display.label
  in
  let urgency =
    match conversation with
    | Some (Gw.Direct_message | Gw.App_home_messages) -> Keeper_external_attention.Direct_message
    | None
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)
      -> Keeper_external_attention.Mention
  in
  let* (original : Keeper_external_attention.item) =
    let channel_name =
      Option.bind admitted.channel_label Server_slack_original_messages.remember_channel_name
    in
    Server_slack_original_messages.record_reaction_attention ~app ~base_dir ~admission
      ~channel_name ~root_ts:admitted.root_ts ~user_name
      ~content:admitted.content ~urgency reaction
    |> retryable
  in
  let* route = Server_slack_original_messages.original_route original in
  let dedupe_key = Server_slack_reaction_turn.attention_key reaction in
  let* channel_name, root_ts =
    match original.conversation.surface with
    | Surface_ref.Slack { team_id; channel_id = channel; channel_name; thread_ts = Some root_ts }
      when route = Server_slack_original_messages.Triggered_route && String.equal channel_id channel
        && String.equal original.keeper_name keeper_name && String.equal original.dedupe_key dedupe_key
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key dedupe_key)
        && String.equal original.source_label State.channel && original.external_message = None
        && String.equal original.conversation.conversation_id (Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id)
        && String.equal original.content_preview admitted.content
        && original.actor.actor_id = Some user_id && original.actor.authority = Keeper_chat_store.External
        && team_id = Some app.team_id ->
      Ok (channel_name, root_ts)
    | Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
    | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
      Server_slack_gateway_app.ingress_refusal "original reaction attention does not match this Slack reaction"
  in
  let* saved = Server_slack_original_messages.read_admission ~app ~sender_team_id:(Some admitted.reactor_team_id) original.metadata in
  if not (Option.equal String.equal saved.Server_slack_original_messages.registration admitted.registration) then
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  else
    let* current = Server_slack_original_dispatch.admission_current ~app ~user_id ~channel_id ~event_team_id saved in
    if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    else
      let registration = saved.Server_slack_original_messages.registration in
      let* continuation_channel =
        Server_slack_keeper_queue_entry.slack_continuation ~app ~registration ~conversation:saved.Server_slack_original_messages.conversation ~channel_id
          ~thread_ts:(Some root_ts) ~user_id ~sender_team_id:saved.Server_slack_original_messages.sender_team_id
        |> retryable
      in
      (* The row is in the log now, so the table takes the thread, as for a
         message. *)
      Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name { registration; channel_id; root_ts };
      let thread_ts = Some root_ts in
      let conversation_id = Server_slack_keeper_queue_entry.slack_conversation_id ~channel_id in
      let delivery =
        { Gate_keeper_backend.continuation_channel
        ; fork_candidate = None
        ; mention_source = Gate_keeper_backend.Recorded_mentions []
        ; surface = Surface_ref.Slack { team_id = Some app.team_id; channel_id; channel_name; thread_ts }
        ; conversation_id = Some conversation_id
        ; external_message_id = None
        ; attachments = []
        ; workspace_id = Some app.team_id
        }
      in
      let operation_id = Server_slack_reaction_turn.operation_id reaction in
      let msg : Channel_gate.inbound_message =
        { channel = State.channel
        ; channel_user_id = user_id
        ; channel_user_name = Option.value original.actor.display_name ~default:user_id
        ; channel_workspace_id = app.team_id
        ; keeper_name
        ; content = original.content_preview
        ; idempotency_key = operation_id
        ; metadata =
            [ "conversation_id", conversation_id; "slack.channel_id", channel_id
            ; "slack.team_id", app.team_id ]
            @ Server_slack_original_messages.metadata_opt "slack.thread_ts" thread_ts
        }
      in
      Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
      |> Server_slack_inbound.operation_receipt ~keeper_name ~operation_id

(* A person's emoji on a message this app's bot wrote (RFC
   a-keeper-uses-slack-to-the-full §3.3): a turn of the Keeper, answered in
   the message's thread. *)
let submit_reaction ~(app : Server_slack_gateway_app.gateway_app) ~user_directory ~reads ~dispatch_for_delivery
    ~clock ~base_dir ~conversation ~event_team_id (reaction : Server_slack_reaction_turn.t) =
  Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
    Slack_observability.Reaction_added;
  (* The marks another Keeper's app puts on, told without asking Slack. *)
  if Slack_apps.bot_of_another_app ~keeper_name:app.Server_slack_gateway_app.keeper_name ~user_id:reaction.user_id then
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  else
    (* A single deadline covers all reads. Only after the writer, access and
       original thread are known can we proceed with the ID alone. Either
       outcome must still pass the registration check below. *)
    let awaiting_label = ref None in
    let watcher () =
      Eio.Time.sleep clock (Env_config_slack.read_before_ack_sec ());
      match !awaiting_label with
      | Some admitted -> Ok (Admitted_reaction admitted)
      | None ->
        Server_slack_gateway_app.ingress_refusal
          (Printf.sprintf "reaction channel=%s message=%s: Slack did not answer in time"
             reaction.channel_id reaction.message_ts)
    in
    let* judged =
      Watched_work.run ~watcher (fun () ->
        judge_reaction ~app ~user_directory ~base_dir ~conversation
          ~before_label:(fun admitted -> awaiting_label := Some admitted)
          ~event_team_id ~reads reaction)
    in
    match judged with
    | Settled receipt -> Ok receipt
    | Admitted_reaction admitted ->
      (* The read of the original message happens after the sender gate.
         A replacement during that read must leave no row or name behind. *)
      let admission =
        { Server_slack_original_messages.conversation = admitted.conversation; registration = admitted.registration
        ; sender_team_id = Some admitted.reactor_team_id; is_app_mention = false; viewing_context = None }
      in
      let* current =
        Server_slack_original_dispatch.admission_current ~app ~user_id:reaction.user_id ~channel_id:reaction.channel_id
          ~event_team_id admission
      in
      if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
      else accept_reaction ~app ~dispatch_for_delivery ~base_dir ~event_team_id
          ~admission admitted reaction
