(** The current observation, read without touching the log or issuing actions.
    The worker serves one call at a time. Each new publication replaces the
    previous view. Rows on this port have the package's relative lane ids. *)
type t

type backup = { at : float; artifact : Operator_quiz.Projection.export; sha256 : string }

val publish :
  ?backup:backup -> instance_id:string -> max_reply_bytes:int -> fits:(Yojson.Safe.t -> bool) ->
  Operator_quiz.Projection.output -> (Yojson.Safe.t * t option) option
(** Keep the full packet when both the reply and the host observation fit.
    Otherwise publish the summary with a revision and keep the encoded rows
    for private reads. [None] means even the summary cannot be delivered. *)

val read :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> t option -> Yojson.Safe.t ->
  Mcp_protocol.Mcp_types.tool_result
(** Serve bytes at the requested offset, within the actual RPC envelope.
    Even a stale or malformed request is a read-only application reply. *)
