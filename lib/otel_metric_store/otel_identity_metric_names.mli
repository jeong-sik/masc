(** Auth, identity, and config metric-name constants.

    Included by {!Otel_metric_store} so existing callers keep using
    [Otel_metric_store.metric_*] bindings unchanged. *)

val metric_auth_strict_unknown_tool_denials : string
