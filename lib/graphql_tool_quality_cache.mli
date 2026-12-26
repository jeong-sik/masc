(** The tool quality summaries [Query.toolQuality] answers from. One is kept
    for 30 seconds, by its sampling, for every request of the process. A
    failed read is not kept. *)

val read :
  Dashboard_http_tool_quality.sampling ->
  (Dashboard_http_tool_quality.Summary.t, Gql_field_error.t) result
