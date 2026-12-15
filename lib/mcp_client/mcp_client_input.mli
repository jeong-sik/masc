(** The form-only client side of MCP multi-round input.
    Opaque request identifiers and request state do not enter [prompt].
    A host validates its supported schema subset and the operator's response
    before constructing [Replies]. Answers are positional in prompt order. *)

type form = { message : string; requested_schema : Yojson.Safe.t }
type prompt = State_only | Forms of form list
type reply = Resume | Replies of Mcp_protocol.Mcp_types.elicitation_result list
type stop =
  | Unanswered
  | Unsupported
  | Expired
  | Superseded
  | Schema_changed
  | Tool_removed
  | Continuation_failed

type handler = {
  current : unit -> bool;
  ask : deadline:Monotonic_deadline.t -> prompt -> (reply, stop) result;
}

val capabilities : Yojson.Safe.t

type t
val prepare : Yojson.Safe.t option -> (t, stop) result
(** Decode a response's [inputRequests] once. Mixed modes and ambiguous
    identifiers are refused as a unit. Missing requests mean state only. *)

val prompt : t -> prompt
val responses : t -> reply -> (Yojson.Safe.t option, stop) result
(** Return the exact [inputResponses] field or [None] for state-only.
    Never send a partial answer or contents alongside decline/cancel. *)
