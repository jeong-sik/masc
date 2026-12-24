(** The running worker, and its answers. Who opens a song is
    {!Studio_arrangement_laws.enters}. *)

type t

val create : songs:string -> max_reply_bytes:int -> now:(unit -> float) -> companion:Music_studio_companion.t -> t
(** [songs] is the folder that holds them. *)

val answer : ?id:Mcp_protocol.Jsonrpc.id -> t -> string -> Yojson.Safe.t option -> Music_studio_reply.t
(** Answers one tool call. [id] is the JSON-RPC id of the call: as many rows
    are shown as fit the reply that carries it. *)
