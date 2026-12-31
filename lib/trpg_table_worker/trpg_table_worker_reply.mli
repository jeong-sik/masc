(** What the worker answers a [tools/call] with. *)

type t = Mcp_protocol.Mcp_types.tool_result

val error : string -> t
val observation : Yojson.Safe.t list -> t
val acted : Yojson.Safe.t -> t
(** An answer of [lane_act], as {!Lane_action_wire.worker_answer} wrote it. *)

val listing : Yojson.Safe.t list -> t
val delivered : bool -> t
