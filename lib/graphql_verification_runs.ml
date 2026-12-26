module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type verification_tool_disposition =
  | Vtd_completed
  | Vtd_deferred
  | Vtd_failed
[@@deriving enumerate]

let verification_tool_disposition_of = function
  | Tool_result.Completed () -> Vtd_completed
  | Tool_result.Deferred () -> Vtd_deferred
  | Tool_result.Failed () -> Vtd_failed

let verification_tool_disposition_name = function
  | Vtd_completed -> "COMPLETED"
  | Vtd_deferred -> "DEFERRED"
  | Vtd_failed -> "FAILED"

type verification_infrastructure_stage =
  | Vis_review_preparation
  | Vis_lookup_surface
[@@deriving enumerate]

let verification_infrastructure_stage_of = function
  | Verification_run_registry.Review_preparation -> Vis_review_preparation
  | Verification_run_registry.Lookup_surface -> Vis_lookup_surface

let verification_infrastructure_stage_name = function
  | Vis_review_preparation -> "REVIEW_PREPARATION"
  | Vis_lookup_surface -> "LOOKUP_SURFACE"

type goal_verification_review_kind =
  | Gvrk_proof
[@@deriving enumerate]

let goal_verification_review_kind_of = function
  | Goal_verification_run_registry.Proof -> Gvrk_proof

let goal_verification_review_kind_name = function
  | Gvrk_proof -> "PROOF"

type goal_evaluated_verdict_decision =
  | Gevd_approved
  | Gevd_rejected
[@@deriving enumerate]

let goal_evaluated_verdict_decision_name = function
  | Gevd_approved -> "APPROVED"
  | Gevd_rejected -> "REJECTED"

type verification_run_unavailable_reason = Vru_absent [@@deriving enumerate]

let verification_run_unavailable_reason_name = function
  | Vru_absent -> "ABSENT"

let verification_run_unavailable_reason_typ =
  Schema.enum "VerificationRunUnavailableReason"
    ~values:
      (List.map
         (fun v ->
            Schema.enum_value (verification_run_unavailable_reason_name v) ~value:v)
         all_of_verification_run_unavailable_reason)

let verification_run_unavailable_typ =
  Schema.obj "VerificationRunUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null verification_run_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let verification_run_result_typ :
    (Graphql_request_context.ctx, [ `VerificationRunResult ]) Schema.abstract_typ =
  Schema.union "VerificationRunResult"

let verification_run_unavailable_as_result =
  Schema.add_type verification_run_result_typ verification_run_unavailable_typ

let goal_verification_review_run_unavailable_typ =
  Schema.obj "GoalVerificationReviewRunUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null verification_run_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let goal_verification_review_run_result_typ :
    (Graphql_request_context.ctx, [ `GoalVerificationReviewRunResult ]) Schema.abstract_typ =
  Schema.union "GoalVerificationReviewRunResult"

let goal_verification_review_run_unavailable_as_result =
  Schema.add_type goal_verification_review_run_result_typ
    goal_verification_review_run_unavailable_typ

(* ------------------------------------------------------------------------- *)
(* Verification run & Task leaf types (shared by Schema.fix entity graph)    *)
(* ------------------------------------------------------------------------- *)

type verification_tool_call = {
  tool : Verification_run_registry.tool_observation;
  words_readable : bool;
}

let tool_calls ~words_readable tools =
  List.map (fun tool -> { tool; words_readable }) tools

type verification_run_completed_view = {
  vr_outcome : Verification_run_registry.outcome;
  vr_evaluator_runtime : string option;
  vr_elapsed_seconds : float;
  vr_tools : verification_tool_call list;
}

type verification_runs_snapshot = {
  vr_generated_at : string;
  vr_runs : Verification_run_registry.run list;
}

let verification_tool_disposition_typ =
  Schema.enum "VerificationToolDisposition"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (verification_tool_disposition_name v) ~value:v)
         all_of_verification_tool_disposition)

let verification_infrastructure_stage_typ =
  Schema.enum "VerificationInfrastructureStage"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (verification_infrastructure_stage_name v)
             ~value:v)
         all_of_verification_infrastructure_stage)

let verification_tool_observation_typ =
  Schema.obj "VerificationToolObservation"
    ~fields:
      [ Schema.field "toolName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            call.tool.tool_name)
      ; Schema.field "inputJson"
          ~doc:"What the verifier asked the tool, as JSON. Null when the caller may not read the files the verifier read."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            if call.words_readable then
              Some (Yojson.Safe.to_string call.tool.input)
            else None)
      ; Schema.field "disposition"
          ~typ:(Schema.non_null verification_tool_disposition_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            verification_tool_disposition_of call.tool.disposition)
      ; Schema.field "outputExcerpt"
          ~doc:"The start of the tool's answer. Null when the caller may not read the files the verifier read."
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            if call.words_readable then Some call.tool.output_excerpt else None)
      ; Schema.field "outputTruncated"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            call.tool.output_truncated)
      ; Schema.field "durationMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            call.tool.duration_ms)
      ; Schema.field "finishedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (call : verification_tool_call) ->
            call.tool.finished_at)
      ]

let string_field_obj type_name field_name =
  Schema.obj type_name
    ~fields:
      [ Schema.field field_name
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ value -> value)
      ]

let verification_outcome_approved_typ =
  string_field_obj "VerificationOutcomeApproved" "reason"

let verification_outcome_rejected_typ =
  string_field_obj "VerificationOutcomeRejected" "reason"

let verification_outcome_infrastructure_unavailable_typ =
  Schema.obj "VerificationOutcomeInfrastructureUnavailable"
    ~fields:
      [ Schema.field "stage"
          ~typ:(Schema.non_null verification_infrastructure_stage_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (stage, _detail) -> stage)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_stage, detail) -> detail)
      ]

let verification_outcome_not_reviewed_typ =
  Schema.obj "VerificationOutcomeNotReviewed"
    ~fields:
      [ Schema.field "gate"
          ~typ:(Schema.non_null Graphql_harness_health.harness_evaluation_gate_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (gate, _detail) -> gate)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_gate, detail) -> detail)
      ]

let verification_outcome_commit_failed_typ =
  string_field_obj "VerificationOutcomeCommitFailed" "detail"

let verification_outcome_execution_pending_typ =
  string_field_obj "VerificationOutcomeExecutionPending" "detail"

let verification_outcome_execution_repair_required_typ =
  string_field_obj "VerificationOutcomeExecutionRepairRequired" "detail"

let verification_outcome_raised_typ =
  string_field_obj "VerificationOutcomeRaised" "detail"

let verification_outcome_review_cancelled_typ =
  string_field_obj "VerificationOutcomeReviewCancelled" "detail"

let verification_outcome_superseded_typ =
  string_field_obj "VerificationOutcomeSuperseded" "authority"

let verification_outcome_typ :
    (Graphql_request_context.ctx, [ `VerificationOutcome ]) Schema.abstract_typ =
  Schema.union "VerificationOutcome"

let vo_as_approved =
  Schema.add_type verification_outcome_typ verification_outcome_approved_typ

let vo_as_commit_failed =
  Schema.add_type verification_outcome_typ verification_outcome_commit_failed_typ

let vo_as_execution_pending =
  Schema.add_type verification_outcome_typ
    verification_outcome_execution_pending_typ

let vo_as_execution_repair_required =
  Schema.add_type verification_outcome_typ
    verification_outcome_execution_repair_required_typ

let vo_as_infrastructure_unavailable =
  Schema.add_type verification_outcome_typ
    verification_outcome_infrastructure_unavailable_typ

let vo_as_not_reviewed =
  Schema.add_type verification_outcome_typ verification_outcome_not_reviewed_typ

let vo_as_raised =
  Schema.add_type verification_outcome_typ verification_outcome_raised_typ

let vo_as_rejected =
  Schema.add_type verification_outcome_typ verification_outcome_rejected_typ

let vo_as_review_cancelled =
  Schema.add_type verification_outcome_typ
    verification_outcome_review_cancelled_typ

let vo_as_superseded =
  Schema.add_type verification_outcome_typ verification_outcome_superseded_typ

let wrap_verification_outcome = function
  | Verification_run_registry.Approved { reason } -> Ok (vo_as_approved reason)
  | Verification_run_registry.Rejected { reason } -> Ok (vo_as_rejected reason)
  | Verification_run_registry.Infrastructure_unavailable { stage; detail } ->
      Ok
        (vo_as_infrastructure_unavailable
           (verification_infrastructure_stage_of stage, detail))
  | Verification_run_registry.Not_reviewed { gate; detail } -> (
      match Graphql_harness_health.harness_evaluation_gate_of_stored_string gate with
      | Error detail -> Error (Gql_field_error.Failed detail)
      | Ok gate -> Ok (vo_as_not_reviewed (gate, detail)))
  | Verification_run_registry.Commit_failed { detail } ->
      Ok (vo_as_commit_failed detail)
  | Verification_run_registry.Execution_pending { detail } ->
      Ok (vo_as_execution_pending detail)
  | Verification_run_registry.Execution_repair_required { detail } ->
      Ok (vo_as_execution_repair_required detail)
  | Verification_run_registry.Raised { detail } -> Ok (vo_as_raised detail)
  | Verification_run_registry.Review_cancelled { detail } ->
      Ok (vo_as_review_cancelled detail)
  | Verification_run_registry.Superseded_by { authority } ->
      Ok (vo_as_superseded authority)

let verification_run_running_typ =
  Schema.obj "VerificationRunRunning"
    ~fields:
      [ Schema.field "running"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let verification_run_completed_typ =
  Schema.obj "VerificationRunCompleted"
    ~fields:
      [ Schema.io_field "outcome"
          ~typ:(Schema.non_null verification_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            wrap_verification_outcome c.vr_outcome)
      ; Schema.field "evaluatorRuntime"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            c.vr_evaluator_runtime)
      ; Schema.field "elapsedSeconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) ->
            c.vr_elapsed_seconds)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_tool_observation_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : verification_run_completed_view) -> c.vr_tools)
      ]

let verification_run_state_typ :
    (Graphql_request_context.ctx, [ `VerificationRunState ]) Schema.abstract_typ =
  Schema.union "VerificationRunState"

let vr_state_as_completed =
  Schema.add_type verification_run_state_typ verification_run_completed_typ

let vr_state_as_running =
  Schema.add_type verification_run_state_typ verification_run_running_typ

type goal_verification_run_completed_view = {
  gvr_outcome : Goal_verification_run_registry.outcome;
  gvr_evaluated_verdict : Goal_verification_run_registry.evaluated_verdict option;
  gvr_evaluator_runtime : string option;
  gvr_elapsed_seconds : float;
  gvr_tools : verification_tool_call list;
}

let goal_verification_review_kind_typ =
  Schema.enum "GoalVerificationReviewKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_verification_review_kind_name v) ~value:v)
         all_of_goal_verification_review_kind)

let goal_evaluated_verdict_decision_typ =
  Schema.enum "GoalEvaluatedVerdictDecision"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_evaluated_verdict_decision_name v) ~value:v)
         all_of_goal_evaluated_verdict_decision)

let goal_evaluated_verdict_typ =
  Schema.obj "GoalEvaluatedVerdict"
    ~fields:
      [ Schema.field "decision"
          ~typ:(Schema.non_null goal_evaluated_verdict_decision_typ)
          ~args:Arg.[]
          ~resolve:(fun _
              (v : Goal_verification_run_registry.evaluated_verdict) ->
            match v with
            | Goal_verification_run_registry.Approved _ -> Gevd_approved
            | Goal_verification_run_registry.Rejected _ -> Gevd_rejected)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _
              (v : Goal_verification_run_registry.evaluated_verdict) ->
            match v with
            | Goal_verification_run_registry.Approved { reason }
            | Goal_verification_run_registry.Rejected { reason } ->
                reason)
      ]

let goal_verification_outcome_reviewed_typ =
  Schema.obj "GoalVerificationOutcomeReviewed"
    ~fields:
      [ Schema.field "reviewed"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_outcome_committed_typ =
  Schema.obj "GoalVerificationOutcomeCommitted"
    ~fields:
      [ Schema.field "committed"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_outcome_superseded_typ =
  string_field_obj "GoalVerificationOutcomeSuperseded" "detail"

let goal_verification_outcome_deferred_typ =
  string_field_obj "GoalVerificationOutcomeDeferred" "detail"

let goal_verification_outcome_raised_typ =
  string_field_obj "GoalVerificationOutcomeRaised" "detail"

let goal_verification_outcome_review_cancelled_typ =
  string_field_obj "GoalVerificationOutcomeReviewCancelled" "detail"

let goal_verification_outcome_typ :
    (Graphql_request_context.ctx, [ `GoalVerificationOutcome ]) Schema.abstract_typ =
  Schema.union "GoalVerificationOutcome"

let gvo_as_committed =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_committed_typ

let gvo_as_deferred =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_deferred_typ

let gvo_as_raised =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_raised_typ

let gvo_as_review_cancelled =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_review_cancelled_typ

let gvo_as_reviewed =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_reviewed_typ

let gvo_as_superseded =
  Schema.add_type goal_verification_outcome_typ
    goal_verification_outcome_superseded_typ

let wrap_goal_verification_outcome = function
  | Goal_verification_run_registry.Reviewed -> gvo_as_reviewed ()
  | Goal_verification_run_registry.Committed -> gvo_as_committed ()
  | Goal_verification_run_registry.Superseded { detail } ->
      gvo_as_superseded detail
  | Goal_verification_run_registry.Deferred { detail } -> gvo_as_deferred detail
  | Goal_verification_run_registry.Raised { detail } -> gvo_as_raised detail
  | Goal_verification_run_registry.Review_cancelled { detail } ->
      gvo_as_review_cancelled detail

let goal_verification_run_running_typ =
  Schema.obj "GoalVerificationRunRunning"
    ~fields:
      [ Schema.field "running"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_verification_run_completed_typ =
  Schema.obj "GoalVerificationRunCompleted"
    ~fields:
      [ Schema.field "outcome"
          ~typ:(Schema.non_null goal_verification_outcome_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            wrap_goal_verification_outcome c.gvr_outcome)
      ; Schema.field "evaluatedVerdict"
          ~typ:goal_evaluated_verdict_typ
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_evaluated_verdict)
      ; Schema.field "evaluatorRuntime"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_evaluator_runtime)
      ; Schema.field "elapsedSeconds"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_elapsed_seconds)
      ; Schema.field "tools"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null verification_tool_observation_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : goal_verification_run_completed_view) ->
            c.gvr_tools)
      ]

let goal_verification_run_state_typ :
    (Graphql_request_context.ctx, [ `GoalVerificationRunState ]) Schema.abstract_typ =
  Schema.union "GoalVerificationRunState"

let gvr_state_as_completed =
  Schema.add_type goal_verification_run_state_typ
    goal_verification_run_completed_typ

let gvr_state_as_running =
  Schema.add_type goal_verification_run_state_typ
    goal_verification_run_running_typ

let goal_verification_review_run_key_codec =
  Graphql_connections.make_timed_id_key_codec ~prefix:"GoalVerificationReviewRun"

let goal_verification_review_run_key (run : Goal_verification_run_registry.run)
    =
  (run.started_at, run.run_id)

(* One Goal's review runs in connection order. A skipped scan names no Goal,
   so it belongs to none. *)
let goal_review_runs (live : Graphql_request_context.live_ctx) ~goal_id =
  (Graphql_request_context.load_goal_verification_runs_memoized live).Graphql_request_context.mgvr_rows
  |> List.filter_map (function
       | Goal_verification_run_registry.Review run
         when String.equal run.goal_id goal_id ->
           Some run
       | Goal_verification_run_registry.Review _
       | Goal_verification_run_registry.Scan_skipped _ ->
           None)
  |> Graphql_connections.in_cursor_order ~codec:goal_verification_review_run_key_codec
       ~key_of:goal_verification_review_run_key

let goal_verification_review_run_total_count_doc =
  Printf.sprintf
    "Count of this Goal's review runs that the verification-run registry still \
     holds. Across every Goal the registry keeps the %d completed review runs \
     with the newest startedAt and the runs still running in this server \
     process. Older completed runs leave this count as newer ones complete. \
     A restart drops the running ones until the verifier publishes them \
     again."
    Goal_verification_run_registry.max_completed_retained
