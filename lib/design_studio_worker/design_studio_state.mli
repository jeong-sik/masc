(** Whoever calls, and what they are answered. *)

module Kit = Design_studio_kit

type t

val create : Kit.t -> guide:string -> max_reply_bytes:int -> t

val answer :
  ?id:Mcp_protocol.Jsonrpc.id -> t -> string -> Yojson.Safe.t option -> Mcp_protocol.Mcp_types.tool_result
(** A call of the host. It hands on what Keepers ask, with their names. *)
