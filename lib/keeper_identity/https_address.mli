(** The address of a server that takes a credential, or that says where one
    goes: a service's MCP and REST servers, the endpoints an authorization
    server publishes, the GitHub API. *)

type t = private string

val of_string : string -> t option
(** An [https://] address with a host and no user name. Over plain http the
    credential would travel in the clear, and an answer could be replaced on
    the way. The HTTP client dials the host and the port the text names
    ({!Url_text.read_as_written}). *)

val uri : t -> Uri.t
(** The address as the HTTP client reads it. *)

val expected : string
(** What such an address is, for the message that refuses another text. *)
