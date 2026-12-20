(** The prefix MCP puts on every masc tool name on the wire.

    Only transport adapters add or strip it. The dispatch entry point
    determines telemetry ownership independently of the name. *)

val has : string -> bool

val add : string -> string
(** [add name] is the wire spelling of [name]. *)

val strip : string -> string
(** [strip name] removes the prefix when something follows it, and returns
    [name] unchanged otherwise -- including for the bare prefix, which is not a
    tool name and whose stripped form would be the empty string. *)
