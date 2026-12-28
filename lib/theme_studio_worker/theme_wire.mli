(** Tools listed on the private host connection and the matching decoders. *)
type context = string * string
val observe : context Argument_shape.t
val act : (context * string * string) Argument_shape.t
val listing : string option Argument_shape.t
val delivery : (string * Yojson.Safe.t) Argument_shape.t
val older : string Argument_shape.t
val tools : Mcp_protocol.Mcp_types.tool list

type reply = Mcp_protocol.Mcp_types.tool_result
type frame = { id : Mcp_protocol.Jsonrpc.id option; max_reply_bytes : int }

val observation :
  frame -> instance_id:string -> (Yojson.Safe.t -> reply) ->
  Theme_catalog.observation -> (reply, string) result
val observed : Yojson.Safe.t -> reply
val confirmed : Lane_action_wire.transfer -> string -> Yojson.Safe.t -> reply
val refused : Lane_action_wire.transfer -> string -> reply
val requests : frame -> Yojson.Safe.t list -> (reply, string) result
val delivered : bool -> reply
val page : frame -> Theme_catalog.page -> (reply, string) result
val unavailable : reply
