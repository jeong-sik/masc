(** The MCP server of a Lane worker whose every answer stays within the
    [max_reply_bytes] that its package declares. A reply is measured as the
    line on the wire, with the id of its request. *)

val bounded :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> Mcp_protocol.Mcp_types.tool_result ->
  Mcp_protocol.Mcp_types.tool_result
(** The result, or an error result in its place when the host could not read
    it. An oversized reply does not say whether the call took effect. *)

(** Calls of these tools may take long. The host gets a ticket for one that does
    and asks after it with {!Lane_addon_call_context.wait_tool}, which the server
    then advertises beside the other tools. In the meantime it answers other
    calls, so what the answers of these tools share must bear that they take
    turns wherever one of them waits. *)
type unfinished = {
  tools : string list;
  sleep : float -> unit;  (** For so many seconds, with the other fibers at work. *)
}

module Make (T : Mcp_protocol.Transport.S) : sig
  val run :
    ?before_read:(unit -> unit) -> ?unfinished:unfinished -> name:string -> version:string -> max_reply_bytes:int ->
    tools:Mcp_protocol.Mcp_types.tool list ->
    (?id:Mcp_protocol.Jsonrpc.id -> string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result) ->
    transport:T.t -> unit
  (** Answers one message at a time until the transport closes. An exception of
      the answer becomes an error result that names it. If even an empty error
      cannot carry a request's id, the server closes before it calls anything.
      With [unfinished] it returns after the last call has ended. Those calls get
      the longest id that a number can be, since the reply that ends one of them
      answers a later request.
      [before_read] runs before each wait for a message, so after the answer to
      the one before it is written. *)
end
