(** Shared HTTP authority and serialized Origin syntax. *)

type scheme =
  | Http
  | Https

val scheme_to_string : scheme -> string
val scheme_of_string : string -> scheme option

type host_port =
  { host : string
  ; port : int option
  }

val parse_host_port : string -> host_port option
(** Parse a host with an optional port, trimming surrounding whitespace as
    allowed in the HTTP/1.1 Host field. *)

val parse_strict_host_port : string -> host_port option
(** Parse the complete authority without surrounding whitespace. *)

type t = private
  { authority : host_port
  ; scheme : scheme
  }

val parse : string -> (t, [ `Malformed ]) result
(** Parse an HTTP(S) serialized Origin, consuming the entire input with no
    surrounding whitespace, userinfo, path, query or fragment. *)

val parse_csv : string -> (t list, [ `Malformed of string ]) result
(** Parse a configured list of origins. Trim each comma-separated entry and
    skip blank entries. Report the first malformed entry. *)
