(** Pure declarative SSE subscription planner matching {!Sse_hub.Stream_spec}.

    Guarantees at most 2 persistent streams (one observer and one
    {!Stream_fleet}) plus at most 1 view-scoped stream across every workspace,
    sub-tab, dive, and overlay — zero idle polling. *)

type stream_id =
  | Stream_observer
  | Stream_host_observer
  | Stream_fleet
  | Stream_model_metrics
  | Stream_tool_metrics_series
  | Stream_logs of { since_seq : int option }
  | Stream_machine of Masc_tui_protocol.Wire_machine_stream.subscription

val max_persistent_streams : int
(** [2]. *)

val max_view_scoped_streams : int
(** [1]. *)

val max_streams : int
(** [3] ([max_persistent_streams + max_view_scoped_streams]). *)

val is_persistent : stream_id -> bool
val route_access_of_stream_id : stream_id -> Masc_tui_core.Rbac.route_access
val equal_stream_id : stream_id -> stream_id -> bool
val equal_stream_kind : stream_id -> stream_id -> bool
(** Logical stream identity ignoring incremental [Stream_logs.since_seq] drift
    so arriving log lines do not trigger reconnect storms. *)

val equal_plan : stream_id list -> stream_id list -> bool
(** Compare plans by logical stream identity ({!equal_stream_kind}). *)

val view_scoped_stream : Model.t -> stream_id option
(** Active view-scoped stream for [model], if any. Returns [None] while any
    dive is open or on views backed strictly by observer/snapshot reads. *)

val plan : Model.t -> stream_id list
(** Compute the exact bounded set of active GET SSE streams for [model].
    Returns [[]] while waiting for authentication, server startup, or active
    workspace-mismatch re-handshake. Otherwise, it selects the authorized
    observer for the current server protocol, Fleet, and at most 1 view-scoped stream. *)
