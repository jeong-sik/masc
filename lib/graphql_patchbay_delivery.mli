(** A pending receiver handoff as shown to an operator. The status has no
    payload. Its optional detail is recovery guidance, never receiver text. *)

val make_type : unit -> ('ctx, Patchbay_engine.pending_delivery option) Graphql.Schema.typ
(** Construct once when registering the Patchbay snapshot schema. *)
