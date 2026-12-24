(** The worker's answers. A reply is measured with the widest request id that
    the host sends, so what was found to fit when it was kept fits later. *)

type t = Mcp_protocol.Mcp_types.tool_result

val refused : string -> t
val observation : Yojson.Safe.t -> t

val status : string -> Candle_appraiser_worker_store.held option -> t
(** What became of the request with this id. *)

val finished : string -> Yojson.Safe.t -> t
(** {!status} of a judged request, from its judgment. *)

val listing : Yojson.Safe.t list -> t
(** A page. Its bytes are those of the empty page, each request and a comma
    between two. *)

val accepted : t
