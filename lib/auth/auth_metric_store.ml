let metric_auth_strict_unknown_tool_denials = "masc_auth_strict_unknown_tool_denials_total"

let inc_counter name ?labels ?delta () = Otel_metric_store_core.inc_counter name ?labels ?delta ()
