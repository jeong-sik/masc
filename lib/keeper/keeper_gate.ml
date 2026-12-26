include Keeper_gate_types
include Keeper_gate_authorization
include Keeper_gate_auto_judge_queue
include Keeper_gate_auto_judge_worker
include Keeper_gate_auto_judge_recovery

let deferred_submission request reason = function
  | Error error -> Unavailable (Queue_storage_unavailable error)
  | Ok (submission : Keeper_approval_queue_result.pending_submission) ->
    let approval_id = submission.approval_id in
    let audit_receipts =
      match submission.disposition with
      | Keeper_approval_queue_result.Pending_created receipt -> [ receipt ]
      | Keeper_approval_queue_result.Pending_deduplicated
      | Keeper_approval_queue_result.Folded_onto_unconsumed_grant -> []
    in
    let reason =
      match reason with
      | Judge_requested ->
        let drained =
          try
            drain_auto_judge_owner
              ~base_path:request.base_path
              ~keeper_name:request.keeper_name
              ()
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
            Error
              ("Auto Judge start failed before worker launch: "
               ^ Printexc.to_string exn)
        in
        (match drained with
         | Error detail -> Auto_judge_unavailable detail
         | Ok (outcome : auto_judge_drain_outcome) ->
           (match List.assoc_opt approval_id outcome.failures with
            | Some detail -> Auto_judge_unavailable detail
            | None -> Judge_requested))
      | Human_requested
      | Auto_judge_unavailable _
      | Mode_state_invalid _
      | Already_asked
      | Cable_handover _ -> reason
    in
    let persist_pre_worker_block ~reason_code detail =
      match
        Keeper_approval_queue.get_pending_entry_for_workspace
          ~base_path:request.base_path
          ~id:approval_id
      with
      | Error error -> Error error
      | Ok None -> Ok ()
      | Ok (Some entry) ->
        (match
           mark_pre_worker_unavailable entry ~reason_code ~operator_detail:detail
         with
         | Ok _ -> Ok ()
         | Error (Keeper_approval_queue_result.Exact_attempt_storage_error error) ->
           Error error
         | Error (Keeper_approval_queue_result.Exact_attempt_rejected rejection) ->
           ignore
             (Keeper_approval.Audit.record
                ~base_path:request.base_path
                ~event_type:
                  Keeper_approval.Audit.Auto_judge_block_observation_superseded
                ~id:approval_id
                ~keeper_name:request.keeper_name
                ~tool_name:request.operation
                ());
           Log.Keeper.warn
             ~keeper_name:request.keeper_name
             "Auto Judge pre-worker block observation superseded approval=%s \
              reason_code=%s reason=%s"
             approval_id
             (Keeper_approval_queue_rules_types
              .summary_attempt_pre_worker_unavailable_code_to_string
                reason_code)
             (Keeper_approval_queue_result.exact_attempt_error_to_string
                (Keeper_approval_queue_result.Exact_attempt_rejected rejection));
           Ok ())
    in
    (match reason with
     | Mode_state_invalid detail ->
       (match
          persist_pre_worker_block
            ~reason_code:
              Keeper_approval_queue_rules_types.Summary_pre_worker_mode_state_invalid
            detail
        with
        | Ok () -> Deferred { operation = request.operation; approval_id; reason; audit_receipts }
        | Error error -> Unavailable (Queue_storage_unavailable error))
     | Auto_judge_unavailable detail ->
       (match
          persist_pre_worker_block
            ~reason_code:
              Keeper_approval_queue_rules_types.Summary_pre_worker_auto_judge_unavailable
            detail
        with
        | Ok () -> Deferred { operation = request.operation; approval_id; reason; audit_receipts }
        | Error error -> Unavailable (Queue_storage_unavailable error))
     | Human_requested | Judge_requested | Already_asked | Cable_handover _ ->
       Deferred { operation = request.operation; approval_id; reason; audit_receipts })
;;

(* The same call may have been asked about while its judge was at work. That
   question stands as it was asked, so what a patch would have asked is not what
   the call waits for. *)
let reason_of_submission reason
  : (Keeper_approval_queue_result.pending_submission, _) result -> deferred_reason
  = function
  | Error _ | Ok { disposition = Pending_created _; approval_id = (_ : string) } -> reason
  | Ok
      { disposition = Pending_deduplicated | Folded_onto_unconsumed_grant
      ; approval_id = (_ : string)
      } ->
    (match reason with
     | Cable_handover _ -> Already_asked
     | Human_requested
     | Judge_requested
     | Auto_judge_unavailable _
     | Mode_state_invalid _
     | Already_asked -> reason)
;;

(* Only a judge is told the place, so a call that a person decides asks no
   service where it goes. *)
let judges_look reason (look : destination_look option) =
  match reason with
  | Judge_requested -> look
  | Human_requested
  | Auto_judge_unavailable _
  | Mode_state_invalid _
  | Already_asked
  | Cable_handover _ -> None
;;

(* Neither does a call whose question is open already: its row keeps what the
   judge was told first. *)
let destination_for request reason look =
  match judges_look reason look with
  | None -> None
  | Some look ->
    (match open_request request with
     | Ok None -> look ()
     | Ok (Some _) | Error _ -> None)
;;

let defer ?observation ?destination request reason =
  let cable_handover =
    match reason with
    | Cable_handover handover -> Some handover
    | Human_requested
    | Judge_requested
    | Auto_judge_unavailable _
    | Mode_state_invalid _
    | Already_asked -> None
  in
  let submission =
    submit
      ?observation
      ?cable_handover
      ?destination:(destination_for request reason destination)
      request
  in
  deferred_submission request (reason_of_submission reason submission) submission
;;

let observe_exact_rule_store_degraded (request : request) error =
  let detail = Keeper_approval_queue_rules_types.rule_store_error_to_string error in
  Log.Keeper.error
    ~keeper_name:request.keeper_name
    "exact Always Allowed rule lookup unavailable operation=%s: %s; deciding without it"
    request.operation
    detail;
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string ApprovalQueueFailures)
    ~labels:[ "keeper", request.keeper_name; "site", "exact_rule_lookup" ]
    ();
  ignore
    (Keeper_approval.Audit.record
       ~base_path:request.base_path
       ~event_type:Keeper_approval.Audit.Gate_exact_rule_store_degraded
       ~id:(Keeper_approval_queue.generate_id ())
       ~keeper_name:request.keeper_name
       ~tool_name:request.operation
       ?turn_id:(request_turn_id request)
       ?task_id:request.task_id
       ())
;;

let observe_exact_rule_expired
      (request : request)
      (rule_match : Keeper_approval_queue_rules_types.rule_match)
  =
  Log.Keeper.warn
    ~keeper_name:request.keeper_name
    "exact Always Allowed rule %s expired operation=%s; deciding without it"
    rule_match.rule_id
    request.operation;
  ignore
    (Keeper_approval.Audit.record
       ~base_path:request.base_path
       ~event_type:Keeper_approval.Audit.Gate_exact_rule_expired
       ~id:(Keeper_approval_queue.generate_id ())
       ~keeper_name:request.keeper_name
       ~tool_name:request.operation
       ?turn_id:(request_turn_id request)
       ?task_id:request.task_id
       ~rule_match
       ())
;;

(* Sorted before the judge is paid. What the judge answers is whether an
   effect lands beyond the operator, and a speak lands none: the audio plays
   on the operator's own speakers (or a dashboard device the operator
   connected) and the utterance is appended to the keeper's own chat. The
   text does reach the operator-configured TTS provider first, the way a
   [web_search] query reaches its provider, which the observation table
   already admits without a judge. Derived from the replayable vocabulary so
   a Gate operation added later fails to compile here until someone says
   where its effect lands. Manual mode never asks this: an operator who
   asked to see everything sees speech too. *)
type before_judge =
  | Local_output_only
  | Observation of Keeper_gate_readonly.classification

let classify_before_judge ?shell_ir (request : request) =
  match replayable_operation request.operation with
  | Some Replay_voice_speak -> Local_output_only
  | Some
      ( Replay_write
      | Replay_execute
      | Replay_network_read
      | Replay_connector_post
      | Replay_connector_reaction
      | Replay_connector_thread
      | Replay_connector_slack_session
      | Replay_identity
      | Replay_media_read
      | Replay_code_query )
  | None ->
    Observation
      (Keeper_gate_readonly.classify_request
         ~shell_ir
         ~operation:request.operation
         ~sandbox_profile:request.sandbox_profile
         ~input:request.input)
;;

(* The box is asked after every cheaper authority has declined. A completed
   payload remains its exact restricted result, including nonzero exits.
   Only setup/refusal or unavailable-box evidence retains the Judge; payload
   failure alone never requests effect permission or licenses replay. *)
let decide_after_observation ?destination request ~observe =
  let defer = defer ?destination in
  match observe with
  | None -> defer request Judge_requested
  | Some run ->
    (match (run () : observation) with
     | Observed_result execution ->
       let source = Observed_in_box execution in
       let audit_receipt =
         audit_allow
           request
           ~decision_source:Keeper_approval_queue_rules_types.Always_allowed
           source
       in
       Allow { source; audit_receipts = [ audit_receipt ] }
     | Observed_refused { status; stderr; refusal_kind } ->
       (* Review 5192723206: no refusal the box's own setup channel can
          report justifies allowing without the judge — every refusal is
          the box NOT applying and the program never starting, so it says
          nothing about what the program would have reached. (What a started
          program was refused is in its own receipt.) Every refused observe
          keeps the judge, and the refusal travels to the judge for
          weighing. *)
       let () =
         Log.Keeper.info
           ~keeper_name:request.keeper_name
           "observe run refused operation=%s %s stderr_bytes=%d \
            refusal_kind=%s; the judge decides"
           request.operation
           (status_label status)
           (String.length stderr)
           (Keeper_approval_queue_rules_types.observed_refusal_kind_to_string
              refusal_kind)
       in
       defer
         ~observation:(observed_refusal ~refusal_kind ~status ~stderr)
         request
         Judge_requested
     | Observed_partly_refused { refusal_kind } ->
       (* One stage's box applied and another stage's box
          could not be built. The row's observation means "nothing started",
          which is false here, so none is written; the judge weighs the
          request itself. *)
       Log.Keeper.info
         ~keeper_name:request.keeper_name
         "observe run partly refused (a stage's box applied) operation=%s refusal_kind=%s; \
          the judge decides"
         request.operation
         (Keeper_approval_queue_rules_types.observed_refusal_kind_to_string refusal_kind);
       defer request Judge_requested
     | Observation_unavailable reason ->
       (* Unlike Observed_refused, no box could be built at all here — a
          missing shim, an unadvertised box, a dispatch the typed gate
          itself refused. That silence says nothing about what the request
          would have reached (a missing box does not distinguish a network
          route from a plain filesystem write inside the keeper's own
          tree), so this keeps the judge exactly as before this stage
          existed. *)
       Log.Keeper.info
         ~keeper_name:request.keeper_name
         "observe run unavailable operation=%s reason=%s; the judge decides"
         request.operation
         reason;
       defer request Judge_requested)
;;

(* What the Gate's configuration answers for a request before anything is
   written: no audit receipt, approval row or Auto Judge start. [decide]
   acts on it; [standing] reports it to a caller that must not leave a
   pending approval behind. [Plan_observe] is an Auto Judge request that
   only a run in the executor's box, or the judge, can settle. *)
type plan =
  | Plan_allow of authorization_source * Keeper_approval_queue_rules_types.rule_match option
  | Plan_defer of deferred_reason
  | Plan_observe

(* What the exact-rule lookup saw on the way to a plan. [decide] writes it
   to the approval audit; [standing] writes nothing. *)
type rule_note =
  | Rule_store_degraded of Keeper_approval_queue_rules_types.rule_store_error
  | Rule_expired of Keeper_approval_queue_rules_types.rule_match

let plan_from_selected_mode ~intent ?shell_ir request = function
  | Error detail -> Plan_defer (Mode_state_invalid detail)
  | Ok Keeper_gate_mode.Manual -> Plan_defer Human_requested
  | Ok Keeper_gate_mode.Auto_judge when intent = Keeper_tool_execute_typed_input.Request_effect ->
    Plan_defer Judge_requested
  | Ok Keeper_gate_mode.Auto_judge ->
    (* Observation-only requests have a deterministic safety answer —
       read-only argv dispatched into a disposable guest (the typed
       [sandbox_profile] on the request decides that), server-side
       [web_search] reads, and
       [web_fetch] GETs whose destination the fetch checks itself
       (the literal host, and the addresses a DNS name resolves to);
       paying the judge (or the human queue) for them is how a bare `ls`
       became an approval prompt and a keeper stopped searching. Manual
       mode is untouched: an operator who asked to see everything still
       sees everything. A speak is sorted the same way before the judge is
       paid ([classify_before_judge]): its effect lands on the operator's
       own outputs, so it is allowed as [Local_output]. *)
    (match classify_before_judge ?shell_ir request with
     | Local_output_only -> Plan_allow (Local_output, None)
     | Observation Keeper_gate_readonly.Static_observation -> Plan_allow (Readonly_sandbox, None)
     | Observation (Keeper_gate_readonly.Needs_judgment _ as classification) ->
       Log.Keeper.emit
         Log.Info
         ~keeper_name:request.keeper_name
         ~category:Log.Tool
         ~details:
           (`Assoc
              ([ "operation", `String request.operation
               ; "classification", Keeper_gate_readonly.classification_to_yojson classification
               ]
               @ (match request_turn_id request with
                  | Some turn_id -> [ "turn_id", `Int turn_id ]
                  | None -> [])))
         "Command requires judgment before observation";
       Plan_defer Judge_requested
     | Observation (Keeper_gate_readonly.Needs_observation reason as classification) ->
       (match reason with
        | Keeper_gate_readonly.Unproven_request -> ()
        | Keeper_gate_readonly.Git_configuration_override
        | Keeper_gate_readonly.Git_command_requires_execution _ ->
          Log.Keeper.emit
            Log.Info
            ~keeper_name:request.keeper_name
            ~category:Log.Tool
            ~details:
              (`Assoc
                 ([ "operation", `String request.operation
                  ; "classification", Keeper_gate_readonly.classification_to_yojson classification
                  ]
                  @ (match request_turn_id request with
                     | Some turn_id -> [ "turn_id", `Int turn_id ]
                     | None -> [])))
            "Git effects require execution evidence");
       Plan_observe)
  | Ok Keeper_gate_mode.Always_allow -> Plan_allow (Workspace_always_allow, None)
;;

(* The exact Always Allowed rule that lets this call run, if one does. *)
let exact_rule (request : request) =
  match
    Keeper_approval_queue_rules.find_matching_rule
      ~base_path:request.base_path
      ~keeper_name:request.keeper_name
      ~tool_name:request.operation
      ~input:request.input
      ()
  with
  | Error error -> [ Rule_store_degraded error ], None
  | Ok (Keeper_approval_queue_rules_types.Rule_match_active rule_match) -> [], Some rule_match
  | Ok (Keeper_approval_queue_rules_types.Rule_match_expired rule_match) ->
    [ Rule_expired rule_match ], None
  | Ok Keeper_approval_queue_rules_types.Rule_match_absent -> [], None
;;

let plan_without_cycle_grant ~intent ~read_mode ?shell_ir ~keeper_always_allow request =
  if keeper_always_allow
  then [], Plan_allow (Keeper_always_allow, None)
  else
    let mode = read_mode ~base_path:request.base_path in
    (match mode with
     | Ok Keeper_gate_mode.Always_allow -> [], Plan_allow (Workspace_always_allow, None)
     | Error _ | Ok (Keeper_gate_mode.Manual | Keeper_gate_mode.Auto_judge) ->
       let notes, rule = exact_rule request in
       ( notes
       , (match rule with
          | Some rule_match -> Plan_allow (Exact_always_rule rule_match.rule_id, Some rule_match)
          | None -> plan_from_selected_mode ~intent ?shell_ir request mode) ))
;;

let observe_rule_note request = function
  | Rule_store_degraded error -> observe_exact_rule_store_degraded request error
  | Rule_expired rule_match -> observe_exact_rule_expired request rule_match
;;

let allow_standing request ?rule_match source =
  let audit_receipt =
    audit_allow
      request
      ?rule_match
      ~decision_source:Keeper_approval_queue_rules_types.Always_allowed
      source
  in
  Allow { source; audit_receipts = [ audit_receipt ] }
;;

(* What the Gate answers when no patch has a say. *)
let decide_by_configuration
      ~intent
      ~read_mode
      ?shell_ir
      ?observe
      ?destination
      ~keeper_always_allow
      request
  =
  let notes, plan =
    plan_without_cycle_grant ~intent ~read_mode ?shell_ir ~keeper_always_allow request
  in
  List.iter (observe_rule_note request) notes;
  match plan with
  | Plan_allow (source, rule_match) -> allow_standing request ?rule_match source
  | Plan_defer reason -> defer ?destination request reason
  | Plan_observe -> decide_after_observation ?destination request ~observe
;;

(* A tool cable answers in place of the Gate mode, and of nothing else. What a
   person allowed for the whole Keeper or for this very call runs without a
   judge, so a Keeper that is always allowed has no patch read
   ([a_permission_already_given_stands] of proofs/tool_cable). *)
let decide_without_cycle_grant
      ~intent
      ~read_mode
      ?shell_ir
      ?observe
      ?destination
      ~keeper_always_allow
      request
  =
  let by_configuration () =
    decide_by_configuration
      ~intent
      ~read_mode
      ?shell_ir
      ?observe
      ?destination
      ~keeper_always_allow
      request
  in
  let permitted () =
    let notes, rule = exact_rule request in
    List.iter (observe_rule_note request) notes;
    rule
  in
  (* A queue that cannot say whether the call was asked about is an answer
     too: a judge could let it run a second time. *)
  let waiting () =
    match open_request request with
    | Ok None -> None
    | Ok (Some submission) -> Some (Ok submission)
    | Error error -> Some (Error error)
  in
  if keeper_always_allow
  then by_configuration ()
  else
    match Keeper_gate_cable.decide ?destination ~permitted ~waiting request with
    | Keeper_gate_cable.Not_taken -> by_configuration ()
    | Keeper_gate_cable.Permitted rule_match ->
      allow_standing request ~rule_match (Exact_always_rule rule_match.rule_id)
    | Keeper_gate_cable.Patches_unread ->
      defer request (Cable_handover Keeper_approval_queue_rules_types.Patches_unread)
    | Keeper_gate_cable.Waits_unread submission ->
      deferred_submission request Already_asked submission
    | Keeper_gate_cable.Taken (taken, ended) ->
      (match ended with
       | Tool_cable_laws.Runs_judged ->
         let source = Judged_by_cable taken in
         Allow { source; audit_receipts = [ audit_allow request source ] }
       | Tool_cable_laws.Asks_person note ->
         let { patch_id; judge_id; cable_id = _; call_id = _ } = taken in
         defer
           request
           (Cable_handover
              (Keeper_approval_queue_rules_types.Judge_asks { patch_id; judge_id; note }))
       | Tool_cable_laws.Waits_already submission ->
         deferred_submission request Already_asked submission
       | Tool_cable_laws.Call_stops stop -> Refused { taken; stop })
;;

let allow_consumed request approval_id grant_audit_receipt =
  let source = One_shot_resolution approval_id in
  let gate_audit_receipt = audit_allow request ~source_approval_id:approval_id source in
  Allow { source; audit_receipts = [ grant_audit_receipt; gate_audit_receipt ] }
;;

type review_authority = Scoped_review_laws.standing = Eligible | Ineligible | Unverified

type review_refusal =
  | Wrong_operation
  | Approval_not_applicable
  | Authority_changed
  | Authority_unverified

let review_refusal = function
  | Scoped_review_laws.Not_applicable -> Approval_not_applicable
  | Scoped_review_laws.Changed -> Authority_changed
  | Scoped_review_laws.Not_verified -> Authority_unverified
;;

(* When a Keeper asks for itself, route the decision to that Keeper.
   An explicit unroutable origin must never acquire a new destination. *)
let review_channel (request : request) =
  match request.continuation_channel with
  | None -> Keeper_continuation_channel.keeper ~keeper_name:request.keeper_name |> Result.to_option
  | Some channel when Keeper_continuation_channel.is_routable channel -> Some channel
  | Some _ -> None
;;

let review_reason operation =
  match scoped_review operation with
  | Some Judge_first -> Judge_requested
  | Some Person_only | None -> Human_requested
;;

(* The same call may already wait under the other review operation, from
   before the Gate mode changed. That row says who answers it. *)
let waiting_operation (request : request) = function
  | Ok
      { Keeper_approval_queue_result.disposition =
          Keeper_approval_queue_result.Pending_deduplicated
      ; approval_id
      } ->
    (match
       Keeper_approval_queue.get_pending_entry_for_workspace
         ~base_path:request.base_path
         ~id:approval_id
     with
     | Ok (Some entry) -> entry.Keeper_approval_queue_rules_types.tool_name
     | Ok None | Error _ -> request.operation)
  | Ok
      { disposition =
          ( Keeper_approval_queue_result.Pending_created _
          | Keeper_approval_queue_result.Folded_onto_unconsumed_grant )
      ; _
      }
  | Error _ -> request.operation
;;

let review_grant_unavailable error =
  match Keeper_approval_queue_result.resolution_absence_of_grant_error error with
  | Some _ -> Error Approval_not_applicable
  | None -> Ok (Unavailable (Approval_grant_unavailable error))
;;

(* Submission can find a decision instead of a pending question. Only the
   queue's exact request match may retire that decision. A different call
   on the same wake must leave the original approval available. *)
let defer_review ?destination ~authorize ~channel (request : request) =
  let module Grants = Keeper_approval_queue_grant in
  (* The evidence is written out once, for both questions that can follow. *)
  let written_out (context : causal_context) =
    let written = context.snapshot () in
    { context with snapshot = (fun () -> written) }
  in
  let request =
    { request with causal_context = Option.map written_out request.causal_context }
  in
  let submitted =
    submit
      ?destination:(destination_for request (review_reason request.operation) destination)
      request
  in
  let reason = review_reason (waiting_operation request submitted) in
  let pending () = Ok (deferred_submission request reason submitted) in
  match submitted with
  | Error _ | Ok { disposition = Pending_created _ | Pending_deduplicated; _ } -> pending ()
  | Ok { disposition = Folded_onto_unconsumed_grant; approval_id } ->
    match Grants.approved_review ~base_path:request.base_path ~id:approval_id
            ~keeper_name:request.keeper_name ~channel with
    | Error error -> review_grant_unavailable error
    | Ok None -> Error Approval_not_applicable
    | Ok (Some review) ->
      let remaining () =
        match Grants.review_wait_id review with
        | Error error -> review_grant_unavailable error
        | Ok None -> Error Approval_not_applicable
        | Ok (Some id) ->
          Ok (Deferred { operation = request.operation; approval_id = id
                       ; reason; audit_receipts = [] })
      in
      match authorize ~answer:review.answer ~approved:review.reviewed_entry with
      | Eligible -> remaining ()
      | Unverified -> Error Authority_unverified
      | Ineligible ->
        (* Close the stale grant using the durable one-shot transition. No
           effect is released. Concurrent submissions share the replacement.
           The place is looked up first, as the evidence is written out first: what
           takes long would hold the call between the two without a grant or a
           question. *)
        let place = Option.bind (judges_look reason destination) (fun look -> look ()) in
        match Grants.consume_review review with
        | Error error -> review_grant_unavailable error
        | Ok Consumption_not_matching -> Error Approval_not_applicable
        | Ok Consumption_already_committed -> remaining ()
        | Ok (Consumption_committed _) ->
          Ok (defer ~destination:(fun () -> place) request reason)
;;

let decide_review ?cycle_grant ?destination ~authorize (request : request) =
  if not (is_scoped_review request.operation) then Error Wrong_operation
  else
    match canonical_base_path request.base_path, review_channel request with
    | Error reason, _ ->
      Ok (Unavailable (Queue_storage_unavailable { path = request.base_path; reason }))
    | Ok _, None -> Error Approval_not_applicable
    | Ok base_path, Some channel ->
      let request = { request with base_path; continuation_channel = Some channel } in
      match cycle_grant with
      | None -> defer_review ?destination ~authorize ~channel request
      | Some grant ->
        match Atomic.get grant.state with
        | Cycle_grant_consumed | Cycle_grant_carried _ -> Error Approval_not_applicable
        | Cycle_grant_available wake when not (Keeper_continuation_channel.same_route channel wake.channel) ->
          Error Approval_not_applicable
        | Cycle_grant_available { approval_id; channel } ->
          let module Grants = Keeper_approval_queue_grant in
          match Grants.approved_review ~base_path ~id:approval_id
                  ~keeper_name:request.keeper_name ~channel with
          | Error error -> review_grant_unavailable error
          | Ok None -> Error Approval_not_applicable
          | Ok (Some review) ->
            let look () = authorize ~answer:review.answer ~approved:review.reviewed_entry in
            (* The queue serializes the durable consume across concurrent
               retries and different wakes. Never hold a lock over [look]. *)
            let spend () =
              match Grants.consume_review review with
              | Error error -> Scoped_review_laws.Could_not_spend error
              | Ok Consumption_already_committed -> Scoped_review_laws.Spent_before
              | Ok Consumption_not_matching -> Scoped_review_laws.Not_this_one
              | Ok (Consumption_committed receipt) ->
                Atomic.set grant.state Cycle_grant_consumed;
                Scoped_review_laws.Spent_now (allow_consumed request approval_id receipt)
            in
            match Scoped_review_laws.attempt look spend look with
            | Scoped_review_laws.Runs decision -> Ok decision
            | Scoped_review_laws.Refused why -> Error (review_refusal why)
            | Scoped_review_laws.Unavailable error -> review_grant_unavailable error
;;

let modes_decide (request : request) =
  Scoped_review_laws.modes_decide (review_operation request.operation)
;;

let decide_with_mode ?(intent = Keeper_tool_execute_typed_input.Auto) ~read_mode ?cycle_grant ?shell_ir ?observe ?destination ~keeper_always_allow request =
  if not (modes_decide request) then Unavailable Human_review_required
  else
  match canonical_base_path request.base_path with
  | Error reason ->
    Unavailable
      (Queue_storage_unavailable { path = request.base_path; reason })
  | Ok base_path ->
  let request = { request with base_path } in
  let grant_result =
    match cycle_grant with
    | None -> Cycle_grant_not_applicable
    | Some grant -> take_matching_cycle_grant grant request
  in
  match grant_result with
  | Cycle_grant_authorized (approval_id, grant_audit_receipt) ->
    allow_consumed request approval_id grant_audit_receipt
  | Cycle_grant_not_applicable ->
    decide_without_cycle_grant
      ~intent
      ~read_mode
      ?shell_ir
      ?observe
      ?destination
      ~keeper_always_allow
      request
  | Cycle_grant_temporarily_unavailable (approval_id, reason) ->
    record_cycle_grant_unavailable
      ~base_path:request.base_path
      ~keeper_name:request.keeper_name
      ~operation:request.operation
      ?turn_id:(request_turn_id request)
      ?task_id:request.task_id
      ~approval_id
      reason;
    Unavailable reason
;;

let decide ?(intent = Keeper_tool_execute_typed_input.Auto) ?cycle_grant ?shell_ir ?observe ?destination ~keeper_always_allow request =
  decide_with_mode
    ~read_mode:Keeper_gate_mode.read
    ~intent
    ?cycle_grant
    ?shell_ir
    ?observe
    ?destination
    ~keeper_always_allow
    request
;;

let decide_external_service ?cycle_grant ~keeper_always_allow request =
  decide_with_mode
    ~read_mode:Keeper_gate_mode.read_external
    ?cycle_grant
    ~keeper_always_allow
    request
;;

type standing =
  | Would_allow of authorization_source
  | Would_ask of deferred_reason
  | Would_be_unavailable of unavailable_reason

let standing ~keeper_always_allow request =
  if not (modes_decide request) then Would_be_unavailable Human_review_required
  else
  match canonical_base_path request.base_path with
  | Error reason ->
    Would_be_unavailable (Queue_storage_unavailable { path = request.base_path; reason })
  | Ok base_path ->
    let request = { request with base_path } in
    let (_ : rule_note list), plan =
      plan_without_cycle_grant
        ~intent:Keeper_tool_execute_typed_input.Auto
        ~read_mode:Keeper_gate_mode.read
        ~keeper_always_allow
        request
    in
    (match plan with
     | Plan_allow (source, (_ : Keeper_approval_queue_rules_types.rule_match option)) ->
       Would_allow source
     | Plan_defer reason -> Would_ask reason
     (* No box is offered, so [decide] would defer this to the judge. *)
     | Plan_observe -> Would_ask Judge_requested)
;;

module For_testing = struct
  type exact_completion =
    id:string ->
    input_hash:string ->
    sequence:int ->
    slot_id:string ->
    call_id:string ->
    plan_fingerprint:string ->
    request_body_sha256:string ->
    summary:Keeper_approval_queue_rules_types.hitl_context_summary ->
    ( Keeper_approval_queue_result.exact_attempt_transition
    , Keeper_approval_queue_result.exact_attempt_error )
      result

  let auto_judge_entry_ready = auto_judge_entry_ready

  let ready_auto_judges_for_owner ~base_path ~keeper_name entries =
    ready_auto_judges_for_owner ~base_path ~keeper_name entries
  ;;

  let claim_auto_judge = claim_auto_judge
  let release_auto_judge = release_auto_judge
  let active_auto_judges_for_owner = active_auto_judges_for_owner

  type owner_drain_outcome =
    { started_ids : string list
    ; failures : (string * string) list
    ; blocker : auto_judge_drain_blocker option
    }

  let drain_auto_judge_owners_with ~drain_owner owners =
    drain_auto_judge_owners_with
      ~drain_owner:(fun ~base_path ~keeper_name ->
        drain_owner ~base_path ~keeper_name
        |> Result.map (fun (outcome : owner_drain_outcome) ->
          outcome.started_ids, outcome.failures, outcome.blocker))
      owners
  ;;

  type nonrec hitl_worker_spawner = hitl_worker_spawner

  let spawn_auto_judge_entry_with_worker ~spawn_worker entry =
    match spawn_auto_judge_entry_with ~spawn_worker entry with
    | Ok Started -> Ok true
    | Ok Skipped -> Ok false
    | Error reason -> Error reason
  ;;

  let spawn_auto_judge_entry_with_detached_worker ~spawn_worker entry =
    if claim_auto_judge entry
    then
      match
        spawn_claimed_auto_judge_entry_detached_with ~spawn_worker entry
      with
      | Ok Started -> Ok true
      | Ok Skipped -> Ok false
      | Error reason -> Error reason
    else Ok false
  ;;

  let resume_persisted_auto_judges_with_exact_completion =
    resume_persisted_auto_judges_with
  ;;
end
