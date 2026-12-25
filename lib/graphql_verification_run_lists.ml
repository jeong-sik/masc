module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Verification runs & Goal verification runs                                *)
(* ------------------------------------------------------------------------- *)

type goal_verification_scan_skipped_view = {
  gvs_run_id : string;
  gvs_started_at : float;
  gvs_unavailable : Goal_store.unavailable;
}

type goal_verification_runs_snapshot = {
  gvr_generated_at : string;
  gvr_rows : Goal_verification_run_registry.row list;
}

let verification_runs_snapshot_typ =
  Schema.obj "VerificationRunsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_verification_runs.verification_runs_snapshot) -> s.Graphql_verification_runs.vr_generated_at)
      ; Schema.field "runs"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Graphql_entity_graph.verification_run_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Graphql_verification_runs.verification_runs_snapshot) -> s.Graphql_verification_runs.vr_runs)
      ]

let verification_runs_unavailable_typ =
  Schema.obj "VerificationRunsUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let verification_runs_result_typ :
    (Graphql_request_context.ctx, [ `VerificationRunsResult ]) Schema.abstract_typ =
  Schema.union "VerificationRunsResult"

let verification_runs_as_snapshot =
  Schema.add_type verification_runs_result_typ verification_runs_snapshot_typ

let verification_runs_as_unavailable =
  Schema.add_type verification_runs_result_typ verification_runs_unavailable_typ

let goal_verification_scan_skipped_typ =
  Schema.obj "GoalVerificationScanSkipped"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_run_id)
      ; Schema.field "startedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_started_at)
      ; Schema.field "unavailable"
          ~typ:(Schema.non_null Graphql_planning.goal_store_unavailable_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_scan_skipped_view) ->
            s.gvs_unavailable)
      ]

let goal_verification_row_typ :
    (Graphql_request_context.ctx, [ `GoalVerificationRow ]) Schema.abstract_typ =
  Schema.union "GoalVerificationRow"

let gvr_row_as_review_run =
  Schema.add_type goal_verification_row_typ Graphql_entity_graph.goal_verification_review_run_typ

let gvr_row_as_scan_skipped =
  Schema.add_type goal_verification_row_typ goal_verification_scan_skipped_typ

let wrap_goal_verification_row = function
  | Goal_verification_run_registry.Review run -> gvr_row_as_review_run run
  | Goal_verification_run_registry.Scan_skipped
      { run_id; started_at; unavailable } ->
      gvr_row_as_scan_skipped
        {
          gvs_run_id = run_id;
          gvs_started_at = started_at;
          gvs_unavailable = unavailable;
        }

let goal_verification_runs_snapshot_typ =
  Schema.obj "GoalVerificationRunsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_runs_snapshot) ->
            s.gvr_generated_at)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null goal_verification_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : goal_verification_runs_snapshot) ->
            List.map wrap_goal_verification_row s.gvr_rows)
      ]
