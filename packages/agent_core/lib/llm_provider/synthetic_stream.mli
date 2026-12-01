(** Emit the stream frames corresponding to a complete provider response,
    including unreadable tools and the wire positions of inline replay. *)
val emit : Types.api_response -> (Types.sse_event -> unit) -> unit
