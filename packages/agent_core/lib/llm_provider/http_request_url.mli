(** The scheme, host and port a request goes to, read from its URL. *)

type http_scheme =
  | Http
  | Https

type validated_uri =
  { uri : Uri.t
  ; url : string
  ; scheme : http_scheme
  ; host : string
  ; port : int
  }

val http_scheme_to_string : http_scheme -> string

val parse_uri : string -> (validated_uri, Http_error.http_error) result
