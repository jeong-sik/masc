(** Theme Studio is a host-process Lane Add-on. Only an admitted compose
    action creates work. Observation and reading older palettes never do. *)
type options

val usage : string
val options_of_args : string list -> (options, string) result

module Server (T : Mcp_protocol.Transport.S) : sig
  val run : options -> now:(unit -> float) -> transport:T.t -> (unit, string) result
  (** Serve MCP calls until the connection closes, then release the database. *)
end

val run : options -> Eio_unix.Stdenv.base -> unit
