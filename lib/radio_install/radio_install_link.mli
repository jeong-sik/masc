(** Two lifetimes in a package with an independently supervised clock. *)

val protocol : Yojson.Safe.t
(** Exact reply required from the staged controller. *)

val launch :
  directory:string -> socket:string option -> worker:string list ->
  (string list * (string * string) option, string) result
(** The command MASC starts and, for a separate station only, the file
    containing the command the service manager starts. *)

val main : Eio_unix.Stdenv.base -> string list -> int
(** Check the private station identity and relay stdin and stdout.
    Never execute the service command or open any station database. *)
