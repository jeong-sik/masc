(** Requests over HTTP. A redirect is followed as {!Signal_follow_laws} says. *)

type url = private { uri : Uri.t; secure : bool; host : string; port : int }

val url : string -> (url, string) result
(** An [http] or [https] URL with a host, without a user name, a password or a
    fragment. *)

val shown : url -> string
(** Without its query, which may hold a secret. *)

type t

val create : Eio_unix.Stdenv.base -> t
(** Reads the certificates that this computer trusts. *)

type connection = [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ] Eio.Resource.t

val connect : t -> sw:Eio.Switch.t -> url -> connection
(** To the host of the URL, over TLS when it is an [https] one. *)

val secured : t -> host:string -> connection -> connection
(** TLS over an open connection, once the other side shows a trusted
    certificate of this host. It raises when it does not. *)

val place :
  own:(unit -> (Own_addresses.t list, unit) result) -> url -> Signal_bridge_address.ip list ->
  string Signal_follow_laws.place
(** What the law compares, of the addresses that a request may go to: the
    nearest of them counts. Every address of this computer is as near as
    loopback. It raises when the addresses of this computer could not be read,
    because then nothing tells whether the request stays near. {!get} gives it
    {!Public_address.own_addresses}, read at most once for the first request and
    at most once for each redirect. *)

type answer = { status : int; headers : Http.Header.t; body : Eio.Flow.source_ty Eio.Resource.t }

(** Both raise when the connection fails or the answer is not HTTP. Reading the
    body raises when it is cut off. *)

val post : t -> url -> headers:(string * string) list -> string -> int
(** The status of the answer. A redirect is an answer like any other. *)

val get : t -> url -> headers:(string * string) list -> own:(string * string) list -> (answer -> 'a) -> 'a
(** Hands over the first answer that does not send the request on. The headers
    [own] go to the origin of the URL alone. A redirect may lead as near as the
    address that the redirecting server was reached at, whatever else its name
    stands for. When the name in the redirect stands for nearer addresses too,
    the request goes only to the others. The connection closes when the function
    returns. *)
