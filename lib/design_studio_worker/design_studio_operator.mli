(** What the operator does at the board of the dashboard, through the private
    tool of the host. A call always gets an answer that says what became of it:
    the host takes an error of the tool for a worker that nobody can rely on any
    more, and ends it. *)

module Kit = Design_studio_kit
module S = Mcp_protocol.Mcp_types

val tool : S.tool

val fits_read : max_reply_bytes:int -> Yojson.Safe.t -> bool
(** Can the board read this result in one reply, including the protocol envelope? *)

val answer :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> Kit.t -> Yojson.Safe.t -> S.tool_result
