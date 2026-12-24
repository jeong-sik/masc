(** Tool call quality: success rates and failure categories, and the cached read. *)

val tool_quality_typ :
  (Graphql_request_context.ctx, Dashboard_http_tool_quality.Summary.t option) Gql_field_error.Schema.typ

val read_tool_quality :
  Dashboard_http_tool_quality.sampling ->
  (Dashboard_http_tool_quality.Summary.t, Gql_field_error.t) result
