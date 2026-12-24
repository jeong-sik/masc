module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Graphql_goal_activity

(* ------------------------------------------------------------------------- *)
(* Payload-free enum projections                                             *)
(*                                                                           *)
(* graphql 0.14.0 compares enum values with physical equality (==), so every *)
(* type given to Schema.enum MUST contain only 0-argument constructors.      *)
(* ------------------------------------------------------------------------- *)

type unavailable_reason_kind =
  | Ur_missing_after_init
  | Ur_unreadable
  | Ur_nonregular
  | Ur_not_json
  | Ur_schema_rejected
[@@deriving enumerate]

let unavailable_reason_kind_of = function
  | Goal_store.Missing_after_init -> Ur_missing_after_init
  | Goal_store.Unreadable _ -> Ur_unreadable
  | Goal_store.Nonregular _ -> Ur_nonregular
  | Goal_store.Not_json _ -> Ur_not_json
  | Goal_store.Schema_rejected _ -> Ur_schema_rejected

let unavailable_reason_kind_name = function
  | Ur_missing_after_init -> "MISSING_AFTER_INIT"
  | Ur_unreadable -> "UNREADABLE"
  | Ur_nonregular -> "NONREGULAR"
  | Ur_not_json -> "NOT_JSON"
  | Ur_schema_rejected -> "SCHEMA_REJECTED"

type mirror_status_kind =
  | Ms_absent
  | Ms_unreadable
  | Ms_nonregular
  | Ms_decodes
  | Ms_rejected
[@@deriving enumerate]

let mirror_status_kind_of = function
  | Goal_store.Mirror_absent -> Ms_absent
  | Goal_store.Mirror_unreadable _ -> Ms_unreadable
  | Goal_store.Mirror_nonregular _ -> Ms_nonregular
  | Goal_store.Mirror_decodes _ -> Ms_decodes
  | Goal_store.Mirror_rejected _ -> Ms_rejected

let mirror_status_kind_name = function
  | Ms_absent -> "MIRROR_ABSENT"
  | Ms_unreadable -> "MIRROR_UNREADABLE"
  | Ms_nonregular -> "MIRROR_NONREGULAR"
  | Ms_decodes -> "MIRROR_DECODES"
  | Ms_rejected -> "MIRROR_REJECTED"

type reset_step_kind =
  | Rs_repair_field
  | Rs_reset_goal_store
  | Rs_restore_permission
  | Rs_inspect_path
[@@deriving enumerate]

let reset_step_kind_of = function
  | Goal_store.Repair_field _ -> Rs_repair_field
  | Goal_store.Reset_goal_store -> Rs_reset_goal_store
  | Goal_store.Restore_permission -> Rs_restore_permission
  | Goal_store.Inspect_path -> Rs_inspect_path

let reset_step_kind_name = function
  | Rs_repair_field -> "REPAIR_FIELD"
  | Rs_reset_goal_store -> "RESET_GOAL_STORE"
  | Rs_restore_permission -> "RESTORE_PERMISSION"
  | Rs_inspect_path -> "INSPECT_PATH"


type authority_kind =
  | Ak_system_llm_agent
  | Ak_human_operator
[@@deriving enumerate]

let authority_kind_name = function
  | Ak_system_llm_agent -> "SYSTEM_LLM_AGENT"
  | Ak_human_operator -> "HUMAN_OPERATOR"

let authority_kind_of_stored_string = function
  | "system_llm_agent" -> Ok Ak_system_llm_agent
  | "human_operator" -> Ok Ak_human_operator
  | other ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "unknown stored authority_kind: %s" other))

let goal_phase_kind_name = function
  | Goal_phase.Kind.Executing -> "EXECUTING"
  | Goal_phase.Kind.Verifying -> "VERIFYING"
  | Goal_phase.Kind.Awaiting_confirmation -> "AWAITING_CONFIRMATION"
  | Goal_phase.Kind.Completed -> "COMPLETED"
  | Goal_phase.Kind.Dropped -> "DROPPED"
  | Goal_phase.Kind.Paused -> "PAUSED"
  | Goal_phase.Kind.Blocked -> "BLOCKED"

type graphql_resumable_phase =
  | Grp_executing
  | Grp_verifying
  | Grp_awaiting_confirmation
[@@deriving enumerate]

let graphql_resumable_phase_of = function
  | Goal_phase.Resume_executing -> Grp_executing
  | Goal_phase.Resume_verifying -> Grp_verifying
  | Goal_phase.Resume_awaiting_confirmation -> Grp_awaiting_confirmation

let graphql_resumable_phase_name = function
  | Grp_executing -> "EXECUTING"
  | Grp_verifying -> "VERIFYING"
  | Grp_awaiting_confirmation -> "AWAITING_CONFIRMATION"

type graphql_measure_direction =
  | Gmd_at_least
  | Gmd_at_most
[@@deriving enumerate]

let graphql_measure_direction_of = function
  | Goal_measure.At_least -> Gmd_at_least
  | Goal_measure.At_most -> Gmd_at_most

let graphql_measure_direction_name = function
  | Gmd_at_least -> "AT_LEAST"
  | Gmd_at_most -> "AT_MOST"

type goal_measurement_unavailable_reason =
  | Gmur_source_unavailable
  | Gmur_evidence_unresolvable
[@@deriving enumerate]

let goal_measurement_unavailable_reason_name = function
  | Gmur_source_unavailable -> "SOURCE_UNAVAILABLE"
  | Gmur_evidence_unresolvable -> "EVIDENCE_UNRESOLVABLE"

type goal_measurement_unavailable_view = {
  reason : goal_measurement_unavailable_reason;
  detail : string;
}

let goal_phase_kind_typ =
  Schema.enum "GoalPhaseKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (goal_phase_kind_name v) ~value:v)
         Goal_phase.Kind.all)

let goal_resumable_phase_typ =
  Schema.enum "GoalResumablePhase"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_resumable_phase_name v) ~value:v)
         all_of_graphql_resumable_phase)

let goal_phase_typ =
  Schema.obj "GoalPhase"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null goal_phase_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Goal_phase.t) -> Goal_phase.kind p)
      ; Schema.field "resumePhase"
          ~typ:goal_resumable_phase_typ
          ~args:Arg.[]
          ~resolve:(fun _ (p : Goal_phase.t) ->
            match p with
            | Goal_phase.Paused r | Goal_phase.Blocked r ->
                Some (graphql_resumable_phase_of r)
            | Goal_phase.Executing | Goal_phase.Verifying
            | Goal_phase.Awaiting_confirmation | Goal_phase.Completed
            | Goal_phase.Dropped ->
                None)
      ]

let goal_measure_direction_typ =
  Schema.enum "GoalMeasureDirection"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (graphql_measure_direction_name v) ~value:v)
         all_of_graphql_measure_direction)

let goal_count_measure_typ =
  Schema.obj "GoalCountMeasure"
    ~fields:
      [ Schema.field "noun"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (noun, _total) -> noun)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_noun, total) -> total)
      ]

let goal_quantity_measure_typ =
  Schema.obj "GoalQuantityMeasure"
    ~fields:
      [ Schema.field "unit"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (unit_, _dir, _target) -> unit_)
      ; Schema.field "direction"
          ~typ:(Schema.non_null goal_measure_direction_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_unit, dir, _target) ->
            graphql_measure_direction_of dir)
      ; Schema.field "target"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (_unit, _dir, target) -> target)
      ]

let goal_done_when_measure_typ =
  Schema.obj "GoalDoneWhenMeasure"
    ~fields:
      [ Schema.field "condition"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ condition -> condition)
      ]

let goal_measure_typ : (Graphql_request_context.ctx, [ `GoalMeasure ]) Schema.abstract_typ =
  Schema.union "GoalMeasure"

let measure_as_count = Schema.add_type goal_measure_typ goal_count_measure_typ

let measure_as_quantity =
  Schema.add_type goal_measure_typ goal_quantity_measure_typ

let measure_as_done_when =
  Schema.add_type goal_measure_typ goal_done_when_measure_typ

let wrap_goal_measure (m : Goal_measure.t) =
  match m with
  | Goal_measure.Count { noun; total } ->
      measure_as_count ((noun :> string), (total :> int))
  | Goal_measure.Quantity { unit; direction; target } ->
      measure_as_quantity ((unit :> string), direction, (target :> float))
  | Goal_measure.Done_when { condition } ->
      measure_as_done_when (condition :> string)

let goal_criterion_typ =
  Schema.obj "GoalCriterion"
    ~fields:
      [ Schema.field "revision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { revision; _ }) -> revision)
      ; Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { title; _ }) -> title)
      ; Schema.field "measure"
          ~typ:(Schema.non_null goal_measure_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { measure; _ }) ->
            wrap_goal_measure measure)
      ; Schema.field "procedure"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (Goal_store.Criterion { procedure; _ }) -> procedure)
      ]

let goal_criterion_review_typ :
    (Graphql_request_context.ctx, [ `GoalCriterionReview ]) Schema.abstract_typ =
  Schema.union "GoalCriterionReview"


let goal_criterion_review_unavailable_typ =
  Schema.obj "GoalCriterionReviewUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> Some detail)
      ]

let goal_criterion_review_unavailable_as_review =
  Schema.add_type goal_criterion_review_typ
    goal_criterion_review_unavailable_typ


let goal_criterion_review_unchecked_typ =
  Schema.obj "GoalCriterionReviewUnchecked"
    ~fields:
      [ Schema.field "unchecked"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_criterion_review_unchecked_as_review =
  Schema.add_type goal_criterion_review_typ
    goal_criterion_review_unchecked_typ


let goal_criterion_review_deferred_typ =
  Schema.obj "GoalCriterionReviewDeferred"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.text)

      ]

let goal_criterion_review_deferred_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_deferred_typ


let goal_criterion_review_dispatching_typ =
  Schema.obj "GoalCriterionReviewDispatching"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "dispatching"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : Graphql_goal_ledgers.criterion_review_payload) -> true)

      ]

let goal_criterion_review_dispatching_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_dispatching_typ


let goal_criterion_review_executionunknown_typ =
  Schema.obj "GoalCriterionReviewExecutionUnknown"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.text)

      ]

let goal_criterion_review_executionunknown_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_executionunknown_typ


let goal_criterion_review_judgmentpending_typ =
  Schema.obj "GoalCriterionReviewJudgmentPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "judgmentPending"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : Graphql_goal_ledgers.criterion_review_payload) -> true)

      ]

let goal_criterion_review_judgmentpending_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_judgmentpending_typ


let goal_criterion_review_needsrevision_typ =
  Schema.obj "GoalCriterionReviewNeedsRevision"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            match r.Graphql_goal_ledgers.text with
            | Some text -> text
            | None -> failwith "criterion review text missing for GoalCriterionReviewNeedsRevision")

      ]

let goal_criterion_review_needsrevision_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_needsrevision_typ


let goal_criterion_review_pending_typ =
  Schema.obj "GoalCriterionReviewPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.text)

      ]

let goal_criterion_review_pending_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_pending_typ


let goal_criterion_review_superseded_typ =
  Schema.obj "GoalCriterionReviewSuperseded"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "superseded"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (_r : Graphql_goal_ledgers.criterion_review_payload) -> true)

      ]

let goal_criterion_review_superseded_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_superseded_typ


let goal_criterion_review_viable_typ =
  Schema.obj "GoalCriterionReviewViable"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) -> r.Graphql_goal_ledgers.request_id)
      ; Schema.field "criterionRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            r.Graphql_goal_ledgers.criterion_revision)

      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Graphql_goal_ledgers.criterion_review_payload) ->
            match r.Graphql_goal_ledgers.text with
            | Some text -> text
            | None -> failwith "criterion review text missing for GoalCriterionReviewViable")

      ]

let goal_criterion_review_viable_as_review =
  Schema.add_type goal_criterion_review_typ goal_criterion_review_viable_typ


let criterion_review_as_goal_criterion_review = function
  | Graphql_goal_ledgers.Criterion_review_unavailable detail ->
      goal_criterion_review_unavailable_as_review detail
  | Graphql_goal_ledgers.Criterion_review_unchecked ->
      goal_criterion_review_unchecked_as_review ()
  | Graphql_goal_ledgers.Criterion_review_pending r ->
      goal_criterion_review_pending_as_review r
  | Graphql_goal_ledgers.Criterion_review_dispatching r ->
      goal_criterion_review_dispatching_as_review r
  | Graphql_goal_ledgers.Criterion_review_execution_unknown r ->
      goal_criterion_review_executionunknown_as_review r
  | Graphql_goal_ledgers.Criterion_review_judgment_pending r ->
      goal_criterion_review_judgmentpending_as_review r
  | Graphql_goal_ledgers.Criterion_review_deferred r ->
      goal_criterion_review_deferred_as_review r
  | Graphql_goal_ledgers.Criterion_review_superseded r ->
      goal_criterion_review_superseded_as_review r
  | Graphql_goal_ledgers.Criterion_review_viable r -> goal_criterion_review_viable_as_review r
  | Graphql_goal_ledgers.Criterion_review_needs_revision r ->
      goal_criterion_review_needsrevision_as_review r

let completion_authority_kind_typ =
  Schema.enum "CompletionAuthorityKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (authority_kind_name v) ~value:v)
         all_of_authority_kind)

let goal_confirmation_timing_typ :
    (Graphql_request_context.ctx, [ `GoalConfirmationTiming ]) Schema.abstract_typ =
  Schema.union "GoalConfirmationTiming"

let goal_confirmation_awaiting_timing_typ =
  Schema.obj "GoalConfirmationAwaitingTiming"
    ~fields:
      [ Schema.field "creationToProofSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : Graphql_goal_ledgers.awaiting_timing_view) ->
            t.Graphql_goal_ledgers.creation_to_proof_seconds)
      ; Schema.field "provenAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (t : Graphql_goal_ledgers.awaiting_timing_view) -> t.Graphql_goal_ledgers.proven_at)
      ]

let goal_confirmation_awaiting_timing_as_timing =
  Schema.add_type goal_confirmation_timing_typ
    goal_confirmation_awaiting_timing_typ

let goal_confirmation_completed_timing_typ =
  Schema.obj "GoalConfirmationCompletedTiming"
    ~fields:
      [ Schema.field "creationToProofSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : Graphql_goal_ledgers.confirmed_timing_view) ->
            t.Graphql_goal_ledgers.creation_to_proof_seconds)
      ; Schema.field "proofToConfirmationSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (t : Graphql_goal_ledgers.confirmed_timing_view) ->
            t.Graphql_goal_ledgers.proof_to_confirmation_seconds)
      ]

let goal_confirmation_completed_timing_as_timing =
  Schema.add_type goal_confirmation_timing_typ
    goal_confirmation_completed_timing_typ

let timing_as_goal_confirmation_timing = function
  | Graphql_goal_ledgers.Timing_awaiting_operator t ->
      goal_confirmation_awaiting_timing_as_timing t
  | Graphql_goal_ledgers.Timing_confirmed t -> goal_confirmation_completed_timing_as_timing t

let goal_completion_idle_typ =
  Schema.obj "GoalCompletionIdle"
    ~fields:
      [ Schema.field "idle"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let goal_proof_pending_typ =
  Schema.obj "GoalProofPending"
    ~fields:
      [ Schema.field "requestId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_pending_view) -> p.Graphql_goal_ledgers.request_id)
      ; Schema.field "requestedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_pending_view) -> p.Graphql_goal_ledgers.requested_at)
      ; Schema.field "criterion"
          ~typ:(Schema.non_null goal_criterion_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_pending_view) -> p.Graphql_goal_ledgers.criterion)
      ]

let goal_historical_completion_typ :
    (Graphql_request_context.ctx, [ `GoalHistoricalCompletion ]) Schema.abstract_typ =
  Schema.union "GoalHistoricalCompletion"

let hist_as_pending =
  Schema.add_type goal_historical_completion_typ goal_proof_pending_typ

let goal_completion_state_typ :
    (Graphql_request_context.ctx, [ `GoalCompletionState ]) Schema.abstract_typ =
  Schema.union "GoalCompletionState"

let comp_as_idle =
  Schema.add_type goal_completion_state_typ goal_completion_idle_typ

let comp_as_pending =
  Schema.add_type goal_completion_state_typ goal_proof_pending_typ

let goal_verification_ledger_error_typ =
  Schema.obj "GoalVerificationLedgerError"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let goal_verification_result_typ :
    (Graphql_request_context.ctx, [ `GoalVerificationResult ]) Schema.abstract_typ =
  Schema.union "GoalVerificationResult"

let goal_linked_task_summary_typ =
  Schema.obj "GoalLinkedTaskSummary"
    ~fields:
      [ Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.total)
      ; Schema.field "done"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.done_count)
      ; Schema.field "open"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.open_count)
      ; Schema.field "terminal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.terminal)
      ; Schema.field "awaitingVerification"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) ->
            s.Graphql_goal_ledgers.awaiting_verification)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.cancelled)
      ; Schema.field "unassigned"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_goal_ledgers.goal_linked_task_summary_view) -> s.Graphql_goal_ledgers.unassigned)
      ]

let goal_activity_source_typ =
  Schema.enum "GoalActivitySource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (goal_activity_source_name v) ~value:v)
         all_of_goal_activity_source)

let goal_activity_observed_typ =
  Schema.obj "GoalActivityObserved"
    ~fields:
      [ Schema.field "source"
          ~typ:(Schema.non_null goal_activity_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) -> a.source)
      ; Schema.field "lastActivityAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.last_activity_at)
      ; Schema.field "stagnationSeconds"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.stagnation_seconds)
      ; Schema.field "latestKeeperRef"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.latest_keeper_ref)
      ; Schema.field "latestTurnRef"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (a : goal_activity_observed_view) ->
            a.latest_turn_ref)
      ]

let goal_activity_unavailable_typ =
  Schema.obj "GoalActivityUnavailable"
    ~fields:
      [ Schema.field "unavailable"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ _detail -> true)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let goal_activity_typ : (Graphql_request_context.ctx, [ `GoalActivity ]) Schema.abstract_typ =
  Schema.union "GoalActivity"

let activity_as_observed =
  Schema.add_type goal_activity_typ goal_activity_observed_typ

let activity_as_unavailable =
  Schema.add_type goal_activity_typ goal_activity_unavailable_typ

let goal_measurement_typ : (Graphql_request_context.ctx, [ `GoalMeasurement ]) Schema.abstract_typ =
  Schema.union "GoalMeasurement"

type reported_measurement = {
  rm_measurement : Goal_measurement.t;
  rm_evidence : Graphql_evidence_references.evidence_reference_form;
}

let measurement_as_reported =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementReported"
       ~fields:
         [ Schema.field "measurementId"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) -> r.rm_measurement.id)
         ; Schema.field "criterionRevision"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.criterion_revision)
         ; Schema.field "observedValue"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.observed_value)
         ; Schema.field "evidence"
             ~typ:(Schema.non_null Graphql_evidence_references.evidence_reference_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               Graphql_evidence_references.wrap_evidence_reference r.rm_evidence)
         ; Schema.field "actor"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) -> r.rm_measurement.actor)
         ; Schema.field "recordedAt"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (r : reported_measurement) ->
               r.rm_measurement.recorded_at)
         ])

(* No measurement is recorded against the Goal's current criterion revision.
   A measurement of an earlier revision reads this way too. *)
let measurement_as_not_recorded =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementNotRecorded"
       ~fields:
         [ Schema.field "criterionRevision"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (criterion_revision : string) ->
               criterion_revision)
         ])

let goal_measurement_unavailable_reason_typ =
  Schema.enum "GoalMeasurementUnavailableReason"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (goal_measurement_unavailable_reason_name v)
             ~value:v)
         all_of_goal_measurement_unavailable_reason)

let measurement_as_unavailable =
  Schema.add_type goal_measurement_typ
    (Schema.obj "GoalMeasurementUnavailable"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null goal_measurement_unavailable_reason_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (u : goal_measurement_unavailable_view) ->
               u.reason)
         ; Schema.field "detail"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (u : goal_measurement_unavailable_view) ->
               u.detail)
         ])

(* The latest measurement under the Goal's current criterion revision. *)
let goal_measurement_of lookup (g : Goal_store.goal) =
  match Goal_measurement.latest_for_goal lookup g with
  | Error detail ->
      measurement_as_unavailable
        { reason = Gmur_source_unavailable; detail }
  | Ok None -> measurement_as_not_recorded g.criterion_revision
  | Ok (Some measurement) -> (
      match Graphql_evidence_references.classify_evidence_reference measurement.Goal_measurement.evidence with
      | Ok evidence ->
          measurement_as_reported
            { rm_measurement = measurement; rm_evidence = evidence }
      | Error detail ->
          measurement_as_unavailable
            { reason = Gmur_evidence_unresolvable; detail })

let goal_unavailable_reason_kind_typ =
  Schema.enum "GoalUnavailableReasonKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (unavailable_reason_kind_name v) ~value:v)
         all_of_unavailable_reason_kind)

let goal_mirror_status_kind_typ =
  Schema.enum "GoalMirrorStatusKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (mirror_status_kind_name v) ~value:v)
         all_of_mirror_status_kind)

let goal_reset_step_kind_typ =
  Schema.enum "GoalResetStepKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (reset_step_kind_name v) ~value:v)
         all_of_reset_step_kind)
