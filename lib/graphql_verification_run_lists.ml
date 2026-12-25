module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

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
