module Gw = Slack_gateway_state
open Result.Syntax

(* A person pressed the stop button of an agent session (RFC
   a-slack-app-is-one-keepers-agent §3.3). The session is the Keeper's whose
   app received the press. The stop itself reaches only that Keeper's work
   whose source answers this thread. A store that cannot answer withholds
   the ACK so Slack sends the stop again. *)
let stop_agent_session ~(app : Server_slack_gateway_app.gateway_app) ~base_dir ~user_id ~sender_team_id ~registration ~authorize
    ~channel_id ~thread_ts ~pressed_at =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  match
    Server_slack_session_stop.stop ~base_path:base_dir ~keeper_name ~team_id:app.Server_slack_gateway_app.team_id ~sender_team_id
      ~user_id ~registration ~authorize ~channel_id ~thread_ts
      ~pressed_at
  with
  | Error detail ->
    Log.Server.error "Slack session stop failed keeper=%s channel=%s thread=%s: %s"
      keeper_name channel_id thread_ts detail;
    Server_slack_gateway_app.ingress_refusal detail
  | Ok { Server_slack_session_stop.interrupted; cancelled } ->
    Log.Server.info
      "Slack session stopped keeper=%s channel=%s thread=%s interrupted=%b cancelled=%d"
      keeper_name channel_id thread_ts interrupted cancelled;
    Ok Gw.Durable_accepted

let default_edit_message ~(app : Server_slack_gateway_app.gateway_app) ~authorize ~clock ~channel_id ~ts ~text ~blocks =
  Slack_rest_client.edit_message ~authorize ~clock ~token:app.Server_slack_gateway_app.bot_token ~channel_id ~ts ~text ~blocks ()
  |> Result.map_error (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let default_post_ephemeral ~(app : Server_slack_gateway_app.gateway_app) ~authorize ~clock ~channel_id ~user_id ?thread_ts ~text () =
  Slack_rest_client.post_ephemeral ~authorize ~clock ~token:app.Server_slack_gateway_app.bot_token ~channel_id ~user_id ?thread_ts
    ~text ()

let question_notice ~(app : Server_slack_gateway_app.gateway_app) ~clock ?post_ephemeral ?authorize (press : Slack_ask_choice.press)
    (outcome : Keeper_ask_interaction.outcome) =
  let failed () = Log.Server.warn "Slack question notice unavailable keeper=%s" app.Server_slack_gateway_app.keeper_name in
  try
    let authorize =
      match authorize, outcome with
      | Some check, _ -> check
      (* These two notices disclose no answer. The verified click fixes the
         recipient and thread. Recheck the installation on each attempt even
         when the account records that prevented intake are still unreadable. *)
      | None, (Not_authorized | Retry) -> Server_slack_gateway_app.refusal_notice app
      | None, (Recorded | Already_answered | Withdrawn | Not_this_message | Invalid_answer
              | Unconfirmed) ->
        Server_slack_gateway_app.private_follow_up app ~sender_team_id:(Some press.user_team_id) ~user_id:press.user_id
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
let after_question_ack ~(app : Server_slack_gateway_app.gateway_app) ~bot_user_id ~clock ?post_ephemeral submit event =
  match (event : Gw.slack_event) with
  | Gw.Question_submitted press ->
    let failed () =
      Log.Server.warn "Slack question outcome unavailable after ACK keeper=%s" app.Server_slack_gateway_app.keeper_name;
      if bot_user_id = Some press.bot_user_id && String.equal app.Server_slack_gateway_app.team_id press.team_id
         && String.equal app.Server_slack_gateway_app.team_id press.user_team_id && Server_slack_gateway_app.installation_current app ()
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
let handle_tool_approval_action ~(app : Server_slack_gateway_app.gateway_app) ~ingress ~clock ~base_dir ~user_team_id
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
          keeper_name approval_id channel_id
          (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error detail))
  in
  let send_ephemeral = send_if notice_authorized in
  let expired_notice = "이미 처리되었거나 만료된 도구 승인 요청입니다." in
  let now = Eio.Time.now clock in
  if not (String.equal app.Server_slack_gateway_app.keeper_name keeper_name) then begin
    Log.Server.warn
      "Slack tool approval rejected: payload names keeper=%s but the app of keeper=%s \
       received it (channel=%s)"
      keeper_name app.Server_slack_gateway_app.keeper_name channel_id;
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
               ~token:app.Server_slack_gateway_app.bot_token ~opaque_id:(approval_id ^ opaque_suffix) ~authorize
               ~edit:(fun ~authorize ->
                 edit_message authorize ~channel_id ~ts:message_ts ~text ~blocks)
             |> handoff
           in
           let reviewer = Outside_text_laws.Slack_account (user_team_id, user_id) in
           let retry () = Server_slack_gateway_app.ingress_refusal "tool approval authority pending" in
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
                Server_slack_gateway_app.installation_current app () &&
                Slack_tool_approval.claim_slack_settlement ~prompt ~actor:user_id ~outcome_label
              in
              match
                Keeper_tool_approval_registry.settle_reviewed ~reviewer ~claim
                  ~base_path:base_dir approval_registry ~keeper_name
                  ~tool_call_id:prompt.tool_call_id ~approval_id registry_decision
              with
              | Review_pending -> retry ()
              | Reviewer_unauthorized -> refuse ()
              | Claim_lost -> Server_slack_gateway_app.from_current_socket ~app already_decided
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

let tell_sender ~notice_history ~ingress ~post_ephemeral ~keeper_name ~channel_id ~thread_ts ~event_id
    ~user_id ~after_notice text =
  let run () =
    (* Slack can send both a message and an app_mention for this timestamp.
       Claim inside the callback so a failed handoff leaves no claim. A
       failed post can have reached Slack, so release only on Not_sent. *)
    if Option.fold ~none:true
         ~some:(fun cache ->
           Slack_context_cache.claim_sender_notice cache ~keeper_name ~channel_id ~message_ts:event_id)
         notice_history
    then (
      (match post_ephemeral ~channel_id ~user_id ?thread_ts ~text () with
       | Ok () -> ()
       | Error error ->
         (match Slack_rest_client.send_effect error with
          | Not_sent ->
            Option.iter (fun cache ->
              Slack_context_cache.release_sender_notice cache ~keeper_name ~channel_id
                ~message_ts:event_id) notice_history
          | Maybe_sent | Refused _ -> ());
         Log.Server.warn "Slack sender notice failed keeper=%s channel=%s event=%s"
           keeper_name channel_id event_id);
      after_notice ())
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
