module State = Channel_gate_slack_state
module Gw = Slack_gateway_state
open Result.Syntax

let guest_place ~app ~conversation ~event_team_id ~gateway_team_id ~channel_id =
  let team_id = Server_slack_gateway_app.receiver_team app ~event_team_id ~gateway_team_id in
  match conversation with
  | Some (Gw.Direct_message | Gw.App_home_messages) -> Slack_sender_access.Direct_message team_id
  | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message) | None ->
    Slack_sender_access.Channel { team_id; channel_id }

(* Reading Slack or committing the observation can outlive a registration.
   The old observation cannot authorize delivery to the replacement. *)
let admission_current ?(writer = Server_slack_keeper_queue_entry.Owner_message) ~(app : Server_slack_gateway_app.gateway_app) ~user_id ~channel_id ~team_id ~event_team_id
    (admission : Server_slack_original_messages.message_admission) =
  let place =
    guest_place ~app ~conversation:admission.Server_slack_original_messages.conversation ~event_team_id
      ~gateway_team_id:team_id ~channel_id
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
  | Wrong_installation | Guest_refused _ | Not_linked | Linked_not_allowed _
  | No_access_environment -> Ok false

(* Without the original admission, the attention row alone cannot justify a
   new delivery. A committed turn can still prove receipt. Its own source
   carries the original file IDs and any download address it once needed.
   Use it in place, never copy those fields from the retry or requeue them. *)
let confirm_recorded_operation ~base_dir ~(app : Server_slack_gateway_app.gateway_app) ~registration ~team_id ~channel_id ~thread_ts
    ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
  let module Op = Keeper_chat_operation in
  let module Payload = Keeper_chat_operation_payload in
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let unproven () = Server_slack_gateway_app.ingress_refusal "no matching committed Slack admission" in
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
          && Option.for_all (String.equal app.Server_slack_gateway_app.team_id) route.direct_messages_team_id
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
let confirm_recorded_ambient ~base_dir ~(app : Server_slack_gateway_app.gateway_app) ~registration ~team_id ~channel_id ~thread_ts
    ~ts ~user_id ~sender_team_id (original : Keeper_external_attention.item) =
  let module Chat = Keeper_chat_store in
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let retryable result = Result.map_error (fun detail -> Gw.Retryable_refusal detail) result in
  let unproven () = Server_slack_gateway_app.ingress_refusal "no matching committed ambient Slack admission" in
  let* delivery_key = Server_slack_original_messages.ambient_delivery_key original in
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
    Server_slack_keeper_queue_entry.slack_continuation ~app ~registration ~conversation ~team_id ~channel_id ~thread_ts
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
    (admission : Server_slack_original_messages.message_admission) (original : Keeper_external_attention.item) =
  let keeper_name = original.keeper_name in
  let reply_to_thread_ts = Option.value thread_ts ~default:ts in
  Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name
    { registration = admission.Server_slack_original_messages.registration; channel_id; root_ts = reply_to_thread_ts };
  let operation_id =
    Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id ~message:ts
  in
  let metadata =
    [ "conversation_id", original.conversation.conversation_id
    ; "external_message_id", ts
    ; "slack.channel_id", channel_id
    ; "slack.message_ts", ts
    ]
    @ Server_slack_original_messages.metadata_opt "slack.team_id" team_id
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
    ; channel_workspace_id = Option.value team_id ~default:""
    ; keeper_name
    ; content = original.content_preview
    ; idempotency_key = operation_id
    ; metadata
    }
  in
  let* delivery =
    Server_slack_keeper_queue_entry.slack_delivery ~app ~writer ~registration:admission.Server_slack_original_messages.registration ~bot_user_id ~conversation:admission.Server_slack_original_messages.conversation
      ~is_app_mention:admission.Server_slack_original_messages.is_app_mention ~team_id ~channel_id ~channel_name
      ~reply_to_thread_ts ~user_id ~sender_team_id:admission.Server_slack_original_messages.sender_team_id ~ts
      ~mentions:(Keeper_external_attention.authored_mentions original)
      ~source_has_attachments:(original.attachments <> Some [])
      ~attachments:(Server_slack_inbound.slack_file_refs original)
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
  in
  let* receipt =
    Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg
    |> Server_slack_inbound.operation_receipt ~keeper_name ~operation_id
  in
  (match writer, receipt with
   | _, Gw.Intentionally_ignored _ | Server_slack_keeper_queue_entry.Guest_message, Gw.Durable_accepted -> ()
   | Server_slack_keeper_queue_entry.Owner_message, Gw.Durable_accepted ->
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
    ~base_dir ~team_id ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id original =
  let* (team_id, channel_name), mentioned, admission =
    Server_slack_original_messages.restore_original_source ~app ~team_id ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = Server_slack_original_messages.original_route original in
  let* current =
    match admission with
    | None -> Ok (writer = Server_slack_keeper_queue_entry.Owner_message) (* Receipt inspection only. *)
    | Some saved when not (Option.equal String.equal saved.Server_slack_original_messages.registration registration) -> Ok false
    | Some saved -> admission_current ~writer ~app ~user_id ~channel_id ~team_id ~event_team_id saved
  in
  if not current then Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  else
    match route, admission with
    | Server_slack_original_messages.Triggered_route, Some admission ->
      dispatch_original ~app ~writer ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock ~base_dir
        ~team_id ~channel_id ~channel_name ~thread_ts ~ts ~user_id ~mentioned admission original
    | Server_slack_original_messages.Ambient_route, Some _ when writer = Server_slack_keeper_queue_entry.Guest_message ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
    | Server_slack_original_messages.Ambient_route, Some admission ->
      Server_slack_original_messages.finish_ambient_original ~base_dir ~app ~registration:admission.Server_slack_original_messages.registration ~keeper_name:app.Server_slack_gateway_app.keeper_name
        ~conversation:admission.Server_slack_original_messages.conversation ~team_id ~channel_id ~thread_ts ~ts ~user_id
        ~sender_team_id:admission.Server_slack_original_messages.sender_team_id original
    | Server_slack_original_messages.Triggered_route, None ->
      confirm_recorded_operation ~base_dir ~app ~registration ~team_id ~channel_id ~thread_ts ~ts
        ~user_id ~sender_team_id original
    | Server_slack_original_messages.Ambient_route, None ->
      confirm_recorded_ambient ~base_dir ~app ~registration ~team_id ~channel_id ~thread_ts ~ts
        ~user_id ~sender_team_id original
    (* Someone else's post keeps its own route. Whoever wrote it cannot turn
       it into a request or an observation of their own. *)
    | Server_slack_original_messages.Owner_mention_route, (Some _ | None) ->
      Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
