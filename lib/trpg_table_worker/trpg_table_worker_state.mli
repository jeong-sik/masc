(** The table between two calls, and what each call answers. Every decision is
    in [masc.trpg_table] and every fact in the log under the state directory,
    so a worker that starts again on the same directory carries on. *)

module Manifest = Trpg_table_worker_manifest

type t

val create :
  ?fsync:(Unix.file_descr -> unit) -> state:string -> Manifest.t -> now:(unit -> float) ->
  seed:(unit -> (int, string) result) -> screen:(unit -> Yojson.Safe.t) -> t
(** [seed]: drawn anew for each campaign that opens. No campaign opens on an
    error.
    [screen]: the row that says where the table's screen is. *)

val flow : t -> Trpg_table.Flow.t

val answer : ?id:Mcp_protocol.Jsonrpc.id -> t -> string -> Yojson.Safe.t option -> Trpg_table_worker_reply.t
(** One call of the tool with this name. A write is made only when the answer
    to it fits [max_reply_bytes] under this request's id. *)
