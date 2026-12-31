(** Desired HTTP endpoint per workspace, never server or model readiness. *)
type port = private int
type error =
  | Invalid_port
  | Not_toml of { file : string; reason : string }
  | Saved_port_invalid of { file : string }
  | Configuration_unavailable of { file : string }
  | Write_failed
  | Shipped_port_unavailable
(** [file] is the workspace's connection.toml. [reason] is the parser's
    message. *)

val error_message : error -> string
val port : int -> (port, error) result
val to_int : port -> int
val read : base_path:string -> (port option, error) result
val resolve : base_path:string option -> cli:int option -> environment:string option -> (port, error) result
(** Explicit CLI, then nonempty existing environment, then the workspace's own
    connection.toml, then the copy of config/connection.toml shipped in the
    binary. [Shipped_port_unavailable] only when that copy names no valid port. *)
val save : base_path:string -> port:port -> (unit, error) result
(** Preserves unrelated TOML fields, validates before replacing and uses the
    shared durable writer lock. A failed save is not a server failure. *)
