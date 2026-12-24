(** Retained lane runs: a page of rows, one run's detail, and their usage and persistence. *)

val lane_run_kind_arg_typ :
  Retained_lane_runs.run_kind option Gql_field_error.Schema.Arg.arg_typ

val lane_run_status_filter_arg_typ :
  Retained_lane_runs.status_filter option Gql_field_error.Schema.Arg.arg_typ

val lane_run_typ :
  (Graphql_request_context.ctx, Retained_lane_runs.row option) Gql_field_error.Schema.typ

type lane_run_page_view =
  { lrp_runs : Retained_lane_runs.row list
  ; lrp_total : int
  ; lrp_has_more : bool
  ; lrp_next_cursor : string option
  ; lrp_generated_at : string
  }

val lane_run_page_typ :
  (Graphql_request_context.ctx, lane_run_page_view option) Gql_field_error.Schema.typ

type lane_run_detail_found =
  { lrdf_generated_at : string
  ; lrdf_run : Retained_lane_runs.row
  ; lrdf_payload : Retained_lane_runs.payload
  }

val lane_run_detail_result_typ :
  (Graphql_request_context.ctx, [ `LaneRunDetailResult ]) Gql_field_error.Schema.abstract_typ

val lane_run_detail_as_found :
  lane_run_detail_found ->
  (Graphql_request_context.ctx, [ `LaneRunDetailResult ]) Gql_field_error.Schema.abstract_value

val lane_run_detail_as_not_found :
  string ->
  (Graphql_request_context.ctx, [ `LaneRunDetailResult ]) Gql_field_error.Schema.abstract_value

val lane_run_detail_as_ambiguous :
  string * string ->
  (Graphql_request_context.ctx, [ `LaneRunDetailResult ]) Gql_field_error.Schema.abstract_value

val load_lane_runs_memoized :
  Graphql_request_context.live_ctx -> Graphql_request_context.memoized_lane_runs

val lookup_lane_run :
  Graphql_request_context.memoized_lane_runs -> run_id:string ->
  Retained_lane_runs.lookup_result

val select_lane_runs_page :
  Graphql_request_context.live_ctx -> limit:int option -> lane_id:string option ->
  run_kind:Retained_lane_runs.run_kind option ->
  status:Retained_lane_runs.status_filter option -> cursor:string option ->
  (lane_run_page_view, Gql_field_error.t) result
