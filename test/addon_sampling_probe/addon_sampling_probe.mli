(** A test-only worker: one host model call, one row.

    The binding names [prompt], [instructions], [max_tokens] and an
    optional [temperature]. The worker sends the first source's
    observations to the host model once and writes one
    [probe/computation] row with the answer's [text], its [model] and the
    host's [model_evidence]. A source with no observation yet is a wait:
    no call, no row. *)

val server : unit -> Mcp_protocol_eio.Server.t
