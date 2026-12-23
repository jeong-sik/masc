(** What the worker answers a [tools/call] with. *)

type t = Mcp_protocol.Mcp_types.tool_result

val error : string -> t
val observation : Yojson.Safe.t list -> t
val acted : Yojson.Safe.t -> t
(** An answer of [lane_act], as {!Lane_action_wire.worker_answer} wrote it. *)

val listing : Yojson.Safe.t list -> t
val delivered : bool -> t
val effects : Yojson.Safe.t -> t

val told : Yojson.Safe.t -> t
(** What a Keeper reads. A Keeper reads the text of a result and nothing else
    of it, so the text is the whole answer. *)

(** Why a Keeper gets no table. *)
type refused =
  | Said_no of string  (** The table does not take it. The Keeper can act on the words. *)
  | Not_read of string  (** The worker could not read or keep the table. *)

val refused : Lane_action_wire.transfer -> refused -> t
(** Says too whether anything can have been written, by how far the writes of
    the call came. *)
