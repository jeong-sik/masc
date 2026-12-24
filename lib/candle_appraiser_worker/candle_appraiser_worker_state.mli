(** The requests that the running worker knows, and its answers. Every choice
    about a request is {!Kept_request_laws}. *)

type t

val create : ?fsync:(Unix.file_descr -> unit) -> state:string -> max_reply_bytes:int -> now:(unit -> float) -> unit -> t
(** Reads every record in the state folder. When one cannot be read the worker
    starts all the same, and answers each call with that reason. A waiting
    request that no reply of [max_reply_bytes] can list gets the judgment of one
    that is too large. *)

val answer : ?id:Mcp_protocol.Jsonrpc.id -> t -> string -> Yojson.Safe.t option -> Candle_appraiser_worker_reply.t
(** Answers one tool call. [id] is the JSON-RPC id of the call: a page is
    filled for the reply that carries it. *)
