module Gw = Slack_gateway_state
open Result.Syntax

(* Only a list match reaches this check. Prefer the event's own kind.
   Correlate a failed check to the eventual receipt without writing the
   sender, channel, message timestamp or text to the log. *)
let mention_in_channel ~clock ~base_path ~(app : Server_slack_gateway_app.gateway_app)
    ~channel_id ~ts ~mention_channels = function
  | Some (Gw.Public_channel | Gw.Private_channel) -> Ok true
  | Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages) -> Ok false
  | None ->
    let diagnostic event_id reason =
      Printf.sprintf "Slack mention channel keeper=%s event_id=%s reason=%s"
        app.keeper_name event_id reason
    in
    let event_id () = Keeper_external_attention.slack_message_event_id ~channel_id ~ts in
    match mention_channels with
    | None -> Server_slack_gateway_app.ingress_refusal (diagnostic (event_id ()) "directory_unavailable")
    | Some channels ->
      let module Channels = Keeper_slack_channel_names in
      let failed reason =
        let event_id = event_id () in
        let at = Unix.gettimeofday () (* NDT-OK: failed check observation only *) in
        Channels.note_failure (Server_slack_names.mention_directory channels) ~base_path ~event_id ~at reason;
        let detail = diagnostic event_id (Channels.failure_code reason) in
        match reason with
        | Deadline | Lookup_unavailable -> Server_slack_gateway_app.ingress_refusal detail
        | Lookup_refused | Unconfirmed ->
          Log.Server.warn "%s" detail;
          Ok false
      in
      match Server_slack_names.verify_mention_channel ~clock ~keeper_name:app.keeper_name
              ~team_id:app.team_id ~channel_id channels with
      | Some (Ok true) -> Ok true
      | Some (Ok false) -> failed Unconfirmed
      | None -> failed Deadline
      | Some (Error error) ->
        let why = Slack_app.call_error_of_rest error in
        failed (if Slack_app.retryable why then Lookup_unavailable else Lookup_refused)
;;

(* A missing workspace is recoverable only for a listed bot's direct
   channel mention. Do not turn the envelope's team into a writer, or
   let an unlisted sender trigger a profile read. The list is re-read by
   the ordinary admission path after the lookup. *)
let with_listed_bot_team ~app ~clock ~user_directory ~conversation ~channel_id
    ~event_team_id ~ts ~user_id ~bot_id ~ignore_bot submit =
  let module App = Server_slack_gateway_app in
  match conversation, Authz_types.Slack_bot_id.of_string bot_id, App.receiver_team app ~event_team_id with
  | (None | Some (Gw.Public_channel | Gw.Private_channel)), Ok bot_id, Some _ ->
    let keeper_name = app.keeper_name in
    (match Slack_sender_access.listed_for_bot_lookup ~keeper:keeper_name ~channel_id ~sender_user_id:user_id with
     | Error error -> Server_slack_sender_gate.mention_failure error
     | Ok false -> ignore_bot ()
     | Ok true ->
       App.from_current_socket ~app @@ fun () ->
       let* team = Server_slack_names.lookup_sender_team ~clock ~user_directory ~keeper_name ~user_id
           ~source:(Listed_bot_mention { channel_id; ts; bot_id }) in
       App.from_current_socket ~app @@ fun () ->
       match team with
       | Some workspace when String.equal workspace app.team_id -> submit workspace
       | Some _ | None -> ignore_bot ())
  | Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages), _, _
  | _, Error _, _ | _, _, None -> ignore_bot ()
;;

let submit_event ~(app : Server_slack_gateway_app.gateway_app) ?prior_join ?deliver ?user_directory ?bot_user_id
    ~context_cache
    ?approval_registry ?approval_late_store
    ?approval_operator_keeper_authorized
    ?edit_message ?post_ephemeral ?mention_channels ?reaction_reads ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  let ephemeral authorize =
    Option.value post_ephemeral ~default:(Server_slack_controls.default_post_ephemeral ~app ~clock) ~authorize
  in
  let edit authorize =
    Option.value edit_message ~default:(Server_slack_controls.default_edit_message ~app ~authorize ~clock)
  in
  (* A writer's name is looked up and written down only for an event the
     sender gate admits, so nothing of a writer turned away is kept. *)
  let named ev = Server_slack_names.remember_resolved_names ~base_dir (Server_slack_names.resolve_event_identity ?user_directory ev) in
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  (* Both App Home events identify a viewer through event.user and the
     wrapper workspace. Neither the installation nor the gateway's team
     supplies a missing identity. Context changes have no channel id. *)
  let viewer_admitted ~user_id ~sender_team_id =
    let environment = Runtime_account_access.keeper_access_environment () in
    let place =
      Slack_sender_access.Direct_message
        (Server_slack_gateway_app.receiver_team app ~event_team_id:sender_team_id)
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
         | Mention_path_unread _ | Wrong_installation | No_access_environment), _ -> Ok None)
    | Server_slack_sender_gate.Turned_away { receipt; notice = _ } ->
      Result.map (fun _ -> None) receipt
  in
  let ignore_bot () =
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  in
  let submit ev ~source ~channel_id ~conversation ~event_team_id ~event_id ~user_id ~thread_ts
      ~sender_team_id ~text =
    let admit writer registration =
      let ev =
        match writer with
        | Server_slack_keeper_queue_entry.Owner_message -> named ev
        | Server_slack_keeper_queue_entry.Guest_message -> ev
      in
      let read = Server_slack_names.read_message ~app ~base_dir ~writer ?user_directory ?bot_user_id in
      match Server_slack_inbound.record_event ~app ~writer ~registration ~read ~context_cache ~clock ~base_dir ev with
      | Ignored reason -> Ok (Gw.Intentionally_ignored reason)
      | Recording_failed detail -> Server_slack_gateway_app.ingress_refusal detail
      | Original original ->
        let+ receipt =
          Server_slack_original_dispatch.finish_original ~app ~writer ~registration ~bot_user_id ~deliver ~ingress ~dispatch_for_delivery ~clock
            ~base_dir ~event_team_id ~channel_id ~thread_ts ~ts:event_id ~user_id
            ~sender_team_id original
        in
        (match receipt, mention_channels with
         | Gw.Durable_accepted, Some channels ->
           Keeper_slack_channel_names.note_receipt (Server_slack_names.mention_directory channels)
             ~base_path:base_dir ~event_id:original.event_id
         | Gw.Intentionally_ignored _, _ | Gw.Durable_accepted, None -> ());
        receipt
    in
    let tell notice =
      let authorize =
        Server_slack_gateway_app.same_installation app (fun () ->
          Server_slack_sender_gate.notice_current ~keeper_name ~app_workspace:app.Server_slack_gateway_app.team_id
            ~sender_team_id ~user_id notice)
      in
      (* Resolve an invited person's display name only after their welcome,
         on this lane. A revoked grant or a replaced app cannot supply it. *)
      let after_notice () =
        match notice, sender_team_id with
        | Guest_by_code grant_id, Some sender_team_id ->
          Server_slack_guest_names.learn
            ~base_path:base_dir ~team_id:app.Server_slack_gateway_app.team_id ~bot_token:app.Server_slack_gateway_app.bot_token
            ~authorize ~directory:user_directory
            { keeper_name; grant_id; sender_team_id; user_id }
        | Guest_by_code _, None | (Information _ | Sender_refused _ | Linked_by_code _ | Owner_by_code _), _ -> ()
      in
      let notice_history =
        match notice with
        | Sender_refused _ -> Some context_cache
        | Information _ | Linked_by_code _ | Owner_by_code _ | Guest_by_code _ -> None
      in
      Server_slack_controls.tell_sender ~notice_history ~ingress ~post_ephemeral:(ephemeral authorize) ~keeper_name ~channel_id
        ~thread_ts ~event_id ~user_id ~after_notice (Server_slack_sender_gate.notice_text notice)
    in
    let is_app_mention, direct_mention =
      match source with
      | `Message mentions -> false, mentions
      | `App_mention _ -> true, true
    in
    let place =
      (* Only message.im can carry a DM code. The list checks the actual
         channel kind in [mention_in_channel] for both event types. *)
      let place_kind = if is_app_mention then None else conversation in
      Server_slack_original_dispatch.guest_place ~app ~conversation:place_kind ~event_team_id ~channel_id
    in
    let listed registration =
      let refuse () = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) in
      if not (Server_slack_gateway_app.installation_current app ()) then refuse ()
      else
        let* channel = mention_in_channel ~clock ~base_path:base_dir ~app ~channel_id ~ts:event_id
            ~mention_channels conversation in
        let writer = Server_slack_keeper_queue_entry.Guest_message in
        let* current =
          if not channel then Ok false
          else
            match conversation with
            | Some _ -> Ok true
            | None ->
              (* A list edit while channel verification was pending must
                 not reserve this thread or retain the message. *)
              Server_slack_original_dispatch.admission_current ~app ~writer
                ~user_id ~channel_id ~event_team_id
                { conversation; registration; is_app_mention
                ; sender_team_id; viewing_context = None }
        in
        if current then
          admit writer registration
        else refuse ()
    in
    match source with
    | `App_mention (Some _) ->
      (* Only Slack's app_mention event may start a bot handoff. Never
         redeem codes, send access notices, or let a bot speak as a linked
         owner or using a person's invitation. *)
      (match Slack_sender_access.decide_with_registration ~direct_mention
               (Runtime_account_access.keeper_access_environment ())
               ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place with
       | Guest { grant = Channel_mention; _ }, (Some _ as registration)
         when Option.is_none prior_join -> listed registration
       | Zone_uncertain reason, _ ->
           Server_slack_gateway_app.ingress_refusal (Authz_zone.uncertain_to_string reason)
       | Mention_path_unread error, _ -> Server_slack_sender_gate.mention_failure error
       | (Guest { grant = (Channel_mention | Invitation _); _ }
         | Linked_and_allowed _ | Guest_refused _ | Not_linked | Linked_not_allowed _
         | Wrong_installation | Test_operator | No_access_environment), _ -> ignore_bot ())
    | `Message _ | `App_mention None ->
      match
        Server_slack_sender_gate.gate ~direct_mention ~base_path:base_dir
          ~path:Server_slack_sender_gate.Turn ~tell ~keeper_name
          ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text:(Some text)
      with
      | (Admitted | Guest_admitted _), registration
        when Option.exists (fun previous -> not (Option.equal String.equal previous registration)) prior_join ->
        Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
      | Admitted, registration -> admit Server_slack_keeper_queue_entry.Owner_message registration
      | Guest_admitted Channel_mention, (Some _ as registration) -> listed registration
      | Guest_admitted (Invitation _), (Some _ as registration) ->
        admit Server_slack_keeper_queue_entry.Guest_message registration
      | Guest_admitted _, None -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
      | Server_slack_sender_gate.Turned_away { receipt; notice = _ }, _ -> receipt
  in
  match ev with
  | Gw.Message_create { bot_id = Some _; _ } -> ignore_bot ()
  | Gw.App_mention { user_id; _ } when Option.exists (String.equal user_id) bot_user_id ->
    ignore_bot ()
  | Gw.Message_create
      { channel_id; ts; bot_id = None; conversation; team_id = event_team_id; user_id; thread_ts
      ; sender_team_id; text; mentions_bot; _ } ->
    submit ev ~source:(`Message mentions_bot) ~channel_id ~conversation ~event_team_id
      ~event_id:ts ~user_id ~thread_ts ~sender_team_id ~text
  | Gw.App_mention m ->
    (* Slack sends app_mention only from conversations the app was invited
       to; a direct message arrives as message.im instead. *)
    let forward ev sender_team_id =
      submit ev ~source:(`App_mention m.bot_id) ~channel_id:m.channel_id ~conversation:m.conversation
        ~event_team_id:m.team_id ~event_id:m.ts ~user_id:m.user_id ~thread_ts:m.thread_ts
        ~sender_team_id ~text:m.text
    in
    (match m.bot_id, m.sender_team_id, prior_join with
     | Some bot_id, None, None ->
       with_listed_bot_team ~app ~clock ~user_directory ~conversation:m.conversation
         ~channel_id:m.channel_id ~event_team_id:m.team_id ~ts:m.ts ~user_id:m.user_id
         ~bot_id ~ignore_bot @@ fun workspace ->
       let sender_team_id = Some workspace in
       forward (Gw.App_mention { m with sender_team_id }) sender_team_id
     | None, _, _ | Some _, Some _, _ | Some _, None, Some _ -> forward ev m.sender_team_id)
  | Gw.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_stopped;
    let refused = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) in
    if not (Server_slack_gateway_app.current_control_app app ~event_team_id:team_id) then refused
    else
      let* sender =
        Server_slack_names.lookup_sender_team ~clock ~user_directory ~keeper_name
          ~source:Session_stop ~user_id
      in
      (match sender with
       | None -> refused
       | Some sender_team_id ->
         let current () =
           if not (Server_slack_gateway_app.current_control_app app ~event_team_id:team_id) then Ok None
           else
             Slack_sender_access.may_stop_own (Runtime_account_access.keeper_access_environment ())
               ~keeper:keeper_name ~sender_team_id:sender ~sender_user_id:user_id
               ~place:(Channel { team_id; channel_id })
         in
         match current () with
         | Error detail -> Server_slack_gateway_app.ingress_refusal detail
         | Ok None -> refused
         | Ok (Some registration) ->
           let authorize () =
             Result.map (Slack_sender_access.same_registration (Some registration)) (current ())
           in
           Server_slack_controls.stop_agent_session ~app ~base_dir ~user_id ~sender_team_id ~registration ~authorize
             ~channel_id ~thread_ts ~pressed_at:event_ts)
  | Gw.Feedback_given
      { feedback; channel_id; message_ts; team_id; user_id; user_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Feedback_given;
    (* This rating is a metric only. The Socket Mode receipt went out before
       dispatch. An unverified rating contributes nothing to the count. *)
    let count =
      if not (String.equal keeper_name feedback.keeper_name) then false
      else match Server_slack_gateway_app.admit_control app ~event_team_id:team_id ~sender_team_id:user_team_id ~user_id () with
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
    when not (String.equal app.Server_slack_gateway_app.team_id press.user_team_id
              && Server_slack_gateway_app.current_control_app app ~event_team_id:(Some press.team_id)) ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Gw.Question_submitted press ->
    let module Answer = Keeper_ask_interaction in
    let role (saved : Keeper_continuation_channel.t) =
      match saved with
      | Slack { registration; user_id; _ }
        when String.equal user_id press.user_id
             && String.equal press.user_team_id app.Server_slack_gateway_app.team_id
             && Server_slack_gateway_app.current_control_app app ~event_team_id:(Some press.team_id) ->
        let { Slack_sender_access.decision; operator_keeper } =
          Slack_sender_access.decide_saved_presser
            (Runtime_account_access.keeper_access_environment ())
            ~keeper:keeper_name ~sender_team_id:(Some press.user_team_id)
            ~sender_user_id:press.user_id ~registration
        in
        (match decision with
         | Zone_uncertain _ | Mention_path_unread _ -> Error ()
         | Linked_and_allowed _ | Linked_not_allowed _ | Guest _ | Guest_refused _
         | Not_linked | Test_operator | No_access_environment | Wrong_installation ->
           Ok (if operator_keeper then Slack_sender_access.role decision else Connector_laws.Outside))
      | Slack _ | Dashboard _ | Discord _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ ->
        Ok Connector_laws.Outside
    in
    let outcome =
      Answer.slack ~base_path:base_dir ~keeper_name ~app_team_id:app.Server_slack_gateway_app.team_id ~bot_user_id
        ~role ~now:(Eio.Time.now clock) press
    in
    let notify ?authorize () = Server_slack_controls.question_notice ~app ~clock ?post_ephemeral ?authorize press outcome in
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
                     ~app_team_id:app.Server_slack_gateway_app.team_id ~channel_id:press.channel_id ~thread_ts:press.thread_ts
                     ask.continuation in
                 Connector_laws.permit_delivery who same_conversation Connector_laws.Question_receipt)
      in
      let question_edit = Option.map (fun send ~channel_id ~ts ~text ~blocks ->
          send ~channel_id ~ts ~text ~blocks |> Result.map_error (fun reason -> Slack_rest_client.Other reason))
          edit_message in
      if not (Keeper_ask_slack_message.retire_controls ?edit:question_edit ~clock
                ~token:app.Server_slack_gateway_app.bot_token ~authorize ~channel_id:press.channel_id ~ts:press.message_ts
                ~body:press.body ~notice:(Answer.notice outcome) ~on_failure:(notify ~authorize) ()) then
        Log.Server.warn "Slack question settled but message edit failed keeper=%s" keeper_name)
    else notify ();
    (match outcome with
     | Recorded -> Ok Gw.Durable_accepted
     | Already_answered | Withdrawn | Not_authorized | Not_this_message | Invalid_answer
     | Retry | Unconfirmed -> Ok (Gw.Intentionally_ignored Gw.Observational_event))
  | Gw.Tool_approval_action { team_id; user_team_id; _ }
    when not (Option.equal String.equal team_id (Some app.Server_slack_gateway_app.team_id))
         || Option.exists (fun sender -> not (String.equal app.Server_slack_gateway_app.team_id sender)) user_team_id ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)
  | Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts; user_id; keeper_name = payload_keeper; approval_id
      ; decision; team_id; user_team_id } ->
    Server_slack_gateway_app.from_current_socket ~app @@ fun () ->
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
      Server_slack_gateway_app.private_follow_up app ~sender_team_id:user_team_id ~user_id
        (fun ~operator_keeper -> Connector_laws.Approval_update operator_keeper)
    in
    let notice_authorized =
      match Slack_tool_approval.authorize_actor ~presser ~operator_keeper_authorized
              ~clicking_user_id:user_id with
      | Authorized -> authorize
      | Unauthorized _ -> Server_slack_gateway_app.refusal_notice app
    in
    let owner_registration () =
      Server_slack_gateway_app.control_authority app ~event_team_id:team_id ~sender_team_id:user_team_id ~user_id ()
      |> Result.map (fun (admitted, live, operator) ->
        if admitted && operator then live else None)
    in
    Server_slack_controls.handle_tool_approval_action ~app ~ingress ~clock ~base_dir ~user_team_id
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
      | None -> Server_slack_reaction_intake.default_reaction_reads ~app ~clock
    in
    Server_slack_reaction_intake.submit_reaction ~app ~user_directory ~reads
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
let find_owner_mention ~config ~(app : Server_slack_gateway_app.gateway_app) ~conversation ~event_team_id
    ~channel_id ~user_id ~mentioned_user_ids ~mentions_bot =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  let* registered =
    match
      Server_slack_gateway_app.receiver_team app ~event_team_id,
      Runtime_account_access.engine_keeper_admission keeper_name
    with
    | Some app_workspace, Registered_operator_keeper ->
      (match Slack_apps.open_keeper_bot ~keeper_name with
       | Some (bot, token) when String.equal bot.team_id app_workspace
                                && String.equal token app.bot_token ->
         Slack_sender_access.registered_owner (Runtime_account_access.keeper_access_environment ())
           ~keeper:keeper_name ~bot
         |> Result.map_error (fun uncertain ->
           Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
       | Some _ | None -> Ok None)
    | Some _, Authz_uncertain -> Server_slack_gateway_app.ingress_refusal "cannot verify Slack ambient wake eligibility"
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
let finish_owner_mention ~config ~base_dir ~(app : Server_slack_gateway_app.gateway_app) ~event_team_id ~channel_id
    ~thread_ts ~ts ~user_id ~sender_team_id { owner; brought_by }
    (original : Keeper_external_attention.item) =
  let* _, _, admission =
    Server_slack_original_messages.restore_original_source ~app ~event_team_id ~channel_id ~thread_ts ~ts
      ~user_id ~sender_team_id original
  in
  let* route = Server_slack_original_messages.original_route original in
  match route with
  | Server_slack_original_messages.Owner_mention_route
    when Server_slack_gateway_app.installation_current app ()
         && Option.equal String.equal admission.Server_slack_original_messages.registration (Some owner.registration) ->
    let+ delivered =
      Server_slack_original_messages.observe_original ~base_dir ~app ~registration:admission.Server_slack_original_messages.registration
        ~conversation:admission.Server_slack_original_messages.conversation ~channel_id
        ~ts ~user_id ~answer_user_id:owner.user_id
        ~answer_thread_ts:(Some (Option.value thread_ts ~default:ts))
        ~sender_team_id:admission.Server_slack_original_messages.sender_team_id original
    in
    let row_id = original.event_id in
    let passed =
      Patchbay_connector_gate.record_owner_mention ~config ~keeper_name:app.Server_slack_gateway_app.keeper_name ~channel_id
        ~event_id:row_id brought_by
    in
    (match delivered with
     | Some Server_connector_attention_delivery.Enqueued ->
       passed (Patchbay_passage.Delivered { row_id = Some row_id })
     | Some Already_present -> passed (Patchbay_passage.Already_held { row_id })
     | None -> passed (Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent));
    Gw.Durable_accepted
  | Server_slack_original_messages.Triggered_route | Server_slack_original_messages.Ambient_route | Server_slack_original_messages.Owner_mention_route ->
    Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

(* The sender gate runs before recording an ambient observation.
   A writer turned away leaves no row, stimulus, name or wake, and
   receives no notice, unless their post calls the owner and a cable brings
   it. [observe_original] decides wake eligibility. *)
let handle_ambient ~(app : Server_slack_gateway_app.gateway_app) ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock
    ~base_dir ~channel_id ~thread_ts ~user_id ~user_name ~text ~blocks ~files ~ts
    ~mentions_bot ~mentioned_user_ids ~conversation ~event_team_id
    ~sender_team_id () =
  let keeper_name = app.Server_slack_gateway_app.keeper_name in
  (* A post a cable brings reads like a guest's message: Slack is asked for no
     name on its writer's account, and the names on record stand. *)
  let observe ~writer ~route ~registration ~finish =
    (* A malformed redelivery must not acknowledge an unfinished original.
       Only a genuinely new empty or oversized message can be ignored. *)
    let recover_or_ignore observation reason =
      let event_id = Keeper_external_attention.slack_message_event_id ~channel_id ~ts in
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
      let known = Keeper_connector_names.slack_person_name ~base_dir ~team_id:sender_team_id ~user_id in
      match writer, user_name with
      | Server_slack_keeper_queue_entry.Owner_message, _ ->
        known (Server_slack_names.resolved_user_name ?user_directory ~team_id:sender_team_id ~user_id user_name)
      | Guest_message, None -> known None
      | Guest_message, Some name -> Keeper_connector_names.sanitize_display_name name
    in
    let reading =
      Server_slack_names.read_message ~app ~base_dir ~writer ?user_directory ?bot_user_id ~blocks ~files text
    in
    if String.equal (String.trim reading.Server_slack_names.content) "" then
      recover_or_ignore Slack_observability.Ambient_dropped_empty Gw.Empty_message
    else if String.length reading.Server_slack_names.content > Channel_gate.max_content_length () then
      recover_or_ignore Slack_observability.Ambient_dropped_too_long Gw.Oversized_message
    else
      let channel_name =
        Server_slack_original_messages.resolve_channel_name ~writer ~conversation ~clock ~base_dir ~app ~channel_id
      in
      let admission =
        { Server_slack_original_messages.conversation; registration; sender_team_id
        ; is_app_mention = false; viewing_context = None } in
      let* original = Server_slack_original_messages.record_external_attention ~bot_id:None ~app ~admission ~base_dir ~channel_id
        ~channel_name ~thread_ts ~ts ~user_id ~user_name ~reading ~files
        ~mentions_bot ~route:(Slack_message_admission.route_name route)
        ~urgency:Keeper_external_attention.Ambient
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      finish original
  in
  (match
     Server_slack_sender_gate.gate ~direct_mention:false ~base_path:base_dir ~path:Server_slack_sender_gate.Ambient ~tell:ignore ~text:(Some text)
       ~keeper_name ~channel_id ~event_id:ts ~user_id ~sender_team_id
       ~place:(Server_slack_original_dispatch.guest_place ~app ~conversation ~event_team_id ~channel_id)
   with
   | Server_slack_sender_gate.Turned_away { receipt = Error _ as refused; notice = _ }, _ -> refused
   | Server_slack_sender_gate.Turned_away { receipt = Ok _ as ignored; notice = _ }, _ ->
     let config = Workspace.default_config base_dir in
     let* mention =
       find_owner_mention ~config ~app ~conversation ~event_team_id
         ~channel_id ~user_id ~mentioned_user_ids ~mentions_bot
     in
     (match mention with
      | None -> ignored
      | Some ({ owner; brought_by } as mention) ->
        (match Patchbay_connector_gate.owner_mention_withheld ~config brought_by with
         | Some reason ->
           (* The gate is shut. The record names the message by the id it
              would have, and nothing of the message is kept. *)
           let event_id = Keeper_external_attention.slack_message_event_id ~channel_id ~ts in
           Patchbay_connector_gate.record_owner_mention ~config ~keeper_name ~channel_id ~event_id
             brought_by (Patchbay_passage.Not_delivered reason);
           ignored
         | None ->
           observe ~writer:Server_slack_keeper_queue_entry.Guest_message ~route:Server_slack_original_messages.Owner_mention_route ~registration:(Some owner.registration)
             ~finish:(finish_owner_mention ~config ~base_dir ~app ~event_team_id
                        ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id mention)))
   | Server_slack_sender_gate.Admitted, registration ->
     observe ~writer:Server_slack_keeper_queue_entry.Owner_message ~route:Server_slack_original_messages.Ambient_route ~registration
       ~finish:(Server_slack_original_dispatch.finish_original ~app ~writer:Server_slack_keeper_queue_entry.Owner_message ~registration ~bot_user_id ~deliver:None ~ingress ~dispatch_for_delivery ~clock
                  ~base_dir ~event_team_id ~channel_id ~thread_ts ~ts ~user_id ~sender_team_id))

let submit_ambient_event ~app ?user_directory ?bot_user_id ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create {channel_id; thread_ts; user_id; user_name; text; blocks; ts;
      mentions_bot; mentioned_user_ids; bot_id=None; files; conversation; team_id=event_team_id; sender_team_id; _} ->
    handle_ambient ~app ~ingress ~dispatch_for_delivery ?user_directory ?bot_user_id ~clock ~base_dir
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
let submit_thread_message ~(app : Server_slack_gateway_app.gateway_app) ?deliver ?user_directory ?bot_user_id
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
        (fun user_id -> Slack_apps.bot_of_another_app ~keeper_name:app.Server_slack_gateway_app.keeper_name ~user_id)
        mentioned_user_ids
    in
    let keeper_name = app.Server_slack_gateway_app.keeper_name in
    let turn ?prior_join () =
      submit_event ~app ?prior_join ?deliver ?user_directory ?bot_user_id
        ~context_cache ?post_ephemeral ingress ~dispatch_for_delivery ~clock ~base_dir ev
    in
    let ambient () =
      submit_ambient_event ~app ?user_directory ?bot_user_id
        ingress ~dispatch_for_delivery ~clock ~base_dir ev
    in
    if addressed_elsewhere then ambient ()
    else if opened_by_this_bot then turn ()
    else
      match
        Slack_sender_access.decide_with_registration
          (Runtime_account_access.keeper_access_environment ())
          ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id
          ~place:(Server_slack_original_dispatch.guest_place ~app ~conversation ~event_team_id ~channel_id)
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
        | Slack_sender_access.Mention_path_unread _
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
