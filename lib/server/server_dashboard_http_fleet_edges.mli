(** GET /api/v1/keepers/fleet-edges. Requires [Server_route.Read_auth].
    Only named, readable endpoints of returned edges appear in [nodes].
    [window_s] defaults to one hour and is clamped to 300..86400 seconds.
    [max_edges] defaults to 200 and is clamped to 1..200.

    Up to 128 readable stores contribute independently bounded pages of
    256 origin turns, 256 additional sender turns and 256 visible links
    per Keeper. A sender is identified by its own turn record, regardless
    of what woke it. Unknown or ambiguous authors contribute no inferred link.
    [truncated] covers these limits, 4096 distinct visible deliveries and
    the final edge limit. [degraded_sources] reports read failures, damaged
    records or ambiguous authors without returning record or Keeper details.
    A damaged row in the shared passage store is reported only when its
    timestamp and both endpoints can be established within the caller's view. *)
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
