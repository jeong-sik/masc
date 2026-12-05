(** Auth, identity, and config metric-name constants.

    Included by {!Otel_metric_store} so existing callers keep using
    [Otel_metric_store.metric_*] bindings unchanged. *)

let metric_auth_strict_unknown_tool_denials =
  Otel_metric_store_core.declare_counter "masc_auth_strict_unknown_tool_denials_total"
;;
