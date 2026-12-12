(** A pending receiver handoff as shown to an operator. The status has no
    payload. Its optional detail is recovery guidance, never receiver text.
    The original jack pair may be unavailable. Do not infer it from the
    current patch or from the Keeper a group chose. [plannedAt] is the
    engine's time reference, which can be the original observation time
    for a deferred source. It is not a receiver start timestamp.
    An Add-on hold exposes only its typed cause. No URL, action input,
    principal, grant fingerprint or receiver response is returned. *)

val make_type : unit -> ('ctx, Patchbay_engine.pending_delivery option) Graphql.Schema.typ
(** Construct once when registering the Patchbay snapshot schema. *)
