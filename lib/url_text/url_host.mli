(** The host of a web address, read one way wherever two hosts are compared:
    lower case, without a trailing dot, in ASCII, and the host that the text
    names ({!Url_text.read_as_written}). *)

type t = private string

val of_uri : text:string -> Uri.t -> (t, string) result
(** The host of an address read from [text]. [Error] says why there is none,
    or why a client that is given [text] could connect to another one. *)

val of_http : string -> (t, string) result
(** {!of_uri} of an [http] or [https] address. *)

val of_name : string -> (t, string) result
(** A host written on its own, such as [docs.example.com]. [Error] for an
    address, a port or a path. *)

val equal : t -> t -> bool
val to_string : t -> string
