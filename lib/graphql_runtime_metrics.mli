(** How runtimes and models have answered: token and latency buckets, and the reachability probe. *)

type runtime_metrics_ready = {
  rmr_observed_at : float;
  rmr_history : Model_inference_metrics.runtime_history_ready;
}

val runtime_metrics_observation_typ :
  (Graphql_request_context.ctx, [ `RuntimeMetricsObservation ]) Gql_field_error.Schema.abstract_typ

val runtime_metrics_as_ready :
  runtime_metrics_ready ->
  (Graphql_request_context.ctx, [ `RuntimeMetricsObservation ]) Gql_field_error.Schema.abstract_value

val runtime_metrics_as_unavailable :
  Model_inference_metrics.decision_read_error ->
  (Graphql_request_context.ctx, [ `RuntimeMetricsObservation ]) Gql_field_error.Schema.abstract_value

val models_metrics_typ :
  (Graphql_request_context.ctx, Model_inference_metrics.aggregate option) Gql_field_error.Schema.typ

val runtime_probe_typ :
  (Graphql_request_context.ctx, Runtime_probe_view.envelope option) Gql_field_error.Schema.typ
