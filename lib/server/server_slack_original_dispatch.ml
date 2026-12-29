module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

let guest_place ~app ~conversation ~event_team_id ~channel_id =
  let team_id = Server_slack_gateway_app.receiver_team app ~event_team_id in
  match conversation with
  | Some (Gw.Direct_message | Gw.App_home_messages) -> Slack_sender_access.Direct_message team_id
  | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) | None ->
    Slack_sender_access.Channel { team_id; channel_id }

(* Reading Slack or committing the observation can outlive a registration.
   The old observation cannot authorize delivery to the replacement. *)
let admission_current ?(writer = Server_slack_keeper_queue_entry.Owner_message) ~(app : Server_slack_gateway_app.gateway_app) ~user_id ~channel_id ~event_team_id
    (admission : Server_slack_original_messages.message_admission) =
  let place =
    guest_place ~app ~conversation:admission.Server_slack_original_messages.conversation ~event_team_id
      ~channel_id
  in
  match
    Slack_sender_access.decide_saved (Runtime_account_access.keeper_access_environment ())
      ~keeper:app.Server_slack_gateway_app.keeper_name ~sender_team_id:admission.Server_slack_original_messages.sender_team_id
      ~sender_user_id:user_id ~place ~registration:admission.Server_slack_original_messages.registration
  with
  | Linked_and_allowed _ -> Ok (writer = Server_slack_keeper_queue_entry.Owner_message && Server_slack_gateway_app.installation_current app ())
  | Guest _ -> Ok (writer = Server_slack_keeper_queue_entry.Guest_message && Server_slack_gateway_app.installation_current app ())
  | Test_operator -> Ok (writer = Server_slack_keeper_queue_entry.Owner_message && Option.is_none admission.Server_slack_original_messages.registration)
  | Zone_uncertain uncertain -> Server_slack_gateway_app.ingress_refusal (Authz_zone.uncertain_to_string uncertain)
  | Mention_path_unread error ->
    Result.map (fun _ -> false) (Server_slack_sender_gate.mention_failure error)
  | Wrong_installation | Guest_refused _ | Not_linked | Linked_not_allowed _
  | No_access_environment -> Ok false

(* Both lanes finish the first observation directly. A rendered file line
   or display name must never be resubmitted as a wire message to the
   account-link or invitation-code gate. *)
let dispatch_original ~(app : Server_slack_gateway_app.gateway_app) ~writer ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
    ~base_dir ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned
    (admission : Server_slack_original_messages.message_admission) (original : Keeper_external_attention.item) =
  let keeper_name = original.keeper_name in
  let reply_to_thread_ts = Option.value thread_ts ~default:ts in
  Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name
    { registration = admission.Server_slack_original_messages.registration; channel_id; root_ts = reply_to_thread_ts };
  let operation_id =
    Keeper_fork_dialogue.slack_operation ~team:app.team_id ~channel:channel_id ~message:ts
  in
  let metadata =
    [ "conversation_id", original.conversation.conversation_id
    ; "external_message_id", ts
    ; "slack.channel_id", channel_id
    ; "slack.message_ts", ts
    ; "slack.team_id", app.team_id
    ]
    @ Server_slack_original_messages.metadata_opt "slack.thread_ts" thread_ts
    @ Server_slack_inbound.viewing_context_metadata admission.Server_slack_original_messages.viewing_context
    @ Server_slack_original_messages.metadata_bool "slack.is_app_mention" admission.Server_slack_original_messages.is_app_mention
    @ Server_slack_original_messages.metadata_bool "slack.mentions_bot" mentioned
    @ Server_slack_original_messages.metadata_bool "mentions_bound_keeper" mentioned
  in
  let msg : Channel_gate.inbound_message =
    { channel = State.channel
    ; channel_user_id = user_id
    (* The gate needs a nonempty label. Attention retains the actual option. *)
    ; channel_user_name = Option.value original.actor.display_name ~default:user_id
    ; channel_workspace_id = app.team_id
    ; keeper_name
    ; content = original.content_preview
    ; idempotency_key = operation_id
    ; metadata
    }
  in
  let* delivery =
    Server_slack_keeper_queue_entry.slack_delivery ~app ~writer ~registration:admission.Server_slack_original_messages.registration ~bot_user_id ~conversation:admission.Server_slack_original_messages.conversation
      ~is_app_mention:admission.Server_slack_original_messages.is_app_mention ~channel_id ~channel_name
      ~reply_to_thread_ts ~user_id ~sender_team_id:admission.Server_slack_original_messages.sender_team_id ~ts
      ~mentions:(Keeper_external_attention.authored_mentions original)
      (* A fork handles the sender's own text only. A preview needs the
         full route so its secondary writer reaches the session record. *)
      ~source_has_attachments:(original.attachments <> Some []
        || Slack_message_admission.secondary_content original.metadata <> Some false)
      ~attachments:(Server_slack_inbound.slack_file_refs original)
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
  in
  let* receipt =
    Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
    |> Server_slack_inbound.operation_receipt ~keeper_name ~operation_id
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
         fun () -> Server_slack_inbound.mark_receipt ~app ~clock ~base_dir
           { channel_id; Server_slack_inbound.message_ts = ts; keeper_name; operation_id; reaction_target }
     in
     (* The durable operation owns the reply. This lane marks its receipt. *)
     match Connector_ingress_lane.submit ingress ~lane ~event_id delivery with
     | Ok () -> ()
     | Error error ->
       Log.Server.error "Slack receipt mark handoff failed after durable accept: %s"
         (Connector_ingress_lane.submit_error_to_string error));
  Ok receipt

let finish_original ~app ~writer ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
    ~base_dir ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id original =
  let* channel_name, mentioned, admission =
    Server_slack_original_messages.restore_original_source ~app ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = Server_slack_original_messages.original_route original in
  let* current =
    if Option.equal String.equal admission.Server_slack_original_messages.registration registration
    then admission_current ~writer ~app ~user_id ~channel_id ~event_team_id admission
    else Ok false
  in
  if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  else
    match route with
    | Server_slack_original_messages.Triggered_route ->
      dispatch_original ~app ~writer ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock ~base_dir
        ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned admission original
    | Server_slack_original_messages.Ambient_route when writer = Server_slack_keeper_queue_entry.Guest_message ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    | Server_slack_original_messages.Ambient_route ->
      Server_slack_original_messages.finish_ambient_original ~base_dir ~app ~registration
        ~conversation:admission.Server_slack_original_messages.conversation ~channel_id ~thread_ts ~ts ~user_id
        ~sender_team_id:admission.Server_slack_original_messages.sender_team_id original
    (* Someone else's post keeps its own route. Whoever wrote it cannot turn
       it into a request or an observation of their own. *)
    | Server_slack_original_messages.Owner_mention_route ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
