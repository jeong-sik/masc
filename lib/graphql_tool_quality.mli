(** [Query.toolQuality]: the success rate of the Keeper tool calls in the
    ledger and their failure categories, over the last [n] calls or the last
    [windowHours] hours. A window wins when both are given. *)

val tool_quality_typ :
  (Graphql_request_context.ctx, Dashboard_http_tool_quality.Summary.t option) Gql_field_error.Schema.typ

val read_tool_quality :
  Dashboard_http_tool_quality.sampling ->
  (Dashboard_http_tool_quality.Summary.t, Gql_field_error.t) result
