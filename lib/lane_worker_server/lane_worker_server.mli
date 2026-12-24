(** The MCP server of a Lane worker whose every answer stays within the
    [max_reply_bytes] that its package declares. A reply is measured as the
    line on the wire, with the id of its request. *)

val bounded :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> Mcp_protocol.Mcp_types.tool_result ->
  Mcp_protocol.Mcp_types.tool_result
(** The result, or an error result in its place when the host could not read
    it. An oversized reply does not say whether the call took effect. *)

module Make (T : Mcp_protocol.Transport.S) : sig
  val run :
    ?before_read:(unit -> unit) -> name:string -> version:string -> max_reply_bytes:int ->
    tools:Mcp_protocol.Mcp_types.tool list ->
    (?id:Mcp_protocol.Jsonrpc.id -> string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result) ->
    transport:T.t -> unit
  (** Answers one message at a time until the transport closes. An exception of
      the answer becomes an error result that names it. If even an empty error
      cannot carry a request's id, the server closes before it calls anything.
      [before_read] runs before each wait for a message, so after the answer to
      the one before it is written. *)
end
