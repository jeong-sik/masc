(** GET /api/v1/keepers/fleet-edges. Requires [Server_route.Read_auth].
    Only named, readable endpoints of returned edges appear in [nodes].
    [window_s] defaults to one hour and is clamped to 300..86400 seconds.
    [max_edges] defaults to 200 and is clamped to 1..200.

    For nonempty answers [x-masc-revalidate-after-ms] on 200 and 304
    gives the remaining milliseconds until the first contribution to a
    returned weight expires, including any required sender turn. This is
    independent of event-driven updates. It does not vary the validator.

    One pass per store. Up to 128 readable stores contribute up to 256
    visible links each. Tool deliveries require both the originating Keeper
    and a matching turn in that Keeper's store. A verification follow-up
    uses the named request's worker only when Task and turn also match.
    A bare turn reference never identifies a sender.
    [truncated] covers these limits, 4096 distinct verification lookups,
    4096 distinct delivery candidates and the final edge limit.
    [degraded_sources] reports read failures and damaged records without
    returning record or Keeper details.
    A damaged row in the shared passage store is reported only when its
    timestamp and both endpoints can be established within the caller's view. *)
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit
