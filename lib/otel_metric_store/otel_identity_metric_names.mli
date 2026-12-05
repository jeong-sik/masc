(** The auth metric name: a tool call refused because the tool catalog
    does not hold the tool. {!Otel_metric_store} includes this module. *)

val metric_auth_unknown_tool_denials : string
