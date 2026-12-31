(** connection.toml names the HTTP port a workspace's server listens on, as
    [server] http_port. A workspace keeps its own file under .masc/config/
    once a port is chosen for it. This masc build carries
    config/connection.toml, which masc reads when nothing else names a port. *)

type http_port = private int
(** From 1 through 65535. *)

val http_port : int -> http_port option
(** [None] outside 1 through 65535. *)

type unreadable =
  | Not_toml of string  (** The parser's message. *)
  | Not_a_port  (** [server] http_port holds anything other than a port. *)

val read_http_port : string -> (http_port option, unreadable) result
(** [read_http_port text] is [server] http_port in the TOML [text]. [Ok None]
    when [text] names no port. *)

val shipped_http_port : unit -> http_port option
(** [server] http_port in the copy of config/connection.toml this masc build
    carries. [None] when that copy is missing or names no valid port, which
    means the build is broken. *)
