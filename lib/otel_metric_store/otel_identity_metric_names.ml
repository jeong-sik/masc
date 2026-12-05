(** The auth metric name: a tool call refused because the tool catalog
    does not hold the tool. {!Otel_metric_store} includes this module. *)

let metric_auth_unknown_tool_denials =
  Otel_metric_store_core.declare_counter "masc_auth_unknown_tool_denials_total"
;;
