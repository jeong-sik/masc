(** Current-only typed admission for MCP [tools/call] parameters.

    A request has exactly one canonical non-empty string [name]. [arguments]
    is either absent (the MCP-defined empty object) or exactly one JSON object.
    [requestState] (an opaque continuation string) and [inputResponses] (an
    object of elicitation answers) are decoded alongside it; both are optional
    and, when present, must appear exactly once with their MCP types.
    Invalid and duplicate fields are rejected before dispatch. Whether a
    continuation names a request this server issued belongs to the handler,
    which owns the pending store; this module only admits the shape. *)

type t
type error

val decode : Yojson.Safe.t option -> (t, error) result
val requested_name : t -> string
val arguments : t -> Yojson.Safe.t
val request_state : t -> string option
val input_responses : t -> Yojson.Safe.t option
val error_message : error -> string
val error_requested_name : error -> string option
