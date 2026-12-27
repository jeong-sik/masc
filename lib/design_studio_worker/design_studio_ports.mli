(** What the host calls, and the tools as it lists them. *)

module S = Mcp_protocol.Mcp_types

val observe : string
val observation : unit Argument_shape.t

val host_requests : string
val further : string option Argument_shape.t
(** The name after which the list goes on. *)

val host_result : string
val delivery : (string * Yojson.Safe.t) Argument_shape.t
(** The name of a request, and what came of it. *)

val tool : ?output_schema:Yojson.Safe.t -> ?keeps:bool -> string -> string -> Yojson.Safe.t -> S.tool
(** Its name, what it does and what it takes. *)

val all : S.tool list
