(** A supported set of MCP forms for one round. No request state, remote
    request ids or unrecognized metadata are part of the dashboard view.
    A malformed field prevents presenting the entire round. *)

type t
val prepare :
  redact:(string -> string) -> Mcp_client_input.prompt -> (t, unit) result
val view : t -> Yojson.Safe.t
val answer :
  redact:(string -> string) -> t -> Yojson.Safe.t -> (Mcp_client_input.reply, unit) result
(** Validate the whole reply against the exact form the operator saw.
    The error contains no values from the form or the user's response. *)
