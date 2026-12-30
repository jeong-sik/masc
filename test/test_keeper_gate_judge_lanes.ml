(* A Keeper's call into an outside service (Jira, Slack, GitHub through its
   identity) is decided under the external-services lane, whose default is
   Manual: a person decides it. The Auto Judge drains every pending row of a
   Keeper, and a row a person must decide is stored in the same shape as one
   the judge may take. These cases hold the external call for a person on the
   three paths that start a judge: a workspace request's drain, boot recovery,
   and the operator retry.

   No server root switch is installed here, so a judge that starts fails
   before its worker exists and marks its row. An external call row that is
   left alone keeps the shape it was submitted with. *)

module AQ = Masc.Keeper_approval_queue
module Gate = Masc.Keeper_gate
module Grant = Masc.Keeper_approval_queue_grant
module Mode = Masc.Keeper_gate_mode
module Rule_types = Keeper_approval_queue_rules_types

let get show = function Ok value -> value | Error error -> Alcotest.fail (show error)
let storage_error = Masc.Keeper_approval_queue_result.storage_error_to_string
let install_error = Masc.Keeper_approval_queue_result.install_error_to_string

let with_workspace f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  let base_path = config.Masc.Workspace.base_path in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ())
    (fun () ->
      let keeper_name = "judge-lanes-owner" in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "judge-lanes" ])
        |> get Fun.id
      in
      Masc.Keeper_meta_store.replace_snapshot config meta |> get Fun.id;
      ignore (AQ.install_persistence ~base_path |> get install_error);
      f config keeper_name)
;;

let request ~base_path ~keeper_name ~operation input : Gate.request =
  { keeper_name; base_path; operation; input
  ; effect_kind = Outside_text_laws.Writes_outside
  ; call_summary = None; causal_context = None; task_id = None
  ; continuation_channel = None; sandbox_profile = None
  }
;;

let external_call ~base_path ~keeper_name =
  request ~base_path ~keeper_name ~operation:Gate.identity_call_gate_operation
    (`Assoc [ "service", `String "jira"; "action", `String "create_issue" ])
;;

let workspace_write ~base_path ~keeper_name =
  request ~base_path ~keeper_name ~operation:Gate.filesystem_write_gate_operation
    (`Assoc [ "path", `String "notes.txt"; "content", `String "drafted" ])
;;

let deferred_id label = function
  | Gate.Deferred { approval_id; _ } -> approval_id
  | Gate.Allow _ -> Alcotest.failf "%s was allowed without a decision" label
  | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
  | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason)
;;

let pending ~base_path id =
  AQ.get_pending_entry_for_workspace ~base_path ~id |> get storage_error
  |> function
  | Some entry -> entry
  | None -> Alcotest.failf "pending approval %s is gone" id
;;

(* The shape [submit] gives a row: nothing has asked the judge for it. *)
let check_untouched label (entry : Rule_types.pending_approval) =
  match entry.summary_status, entry.exact_attempt, entry.summary_attempt_disposition with
  | Rule_types.Summary_not_requested, Rule_types.Exact_unbound, Rule_types.Summary_attempt_ready ->
    ()
  | _ ->
    Alcotest.failf "%s: the external call row was handed to the Auto Judge" label
;;

let check_waits_for_person ~base_path label entry =
  Alcotest.(check bool) label true (Masc.Keeper_gate_person.waits_for_person ~base_path entry)
;;

let test_workspace_drain_leaves_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    (* A workspace request the judge is asked for drains the Keeper's queue. *)
    let workspace_id =
      Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
        ~keeper_always_allow:false (workspace_write ~base_path ~keeper_name)
      |> deferred_id "workspace write"
    in
    let external_row = pending ~base_path external_id in
    check_untouched "workspace drain" external_row;
    check_waits_for_person ~base_path "the external call waits for a person" external_row;
    (match (pending ~base_path workspace_id).summary_attempt_disposition with
     | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
     | _ -> Alcotest.fail "the workspace request did not reach the judge");
    (* Opening the external lane to the judge hands the next drain the row. *)
    ignore (Mode.set_external config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    ignore
      (Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
         ~keeper_always_allow:false
         (request ~base_path ~keeper_name ~operation:Gate.filesystem_write_gate_operation
            (`Assoc [ "path", `String "later.txt"; "content", `String "drafted" ]))
       : Gate.decision);
    match (pending ~base_path external_id).summary_attempt_disposition with
    | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
    | _ -> Alcotest.fail "an Auto Judge external lane did not reach the judge")
;;

let reload base_path =
  AQ.For_testing.reset_runtime_state ();
  ignore (AQ.install_persistence ~base_path |> get install_error)
;;

let test_boot_recovery_leaves_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    AQ.For_testing.reset_runtime_state ();
    ignore (AQ.install_persistence ~base_path |> get install_error);
    let report = Gate.resume_persisted_auto_judges ~base_path in
    Alcotest.(check bool) "queue was readable" true (Option.is_none report.queue_error);
    Alcotest.(check int) "recovery resumes no judge" 0 report.requested;
    check_untouched "boot recovery" (pending ~base_path external_id))
;;

(* A tool cable's judge read this call and left it to a person. The Auto mode
   of the workspace does not take the question back, now or after a restart. *)
let test_a_handed_over_call_is_never_the_auto_judges () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    ignore (Mode.set config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    let write path =
      request ~base_path ~keeper_name ~operation:Gate.filesystem_write_gate_operation
        (`Assoc [ "path", `String path; "content", `String "drafted" ])
    in
    let call = write "handed-over.txt" in
    let asked : Masc.Keeper_approval_queue_result.pending_submission =
      AQ.submit_pending ~origin:Keeper_approval_origin.unavailable ~keeper_name
        ~tool_name:call.operation ~call_summary:None ~input:call.input ~base_path
        ~cable_handover:
          (Rule_types.Judge_asks
             { patch_id = "a-patch"; judge_id = "a-judge"; note = "Who is this for?" })
        ()
      |> get storage_error
    in
    let row () = pending ~base_path asked.approval_id in
    (* A request the judge is asked for drains the Keeper's queue. *)
    let judged =
      Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
        ~keeper_always_allow:false (write "judged.txt")
      |> deferred_id "workspace write"
    in
    (match (pending ~base_path judged).summary_attempt_disposition with
     | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
     | _ -> Alcotest.fail "the workspace request did not reach the judge");
    check_untouched "a drain" (row ());
    check_waits_for_person ~base_path "a handed-over call waits for a person" (row ());
    reload base_path;
    ignore (Gate.resume_persisted_auto_judges ~base_path);
    check_untouched "boot recovery" (row ());
    check_waits_for_person ~base_path "and it still does after a restart" (row ()))
;;

let test_operator_retry_refuses_the_external_call () =
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    (* A judge that could not start leaves the row blocked for a retry. *)
    ignore (Mode.set_external config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    let external_id =
      Gate.decide_external_service ~keeper_always_allow:false
        (external_call ~base_path ~keeper_name)
      |> deferred_id "external call"
    in
    ignore (Mode.set_external config ~actor:"operator" Mode.Manual |> get Fun.id);
    let entry = pending ~base_path external_id in
    (match entry.summary_attempt_disposition with
     | Rule_types.Summary_attempt_pre_worker_unavailable _ -> ()
     | _ -> Alcotest.fail "the external call did not reach the judge before the lane closed");
    match
      Gate.retry_blocked_auto_judge_typed ~base_path ~requested_by:"operator"
        ~expected_input_hash:entry.input_hash ~expected_sequence:entry.sequence
        ~expected_exact_attempt:entry.exact_attempt
        ~expected_disposition:entry.summary_attempt_disposition external_id
    with
    | Error (Gate.Retry_not_auto_judge owner) ->
      Alcotest.(check string) "retry names the owner" keeper_name owner;
      Alcotest.(check bool)
        "the row keeps its blocked shape" true
        ((pending ~base_path external_id).summary_attempt_disposition
         = entry.summary_attempt_disposition)
    | Error error ->
      Alcotest.failf "retry refused for another reason: %s"
        (Gate.auto_judge_retry_error_to_string error)
    | Ok () -> Alcotest.fail "the operator retry handed a Manual external call to the judge")
;;

let human_request config keeper_name =
  let base_path = config.Masc.Workspace.base_path in
  let input = `Assoc [ "call", `String "publish"; "writers", `List [ `String "first" ] ] in
  let route = Keeper_continuation_channel.dashboard ~thread_id:"original" |> get Fun.id in
  { (request ~base_path ~keeper_name ~operation:(Gate.scoped_review_operation Person_only) input) with
    continuation_channel = Some route }
;;

let eligibility current = if current then Gate.Eligible else Gate.Ineligible
let by_reviewer answer = answer = Grant.Answered_by_person "reviewer"

let ask (call : Gate.request) =
  let authorize ~answer ~(approved : Rule_types.pending_approval) =
    eligibility (by_reviewer answer && Yojson.Safe.equal approved.input call.input)
  in
  match Gate.decide_review ~authorize call with
  | Ok (Gate.Deferred { approval_id; reason = Gate.Human_requested; _ }) -> approval_id
  | Ok (Unavailable why) -> Alcotest.fail (Gate.unavailable_reason_to_string why)
  | Ok (Deferred _ | Allow _ | Refused _) | Error _ ->
    Alcotest.fail "a human decision was required"
;;

let human_grant (call : Gate.request) approval_id =
  let channel = Option.get call.continuation_channel in
  Gate.cycle_grant_of_resolution { approval_id; channel; decision = Hitl_approved }
  |> Option.get
;;

let reviewer ~base_path id =
  Masc.Keeper_approval_reviewer.For_testing.dashboard @@ fun ~keeper ->
  (* The callback must be free to read the queue outside its lock. *)
  let entry = pending ~base_path id in
  Alcotest.(check string) "review the pending Keeper" entry.keeper_name keeper;
  Some (Authz_types.User_id.of_string "reviewer" |> get Authz_id.error_to_string)
;;

let resolve_human ~base_path id =
  ignore
    (AQ.resolve_as_reviewer ~base_path ~id ~decision:Rule_types.Decision.Approve
       ~reviewer:(reviewer ~base_path id) ()
     |> get AQ.resolve_error_to_string)
;;

let test_human_scope_survives_modes_and_restart () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let ordinary = workspace_write ~base_path ~keeper_name in
    ignore (Mode.set config ~actor:"operator" Mode.Always_allow |> get Fun.id);
    (match Gate.decide_review ~authorize:(fun ~answer:_ ~approved:_ -> Gate.Eligible) ordinary with
     | Error Gate.Wrong_operation -> ()
     | _ -> Alcotest.fail "ordinary work must keep its own policy");
    let refused = function
      | Gate.Unavailable Gate.Human_review_required -> ()
      | _ -> Alcotest.fail "the ordinary Gate cannot decide a scoped review"
    in
    refused (Gate.decide ~keeper_always_allow:true call);
    refused (Gate.decide_external_service ~keeper_always_allow:true call);
    (match Gate.standing ~keeper_always_allow:true call with
     | Gate.Would_be_unavailable Gate.Human_review_required -> ()
     | _ -> Alcotest.fail "no standing authority");
    (match Gate.decide ~keeper_always_allow:false ordinary with
     | Gate.Allow { source = Workspace_always_allow; _ } -> ()
     | _ -> Alcotest.fail "ordinary mode changed");
    let id = ask call in
    Alcotest.(check string) "same pending request" id (ask call);
    ignore (Mode.set config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    reload base_path;
    Alcotest.(check string) "same request after boot" id (ask call);
    let entry = pending ~base_path id in
    check_waits_for_person ~base_path "only a person may decide" entry;
    Alcotest.(check int) "no automatic selection" 0
      (List.length (Gate.For_testing.ready_auto_judges_for_owner ~base_path ~keeper_name [entry]));
    let report = Gate.resume_persisted_auto_judges ~base_path in
    Alcotest.(check int) "no automatic recovery" 0 report.requested;
    let invalid ?created_by ?(remember_rule = false) source =
      match AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
              ~source ?created_by ~remember_rule () with
      | Error (AQ.Human_resolution_required _) -> ()
      | Ok _ | Error _ -> Alcotest.fail "a decision outside human scope was accepted"
    in
    invalid ~created_by:"judge" Auto_judge;
    invalid ~created_by:"rule" Always_allowed;
    invalid Human_operator;
    invalid ~created_by:"reviewer" Human_operator;
    invalid ~created_by:"reviewer" ~remember_rule:true Human_operator;
    (match AQ.resolve_as_reviewer ~base_path ~id ~decision:Rule_types.Decision.Approve
             ~reviewer:(reviewer ~base_path id) ~remember_rule:true () with
     | Error (AQ.Human_resolution_required _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a human-only decision cannot remember a rule");
    check_untouched "still waiting" (pending ~base_path id);
    resolve_human ~base_path id;
    reload base_path;
    Alcotest.(check string) "unspent approval is not duplicated" id (ask call);
    let cycle_grant = human_grant call id in
    refused (Gate.decide ~keeper_always_allow:true ~cycle_grant call);
    (match Gate.carry_committed_cycle_grant cycle_grant ~base_path ~keeper_name
             ~operation:call.operation ~input:call.input () with
     | Error Gate.Carried_grant_not_matching -> ()
     | _ -> Alcotest.fail "a carried grant cannot bypass the review");
    let authorize ~answer ~(approved : Rule_types.pending_approval) =
      eligibility (by_reviewer answer && Yojson.Safe.equal approved.input call.input)
    in
    let live = { call with input = `Assoc [ "call", `String "publish"; "writers", `List [] ] } in
    (match Gate.decide_review ~authorize ~cycle_grant live with
     | Ok (Gate.Allow { source = One_shot_resolution receipt; _ }) ->
       Alcotest.(check string) "the committed resolution" id receipt
     | _ -> Alcotest.fail "the reviewed call did not run");
    let spent cycle_grant =
      match Gate.decide_review ~authorize ~cycle_grant live with
      | Error Gate.Approval_not_applicable -> ()
      | _ -> Alcotest.fail "a spent review cannot run or ask twice"
    in
    spent cycle_grant;
    spent (human_grant call id);
    Alcotest.(check int) "no fresh request on consumption" 0
      (List.length (AQ.list_pending_entries_for_workspace ~base_path |> get storage_error)))
;;

let test_human_scope_rechecks_before_release () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let id = ask call in
    resolve_human ~base_path id;
    let cycle_grant = human_grant call id in
    let changed =
      { call with continuation_channel =
          Some (Keeper_continuation_channel.dashboard ~thread_id:"other" |> get Fun.id) }
    in
    let never ~answer:_ ~approved:_ = Alcotest.fail "wrong route reached the reviewer" in
    let refused route cycle_grant =
      match Gate.decide_review ~authorize:never ~cycle_grant route with
      | Error Gate.Approval_not_applicable -> ()
      | _ -> Alcotest.fail "a changed route cannot use the original decision"
    in
    refused changed cycle_grant;
    refused changed (human_grant changed id);
    refused { call with keeper_name = "another" } cycle_grant;
    let denied authorize =
      match Gate.decide_review ~cycle_grant ~authorize call with
      | Error Gate.Authority_changed -> ()
      | _ -> Alcotest.fail "the caller no longer authorizes the review"
    in
    denied (fun ~answer:_ ~approved:_ -> Gate.Ineligible);
    (* A reentrant read proves that the policy does not hold the store
       lock. Revocation between durable consumption and release still wins. *)
    denied (fun ~answer:_ ~approved:_ ->
      match AQ.approved_resolution_request ~base_path ~id with
      | Ok (Some _) -> Gate.Eligible
      | Ok None -> Gate.Ineligible
      | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    refused call (human_grant call id))
;;

let test_human_review_unverified_after_consume () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let id = ask call in
    resolve_human ~base_path id;
    let authorize ~answer:_ ~approved:_ =
      match AQ.approved_resolution_request ~base_path ~id with
      | Ok (Some _) -> Gate.Eligible
      | Ok None -> Gate.Unverified
      | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
    in
    (match Gate.decide_review ~authorize ~cycle_grant:(human_grant call id) call with
     | Error Gate.Authority_unverified -> ()
     | _ -> Alcotest.fail "an uncertain final check must withhold the effect");
    reload base_path;
    let recovered ~answer:_ ~approved:_ = Gate.Eligible in
    match Gate.decide_review ~authorize:recovered ~cycle_grant:(human_grant call id) call with
    | Error Gate.Approval_not_applicable -> ()
    | _ -> Alcotest.fail "the committed consume cannot be reversed")
;;

let test_human_replaces_an_obsolete_decision () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let original = ask call in
    resolve_human ~base_path original;
    reload base_path;
    let no_longer_current ~answer ~(approved : Rule_types.pending_approval) =
      Alcotest.(check bool) "the reviewer from the decision" true (by_reviewer answer);
      Alcotest.(check bool) "same request" true (Yojson.Safe.equal call.input approved.input);
      Gate.Ineligible
    in
    let retry () =
      match Gate.decide_review ~authorize:no_longer_current call with
      | Ok (Gate.Deferred { approval_id; reason = Human_requested; _ }) -> approval_id
      | Ok _ | Error _ -> Alcotest.fail "the current manager needs a pending question"
    in
    let next = retry () in
    Alcotest.(check bool) "the obsolete decision is not a pending question"
      false (String.equal original next);
    reload base_path;
    Alcotest.(check string) "one replacement after reload" next (retry ());
    check_untouched "visible in the pending queue" (pending ~base_path next);
    let approve ~answer:_ ~approved:_ = Gate.Eligible in
    (match Gate.decide_review ~cycle_grant:(human_grant call original) ~authorize:approve call with
     | Error Gate.Approval_not_applicable -> ()
     | Ok _ | Error _ -> Alcotest.fail "the retired review cannot be spent later");
    resolve_human ~base_path next;
    match Gate.decide_review ~cycle_grant:(human_grant call next) ~authorize:approve call with
    | Ok (Gate.Allow { source = One_shot_resolution id; _ }) ->
      Alcotest.(check string) "only the new review" next id
    | Ok _ | Error _ -> Alcotest.fail "expected the replacement decision")
;;

let test_human_slack_registration_survives_restart () =
  with_workspace (fun config keeper_name ->
    let module Channel = Keeper_continuation_channel in
    let module F = Masc_test_rbac_fixture in
    let module Reviewer = Masc.Keeper_approval_reviewer in
    let base_path = config.Masc.Workspace.base_path in
    F.with_fixture ~base_path @@ fun fx ->
    let team = "T123" and user = "U0MEMBER1" and app_id = "AWORKER" in
    F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"worker-id" ~engine_name:keeper_name;
    ignore (F.register_slack_owner fx ~keeper:keeper_name ~owner:fx.worker_user_id ~team ~user ~app_id);
    let previous = Env_config_slack.connector_state () in
    Fun.protect ~finally:(fun () ->
      Slack_apps.remove_keeper_app ~keeper_name;
      Env_config_slack.configure_connector previous)
    @@ fun () ->
    Env_config_slack.configure_connector Env_config_slack.Enabled;
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [keeper_name, Slack_apps.Starting { bot_token = "worker-credential" }];
    let public =
      Channel.slack_direct_message ~sender_team_id:(Some team) ~direct_messages_team_id:team
        ~team_id:(Some team) ~channel_id:"D1" ~thread_ts:None ~user_id:user
      |> get Fun.id
    in
    let registered reference = Channel.with_slack_registration public reference |> get Fun.id in
    let original = registered (Authz_record.Hash.to_hex (F.slack_owner_link fx ~keeper:keeper_name)) in
    let call = { (human_request config keeper_name) with continuation_channel = Some original } in
    let id = ask call in
    reload base_path;
    let entry = pending ~base_path id in
    Alcotest.(check bool) "the queue remembers the registration" true
      (Channel.same_route original entry.continuation_channel);
    let fields =
      Masc.Keeper_approval_queue_projection.pending_entry_json_fields
        ~input:(Masked_and_original_input { decides = String.equal keeper_name }) entry
    in
    Alcotest.(check bool) "the pending event contains only Slack coordinates" true
      (Yojson.Safe.equal (Channel.to_yojson public) (List.assoc "continuation_channel" fields));
    let actor = F.worker_actor fx in
    let caller = Masc_test_deps.gate_caller actor in
    let reviewer = Reviewer.from_session Keeper_review (fun () ->
      Some ((Authz_zone.snapshot fx.zone).state, caller))
    in
    let resolve () = AQ.resolve_as_reviewer ~base_path ~id ~reviewer ~decision:Rule_types.Decision.Approve () in
    (match resolve () with
     | Error (AQ.Not_found _) -> ()
     | Error _ | Ok _ -> Alcotest.fail "an unverified Slack app must leave the question open");
    let bot : Slack_app.bot_identity =
      { bot_user_id = "U0WORKERBOT"; bot_app_id = app_id; team_id = team
      ; bot_name = None; team_name = None }
    in
    (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id) with
     | Ok () -> ()
     | Error _ -> Alcotest.fail "the personal Keeper's app must be verified");
    ignore (resolve () |> get AQ.resolve_error_to_string);
    reload base_path;
    let resolution =
      Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name
      |> get Fun.id
      |> List.find_map (fun (s : Keeper_event_queue_state.pending_selection) ->
           match s.source.payload with
           | Hitl_resolved r when String.equal id r.approval_id -> Some r
           | _ -> None)
      |> function
      | Some wake -> wake
      | None -> Alcotest.fail "no wake for the approved Slack request"
    in
    let grant () = Gate.cycle_grant_of_resolution resolution |> Option.get in
    let authorize ~answer ~(approved : Rule_types.pending_approval) =
      eligibility (answer = Grant.Answered_by_person actor && Yojson.Safe.equal approved.input call.input)
    in
    let run route =
      Gate.decide_review ~authorize ~cycle_grant:(grant ())
        { call with continuation_channel = Some route }
    in
    let refused route =
      match run route with
      | Error Gate.Approval_not_applicable -> ()
      | _ -> Alcotest.fail "a missing, replaced or spent registration cannot use this review"
    in
    refused public;
    refused (registered (Agent_core_sha256.hex "replacement"));
    (match run original with
     | Ok (Gate.Allow { source = One_shot_resolution used; _ }) ->
       Alcotest.(check string) "the original decision authorizes the call" id used
     | _ -> Alcotest.fail "the resumed call lost its approval");
    reload base_path;
    refused original)
;;

let test_human_wake_settlement () =
  let module Intake = Masc.Keeper_heartbeat_stimulus_intake in
  let module Result_row = Masc.Keeper_approval_queue_result in
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let pending_wakes () =
      Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name
      |> get Fun.id
      |> List.filter_map (fun (selection : Keeper_event_queue_state.pending_selection) ->
           match selection.source.payload with
           | Hitl_resolved resolution -> Some (selection, resolution)
           | _ -> None)
    in
    let first_wake id =
      match pending_wakes () with
      | (selection, resolution) :: _ ->
        Alcotest.(check string) "first pending approval" id resolution.approval_id;
        selection, resolution
      | [] -> Alcotest.fail "the keeper lost its wake"
    in
    let settle id =
      let selection, resolution = first_wake id in
      let write () =
        match AQ.ensure_settled_continuation_chat_projection ~base_path ~keeper_name ~keep_unused:false ~resolution with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok (Continuation_projection_not_ready | Continuation_projection_left_for_next_turn) ->
          Alcotest.fail "no later turn is due"
        | Error reason -> Alcotest.fail reason
      in
      write ();
      reload base_path;
      write ();
      let delivery = AQ.approved_resolution_delivery ~base_path ~id
        |> get Result_row.grant_error_to_string in
      Alcotest.(check bool) "a closed review claims no host replay" true
        (delivery.progress = Spent None);
      let message = Masc.Keeper_gate_replay.user_message_with_hitl_resolution
          ~base_path ~user_message:"continue" (Some resolution) in
      Alcotest.(check bool) "nothing asks for the call again or claims a result of it" true
        (List.is_empty message.instruction_resolutions && List.is_empty message.replay_evidence);
      (match Intake.reconcile_spent_selection ~config ~keeper_name selection with
       | Ok Spent_grant_replay_acknowledged -> ()
       | Ok _ -> Alcotest.fail "the next decision is still blocked"
       | Error reason -> Alcotest.fail reason)
    in
    let audited id event =
      Keeper_approval.Audit.read_recent ~base_path ()
      |> get Keeper_approval.Audit.read_error_to_string
      |> List.filter (fun row ->
        let open Yojson.Safe.Util in
        member "id" row = `String id
        && member "event" row = `String (Keeper_approval.Audit.event_to_string event))
      |> List.length
    in
    let check_audit what id ~used ~unused =
      Alcotest.(check (pair int int)) what (used, unused)
        (audited id Grant_consumed, audited id Grant_closed_unused)
    in
    let first = ask call in
    resolve_human ~base_path first;
    let _, wake = first_wake first in
    let other = Keeper_continuation_channel.dashboard ~thread_id:"other" |> get Fun.id in
    (match AQ.ensure_settled_continuation_chat_projection ~base_path ~keeper_name
             ~keep_unused:false
             ~resolution:{ wake with channel = other } with
     | Error _ | Ok (Continuation_projection_not_ready | Continuation_projection_left_for_next_turn) -> ()
     | Ok Continuation_projection_recorded -> Alcotest.fail "a different route cannot close a review");
    let changed = { call with input =
      `Assoc [ "call", `String "publish"; "writers", `List [`String "first"; `String "new"] ] } in
    let authorize ~answer ~(approved : Rule_types.pending_approval) =
      eligibility (by_reviewer answer && Yojson.Safe.equal changed.input approved.input)
    in
    (match Gate.decide_review ~authorize ~cycle_grant:(human_grant call first) changed with
     | Error Authority_changed -> ()
     | _ -> Alcotest.fail "the writers changed");
    let next = ask changed in
    resolve_human ~base_path next;
    settle first;
    check_audit "a review no call took is closed unused" first ~used:0 ~unused:1;
    ignore (first_wake next);
    (match Gate.decide_review ~authorize ~cycle_grant:(human_grant changed next) changed with
     | Ok (Gate.Allow { source = One_shot_resolution id; _ }) ->
       Alcotest.(check string) "only the new decision authorizes the effect" next id
     | _ -> Alcotest.fail "the new call cannot run");
    settle next;
    check_audit "a review its call took is not closed again" next ~used:1 ~unused:0;
    let unused = ask call in
    Alcotest.(check bool) "the skipped decision cannot return" false (String.equal first unused);
    resolve_human ~base_path unused;
    settle unused;
    Alcotest.(check bool) "a settled review grants no further call" false
      (String.equal unused (ask call));
    Alcotest.(check int) "no pending wake after a settled turn" 0 (List.length (pending_wakes ())))
;;

let test_dashboard_review_checks_the_pending_keeper () =
  let module R = Server_keeper_event_readers in
  let module F = Masc_test_rbac_fixture in
  let module Http = Server_dashboard_http in
  with_workspace (fun config keeper_name ->
    let base_path = config.Masc.Workspace.base_path in
    let now = ref F.default_now_ms in
    F.with_fixture ~base_path ~operator_keepers:[ keeper_name ] ~now_ms:(fun () -> !now)
    @@ fun fx ->
    let other = "worker-keeper" in
    F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"worker-id" ~engine_name:other;
    let meta = Masc_test_deps.meta_of_json_fixture
        (`Assoc ["name", `String other; "trace_id", `String "private-review"]) |> get Fun.id in
    Masc.Keeper_meta_store.replace_snapshot config meta |> get Fun.id;
    ignore (Mode.set config ~actor:(F.admin_actor fx) Mode.Manual |> get Fun.id);
    let request ~authorization ~session_cookies ~csrf =
      R.admission (Masc.Route_access.Token_permission Masc_domain.CanAdmin)
        { Masc.Auth_gate.credentials =
            { Authz_credential_presentation.authorization; internal_token = []
            ; session_cookies; query_credential = false }
        ; method_ = Unsafe; origin = Same_origin; csrf }
    in
    let session cookie =
      request ~authorization:[] ~session_cookies:[ Authz_browser_session.Cookie.to_value cookie ]
        ~csrf:(Some (Authz_browser_session.csrf_token cookie))
    in
    let bearer headers =
      request ~authorization:[ List.assoc "authorization" headers ] ~session_cookies:[] ~csrf:None
    in
    let admin = session fx.admin_session in
    let call = human_request config keeper_name in
    let id = ask call in
    let resolve ?(via = Masc.Keeper_approval_reviewer.Dashboard_gate) ?(remember = false)
        admission ~id decision =
      Http.dashboard_gate_resolve_http_json ~workspace_config:config ~base_path
        ~reviewer:(R.gate_reviewer via (Some admission))
        ~args:(`Assoc
          [ "id", `String id; "decision", `String decision; "reason", `String "declined"
          ; "remember_rule", `Bool remember
          ; "keeper_name", `String keeper_name; "created_by", `String "not-the-reviewer" ]) ()
    in
    let denied ?via admission id =
      List.iter (fun decision ->
        match resolve ?via admission ~id decision with
        | Error (Http.Gone (AQ.Not_found _)) -> ()
        | Error e -> Alcotest.fail (Http.approval_resolve_http_error_to_string e)
        | Ok _ -> Alcotest.fail "a caller without authority decided a request")
        [ "approve"; "reject" ]
    in
    let other_call = human_request config other in
    let other_id = ask other_call in
    denied admin other_id;
    check_untouched "another person's Keeper" (pending ~base_path other_id);
    let owner = session fx.worker_session and via = Masc.Keeper_approval_reviewer.Keeper_review in
    denied owner other_id;
    denied ~via admin other_id;
    denied ~via owner id;
    denied ~via (bearer (F.pat_headers fx.admin_pat)) id;
    denied ~via (request ~authorization:[]
              ~session_cookies:[ Authz_browser_session.Cookie.to_value fx.worker_session ]
              ~csrf:None) other_id;
    let ordinary =
      Gate.decide ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
        ~keeper_always_allow:false (workspace_write ~base_path ~keeper_name:other)
      |> deferred_id "a separate workspace approval"
    in
    denied ~via owner ordinary;
    check_untouched "the Keeper endpoint cannot decide ordinary actions" (pending ~base_path ordinary);
    (match resolve ~via ~remember:true owner ~id:other_id "approve" with
     | Error (Http.Bad_request _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a person-only decision cannot authorize a standing rule");
    check_untouched "the question still needs a single decision" (pending ~base_path other_id);
    ignore (resolve ~via owner ~id:other_id "approve" |> get Http.approval_resolve_http_error_to_string);
    denied (session fx.worker_session) id;
    denied (bearer (F.service_headers fx.service_credential)) id;
    denied (bearer (F.pat_headers fx.admin_pat)) id;
    denied (request ~authorization:[] ~session_cookies:[] ~csrf:None) id;
    denied (request ~authorization:[]
              ~session_cookies:[ Authz_browser_session.Cookie.to_value fx.admin_session ]
              ~csrf:None) id;
    check_untouched "still needs the Keeper's operator" (pending ~base_path id);
    ignore (resolve admin ~id "approve" |> get Http.approval_resolve_http_error_to_string);
    let expires = ask { call with input = `Assoc [ "call", `String "after-expiry" ] } in
    now := max_int;
    denied admin expires;
    check_untouched "expired browser session" (pending ~base_path expires);
    denied admin id;
    reload base_path;
    let verify (call : Gate.request) id actor =
      let authorize ~answer ~(approved : Rule_types.pending_approval) =
        Alcotest.(check bool) "reviewed by the authenticated session" true
          (answer = Grant.Answered_by_person actor);
        eligibility (Yojson.Safe.equal approved.input call.input)
      in
      match Gate.decide_review ~authorize ~cycle_grant:(human_grant call id) call with
      | Ok (Gate.Allow { source = One_shot_resolution receipt; _ }) ->
        Alcotest.(check string) "the authorized request reached execution" id receipt
      | _ -> Alcotest.fail "the signed-in reviewer's decision was lost"
    in
    verify call id (F.admin_actor fx);
    verify other_call other_id (F.worker_actor fx))
;;

let test_human_replacement_during_review ~authorized () =
  with_workspace (fun config keeper_name ->
    let call = human_request config keeper_name in
    let base_path = call.base_path in
    let original = ask call in
    resolve_human ~base_path original;
    let replacement = ref None in
    (* A second submission closes the old review before the first
       authorization check returns. Only the new question can be answered. *)
    let authorize ~answer:_ ~approved:_ =
      let expired ~answer:_ ~approved:_ = Gate.Ineligible in
      match Gate.decide_review ~authorize:expired call with
      | Ok (Gate.Deferred { approval_id; reason = Human_requested; _ }) ->
        replacement := Some approval_id;
        eligibility authorized
      | Ok _ | Error _ -> Alcotest.fail "the competing submission should replace the review"
    in
    let waiting =
      match Gate.decide_review ~authorize call with
      | Ok (Gate.Deferred { approval_id; reason = Human_requested; _ }) -> approval_id
      | Ok _ | Error _ -> Alcotest.fail "wait for the competing submission's question"
    in
    Alcotest.(check (option string)) "the same replacement" !replacement (Some waiting);
    Alcotest.(check bool) "the original review is closed" false (String.equal original waiting);
    reload base_path;
    match AQ.list_pending_entries_for_workspace ~base_path |> get storage_error with
    | [entry] -> Alcotest.(check string) "one visible question" waiting entry.id
    | _ -> Alcotest.fail "expected exactly one pending question")
;;

let test_human_duplicate_wake_during_review ~resuming () =
  with_workspace (fun config keeper_name ->
    let call = { (human_request config keeper_name) with continuation_channel = None } in
    let base_path = call.base_path in
    let id = ask call in
    resolve_human ~base_path id;
    let resolution =
      Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name
      |> get Fun.id
      |> Keeper_event_queue.to_list
      |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
           match stimulus.payload with
           | Hitl_resolved value when String.equal value.approval_id id -> Some value
           | _ -> None)
      |> Option.get
    in
    let wake () =
      Gate.cycle_grant_of_resolution resolution |> Option.get
    in
    let matches ~answer ~(approved : Rule_types.pending_approval) =
      eligibility (by_reviewer answer && Yojson.Safe.equal call.input approved.input)
    in
    let executions = ref 0 in
    (* The first check yields while a second wake spends the approval. *)
    let authorize ~answer ~(approved : Rule_types.pending_approval) =
      match Gate.decide_review ~cycle_grant:(wake ()) ~authorize:matches call with
      | Ok (Gate.Allow { source = One_shot_resolution _; _ }) ->
        incr executions;
        matches ~answer ~approved
      | _ -> Alcotest.fail "the competing wake should spend this review"
    in
    let cycle_grant = if resuming then Some (wake ()) else None in
    match Gate.decide_review ?cycle_grant ~authorize call with
    | Error Gate.Approval_not_applicable ->
      Alcotest.(check int) "the competing wake released one effect" 1 !executions;
      reload base_path;
      Alcotest.(check int) "no new question after execution" 0
        (List.length (AQ.list_pending_entries_for_workspace ~base_path |> get storage_error))
    | Error _ | Ok _ -> Alcotest.fail "a spent review cannot be executed or awaited")
;;

(* The same review, asked while the Gate mode lets the judge answer first. *)
let judged_request config keeper_name =
  { (human_request config keeper_name) with
    operation = Gate.scoped_review_operation Judge_first }
;;

let park ?destination (call : Gate.request) =
  match
    Gate.decide_review ?destination
      ~authorize:(fun ~answer:_ ~approved:_ -> Gate.Ineligible)
      call
  with
  | Ok (Gate.Deferred { approval_id; _ }) -> approval_id
  | Ok (Unavailable why) -> Alcotest.fail (Gate.unavailable_reason_to_string why)
  | Ok (Allow _ | Refused _) | Error _ -> Alcotest.fail "the review needs an answer"
;;

let judge_approves ~base_path id =
  ignore
    (AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
       ~source:Rule_types.Auto_judge ~created_by:"auto_judge:run" ()
     |> get AQ.resolve_error_to_string)
;;

(* No server root switch runs here, so a judge that is started marks its row
   as unable to start. A row nobody asked it for keeps its first shape. *)
let reached_the_judge (entry : Rule_types.pending_approval) =
  match entry.summary_attempt_disposition with
  | Summary_attempt_pre_worker_unavailable _ -> true
  | _ -> false
;;

let test_judge_is_asked_where_the_mode_lets_it () =
  List.iter
    (fun (mode, asked) ->
      with_workspace (fun config keeper_name ->
        ignore (Mode.set config ~actor:"operator" mode |> get Fun.id);
        let call = judged_request config keeper_name in
        let base_path = call.base_path in
        let entry = pending ~base_path (park call) in
        Alcotest.(check bool) (Mode.to_string mode ^ " asks the judge") asked
          (reached_the_judge entry);
        check_waits_for_person ~base_path "a judge that cannot start leaves a person" entry;
        let another = `Assoc [ "call", `String "another" ] in
        let person =
          pending ~base_path (park { (human_request config keeper_name) with input = another })
        in
        check_untouched "a person-only review" person))
    [ Mode.Auto_judge, true; Always_allow, true; Manual, false ]
;;

(* A row that waited for a person under Manual goes to the judge when the mode
   lets it, and the same call under the other operation is the same question. *)
let test_mode_change_moves_the_waiting_row () =
  with_workspace (fun config keeper_name ->
    let set mode = ignore (Mode.set config ~actor:"operator" mode |> get Fun.id) in
    let call = judged_request config keeper_name in
    let base_path = call.base_path in
    let recover () = ignore (Gate.request_operator_auto_judge_recovery ~base_path |> get Fun.id) in
    set Mode.Always_allow;
    recover ();
    set Mode.Manual;
    (* Nothing goes to the judge here, so a missing judge is no failure. *)
    recover ();
    let id = park call in
    check_untouched "Manual leaves it to a person" (pending ~base_path id);
    Alcotest.(check string) "one call has one question" id
      (park (human_request config keeper_name));
    set Mode.Always_allow;
    recover ();
    let entry = pending ~base_path id in
    Alcotest.(check bool) "Always Allow asks the judge" true (reached_the_judge entry);
    check_waits_for_person ~base_path "a judge that cannot start leaves a person" entry)
;;

(* Finding out where a call leaves its words can cost a request to a service. The
   Gate asks when a judge will read the answer, and leaves it in the row beside the
   turn, where the judge looks. *)
let place = `Assoc [ "place", `String "masc" ]

let looked_at f =
  let looks = ref 0 in
  let result =
    f (fun () ->
      incr looks;
      Some place)
  in
  result, !looks
;;

let in_a_turn (call : Gate.request) =
  { call with
    causal_context =
      Some
        { Gate.turn_id = Some 1
        ; origin = Keeper_approval_origin.unavailable
        ; snapshot = (fun () -> `Assoc [ "user_message", `String "tell the others" ])
        }
  }
;;

let check_row ~base_path label ~told id =
  let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
  let turn = [ "user_message", `String "tell the others" ] in
  Alcotest.(check (option json)) label
    (Some (`Assoc (if told then turn @ [ "destination", place ] else turn)))
    (pending ~base_path id).request_context
;;

let test_only_a_judge_is_told_the_place () =
  let asks mode label ~told ask =
    with_workspace (fun config keeper_name ->
      ignore (Mode.set config ~actor:"operator" mode |> get Fun.id);
      let base_path = config.Masc.Workspace.base_path in
      let id, looks = looked_at (ask config keeper_name) in
      Alcotest.(check int) (label ^ ": looked at") (if told then 1 else 0) looks;
      check_row ~base_path label ~told id;
      let again, looks = looked_at (ask config keeper_name) in
      Alcotest.(check string) (label ^ ": still one question") id again;
      Alcotest.(check int) (label ^ ": nobody looks for the same call again") 0 looks)
  in
  let call config keeper_name destination =
    let base_path = config.Masc.Workspace.base_path in
    Gate.decide ~destination ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
      ~keeper_always_allow:false
      (in_a_turn (workspace_write ~base_path ~keeper_name))
    |> deferred_id "a call"
  in
  let review request config keeper_name destination =
    park ~destination (in_a_turn (request config keeper_name))
  in
  asks Mode.Auto_judge "a call the judge decides" ~told:true call;
  asks Mode.Manual "a call a person decides" ~told:false call;
  asks Mode.Auto_judge "a review the judge may answer" ~told:true (review judged_request);
  asks Mode.Auto_judge "a review only a person answers" ~told:false (review human_request);
  with_workspace (fun config keeper_name ->
    ignore (Mode.set config ~actor:"operator" Mode.Always_allow |> get Fun.id);
    let base_path = config.Masc.Workspace.base_path in
    match
      looked_at (fun destination ->
        Gate.decide ~destination ~keeper_always_allow:false
          (workspace_write ~base_path ~keeper_name))
    with
    | Gate.Allow _, looks -> Alcotest.(check int) "a call nobody decides" 0 looks
    | (Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _), _ ->
      Alcotest.fail "Always Allow asked about a call")
;;

(* An answer that counts no more is spent, and the judge is asked again. *)
let test_a_review_asked_again_tells_the_place () =
  with_workspace (fun config keeper_name ->
    ignore (Mode.set config ~actor:"operator" Mode.Auto_judge |> get Fun.id);
    let call = in_a_turn (judged_request config keeper_name) in
    let base_path = call.base_path in
    let first = park ~destination:(fun () -> Some place) call in
    judge_approves ~base_path first;
    let answered () =
      Grant.approved_resolution_request ~base_path ~id:first
      |> get Masc.Keeper_approval_queue_result.grant_error_to_string
      |> Option.is_some
    in
    let looks = ref [] in
    let again =
      park call ~destination:(fun () ->
        looks := answered () :: !looks;
        Some place)
    in
    Alcotest.(check bool) "a new question" false (String.equal first again);
    Alcotest.(check bool) "the first answer is spent" false (answered ());
    Alcotest.(check (list bool)) "looked at once, before that" [ true ] !looks;
    check_row ~base_path "the new row" ~told:true again)
;;

let test_history_names_the_held_tool () =
  with_workspace (fun config keeper_name ->
    let input = `Assoc [ "tool", `String "Write"; "arguments", `String "{}" ] in
    let call = { (judged_request config keeper_name) with input } in
    let base_path = call.base_path in
    let id = park call in
    resolve_human ~base_path id;
    match
      Keeper_approval.Audit.list_recent_resolved_where ~base_path
        ~now_ts:(Unix.gettimeofday ()) ~reads_keeper:(String.equal keeper_name) ~turn_ref:None
        ~limit:Keeper_approval.Audit.recent_resolved_history_limit
        ~window_minutes:Keeper_approval.Audit.recent_resolved_default_window_minutes
    with
    | Ok { Keeper_approval.Audit.resolved_rows = [ row ]; _ } ->
      let field name = Json_util.assoc_string_opt name row in
      Alcotest.(check (option string)) "the operation" (Some call.operation) (field "tool_name");
      Alcotest.(check (option string)) "the tool it held" (Some "Write") (field "held_tool")
    | Ok _ | Error _ -> Alcotest.fail "the decision history does not hold one row")
;;

(* The arguments of a held call are a text the server printed. A field of that
   name in another request is the caller's, and so is a command: what a shell runs
   in it stays in sight. What else a command shows is the mask's own affair
   ([test_approval_text_mask]). *)
let test_only_a_review_reads_its_arguments_as_json () =
  with_workspace (fun config keeper_name ->
    let commands =
      [ {|{"db_password":1} // ; run1|}
      ; {|{"db_password":1} /* ; run1 ; */|}
      ; "{\"db_password\":\n\"run1\"\n}"
      ]
    in
    let text command password =
      Yojson.Safe.to_string (`Assoc [ "command", `String command; "db_password", password ])
    in
    List.iter
      (fun command ->
         let arguments = text command (`String "fake one") in
         let input = `Assoc [ "tool", `String "Execute"; "arguments", `String arguments ] in
         let call = { (judged_request config keeper_name) with input } in
         let entry = pending ~base_path:call.base_path (park call) in
         let shown tool_name =
           (Masc.Keeper_approval_queue_projection.shown_input { entry with tool_name }).input
           |> Json_util.assoc_string_opt "arguments"
         in
         let shows what expected shown =
           Alcotest.(check bool) (what ^ ": " ^ command) expected
             (match shown with
              | Some shown -> String_util.contains_substring shown what
              | None -> Alcotest.fail "the arguments of the held call are gone")
         in
         List.iter
           (fun review ->
              let shown = shown (Gate.scoped_review_operation review) in
              shows "fake one" false shown;
              shows "run1" true shown)
           [ Gate.Person_only; Gate.Judge_first ];
         shows "fake one" true (shown "identity_call");
         shows "run1" true (shown "identity_call");
         let direct = `Assoc [ "command", `String command ] in
         let shown =
           Masc.Keeper_approval_queue_projection.shown_input
             { entry with tool_name = "tool_execute"; input = direct }
         in
         shows "run1" true (Some (Yojson.Safe.to_string shown.input)))
      commands)
;;

let test_judge_answer_runs_once () =
  with_workspace (fun config keeper_name ->
    ignore (Mode.set config ~actor:"operator" Mode.Always_allow |> get Fun.id);
    let call = judged_request config keeper_name in
    let base_path = call.base_path in
    let id = park call in
    (match AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
             ~source:Rule_types.Always_allowed ~created_by:"rule" () with
     | Error (AQ.Human_resolution_required _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a remembered rule cannot answer a review");
    judge_approves ~base_path id;
    reload base_path;
    let decide authorize = Gate.decide_review ~cycle_grant:(human_grant call id) ~authorize call in
    (* The caller rechecks the judge's authority: a guest who wrote since, or
       a mode set to Manual, makes it ineligible. *)
    (match decide (fun ~answer ~approved:_ ->
       eligibility (answer <> Grant.Answered_by_judge)) with
     | Error Gate.Authority_changed -> ()
     | Ok _ | Error _ -> Alcotest.fail "a judge without authority released the call");
    let judge ~answer ~(approved : Rule_types.pending_approval) =
      eligibility (answer = Grant.Answered_by_judge
                   && Yojson.Safe.equal approved.input call.input)
    in
    (match decide judge with
     | Ok (Gate.Allow { source = One_shot_resolution used; _ }) ->
       Alcotest.(check string) "the judge's answer" id used
     | Ok _ | Error _ -> Alcotest.fail "the judge's answer did not release the call");
    match decide judge with
    | Error Gate.Approval_not_applicable -> ()
    | Ok _ | Error _ -> Alcotest.fail "one answer released two calls")
;;

let test_a_person_answers_what_the_judge_left () =
  with_workspace (fun config keeper_name ->
    let call = judged_request config keeper_name in
    let base_path = call.base_path in
    let id = park call in
    resolve_human ~base_path id;
    match Gate.decide_review ~cycle_grant:(human_grant call id) call
            ~authorize:(fun ~answer ~approved:_ -> eligibility (by_reviewer answer)) with
    | Ok (Gate.Allow { source = One_shot_resolution used; _ }) ->
      Alcotest.(check string) "the person's answer" id used
    | Ok _ | Error _ -> Alcotest.fail "a person could not answer the judge's row")
;;

let () =
  Alcotest.run "Gate judge lanes"
    [ ( "scoped human review"
      , [ Alcotest.test_case "one decision across modes and recovery" `Quick
            test_human_scope_survives_modes_and_restart
        ; Alcotest.test_case "a restored Slack approval is private, bound and single-use" `Quick
            test_human_slack_registration_survives_restart
        ; Alcotest.test_case "a changed scope, spent review and skipped call release the queue"
            `Quick test_human_wake_settlement
        ; Alcotest.test_case "bind the route and recheck before release" `Quick
            test_human_scope_rechecks_before_release
        ; Alcotest.test_case "verification fails after a committed consume" `Quick
            test_human_review_unverified_after_consume
        ; Alcotest.test_case "a superseded decision needs one visible question" `Quick
            test_human_replaces_an_obsolete_decision
        ; Alcotest.test_case "the session may decide the stored Keeper" `Quick
            test_dashboard_review_checks_the_pending_keeper
        ; Alcotest.test_case "two wakes can spend a review only once" `Quick
            (test_human_duplicate_wake_during_review ~resuming:true)
        ; Alcotest.test_case "a competing wake spends the review before deferral" `Quick
            (test_human_duplicate_wake_during_review ~resuming:false)
        ; Alcotest.test_case "two expired checks share one replacement" `Quick
            (test_human_replacement_during_review ~authorized:false)
        ; Alcotest.test_case "a successful check notices a concurrent replacement" `Quick
            (test_human_replacement_during_review ~authorized:true) ] )
    ; ( "scoped review the judge may answer"
      , [ Alcotest.test_case "every mode but Manual asks the judge" `Quick
            test_judge_is_asked_where_the_mode_lets_it
        ; Alcotest.test_case "a mode change moves the row that waits" `Quick
            test_mode_change_moves_the_waiting_row
        ; Alcotest.test_case "only a judge is told where a call goes" `Quick
            test_only_a_judge_is_told_the_place
        ; Alcotest.test_case "a review asked again tells it too" `Quick
            test_a_review_asked_again_tells_the_place
        ; Alcotest.test_case "the judge's answer runs one call" `Quick test_judge_answer_runs_once
        ; Alcotest.test_case "the history names the held tool" `Quick
            test_history_names_the_held_tool
        ; Alcotest.test_case "only a review reads its arguments as JSON" `Quick
            test_only_a_review_reads_its_arguments_as_json
        ; Alcotest.test_case "a person answers what the judge left" `Quick
            test_a_person_answers_what_the_judge_left ] )
    ; ( "external services lane in Manual"
      , [ Alcotest.test_case "workspace drain" `Quick test_workspace_drain_leaves_the_external_call
        ; Alcotest.test_case "boot recovery" `Quick test_boot_recovery_leaves_the_external_call
        ; Alcotest.test_case "operator retry" `Quick test_operator_retry_refuses_the_external_call
        ; Alcotest.test_case "a handed-over call" `Quick test_a_handed_over_call_is_never_the_auto_judges
        ] )
    ]
;;
