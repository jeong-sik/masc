(** What the operator does at the board of the dashboard, through the private
    tool of the host. A call always gets an answer that says what became of it:
    the host takes an error of the tool for a worker that nobody can rely on any
    more, and ends it. *)

module Kit = Design_studio_kit
module S = Mcp_protocol.Mcp_types

val tool : S.tool

val save_flow :
  Kit.t -> keeper:string option -> max_reply_bytes:int -> Design_studio_flows.save ->
  (Design_studio_flows.outcome, string) result
(** The board and the Keeper must both be able to reopen what they save. *)

val answer :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> Kit.t -> Yojson.Safe.t -> S.tool_result
