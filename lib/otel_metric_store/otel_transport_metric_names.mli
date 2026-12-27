(** Transport, HTTP, dashboard, and cache metric-name
    constants.

    Included by {!Otel_metric_store} so existing callers keep using
    [Otel_metric_store.metric_*] bindings unchanged. *)

val metric_sse_sessions : string

val metric_sse_broadcast_duration : string
val metric_sse_broadcast_duration_count : string
val metric_sse_broadcast_events : string
val metric_sse_broadcast_failures : string
val metric_sse_broadcast_skipped_no_observer : string
(** Broadcasts short-circuited because nothing could observe them: bufferless,
    no external subscriber, and no session of the target kind. *)

val metric_sse_external_subscriber_callback_failures : string
val metric_sse_external_fanout_duration_seconds : string
val metric_agent_core_sse_relay_drop_marker_failures : string
val metric_sse_queue_depth_avg : string
val metric_sse_queue_depth_max : string
val metric_sse_external_subscribers : string
val metric_sse_client_evictions : string
val metric_workspace_broadcast_duration : string
val metric_file_lock_retries : string
val metric_file_lock_acquire_seconds : string

(** Seconds from the adapter handling Run_started to its first acknowledged
    text preview. One sample at most per run, labelled only by connector. *)
val metric_connector_first_text_preview : string

(** Discord gateway events emitted from the in-process WSS client.
    Labels: [event], [route]. *)
val metric_discord_gateway_events : string

(** Discord gateway close effects interpreted by the WSS client.
    Labels: [code]. *)
val metric_discord_gateway_closes : string

(** Discord gateway reconnect backoffs scheduled by the state machine. *)
val metric_discord_gateway_reconnect_scheduled : string

(** Discord gateway heartbeat ACK liveness failures detected by the WSS I/O
    loop before forcing a reconnect. *)
val metric_discord_gateway_ack_timeouts : string

(** Discord gateway reconnect attempt outcomes.
    Labels: [method] = [resume | fresh_identify],
    [outcome] = [succeeded | failed]. *)
val metric_discord_gateway_reconnect_outcomes : string

(** Triggered Discord inbound messages after keeper binding lookup.
    Labels: [outcome] =
    [dropped_unbound | dispatch_unavailable | gate_error | empty_reply |
     reply_sent | reply_send_error | receipt_reacted |
     receipt_reaction_error]. *)
val metric_discord_inbound_dispatch : string

(** Ambient Discord messages that did not trigger a turn, and reactions.
    Labels: [outcome] =
    [recorded | binding_store_error | dropped_unbound | dropped_empty |
     dropped_too_long | ignored_by_binding | recorded_passive | record_failed |
     recorded_reaction]. *)
val metric_discord_ambient_record : string

(** Discord REST replies attempted by the gateway reply path.
    Labels: [outcome] = [sent | send_error | empty]. *)
val metric_discord_outbound_replies : string

(** Slack Socket Mode gateway events surfaced by the in-process gateway.
    Labels: [event], [route]. *)
val metric_slack_gateway_events : string

(** Triggered Slack inbound messages after keeper binding lookup, and the
    reactions that show their turn's state.
    Labels: [outcome] =
    [dropped_unbound | dispatch_unavailable | gate_error | receipt_reacted |
     receipt_reaction_error | turn_state_reacted | turn_state_reaction_error]. *)
val metric_slack_inbound_dispatch : string

(** Record-only ambient Slack messages (parity with Discord).
    Labels: [outcome] =
    [recorded | binding_store_error | dropped_unbound | dropped_empty |
     dropped_too_long]. *)
val metric_slack_ambient_record : string

(** Feedback button clicks under Keeper answers. Each click counts, so one
    person pressing twice counts twice.
    Labels: [keeper] = the Keeper that answered, [rating] = [good | bad]. *)
val metric_slack_feedback : string

(** Primary HTTP listener accepted TCP connections. Labels: [mode]. *)
val metric_http_accepts : string

(** Primary HTTP listener accept-loop errors. Labels: [mode]. *)
val metric_http_accept_errors : string

(** HTTP 429 responses accepted by the server transport writer.
    Labels: [protocol] and [scope].  This does not claim peer delivery. *)
val metric_http_rate_limit_responses : string

(** Primary HTTP listener active accepted connections. *)
val metric_http_active_connections : string
