(** One HTTP request to the masc server on a connection of its own, shared
    by chat/stream, the operation lookup and the screen's reads. *)

(** What a request shows the server (RFC-native-keeper-chat-clients D3). *)
type credential =
  | Bearer of string  (** A token, in [authorization]. *)
  | Session of {
      cookie : string;  (** The value of the [__Host-masc_session] cookie. *)
      csrf : string;  (** The [csrf_token] the sign-in answered with. *)
    }  (** The local operator's session, from {!Local_login}. *)

type server = {
  base_uri : Uri.t;  (** The server's address, base path included. *)
  credential : credential;
}

(** Whether a request changes something on the server: masc wants the
    CSRF token on every such request made with a session cookie. *)
type exchange =
  | Read  (** GET. *)
  | Change  (** POST. *)

val same : server -> server -> bool
(** The same address and the same credential. *)

val session_cookie_name : string
(** [__Host-masc_session], as the TUI's http_client names it. *)

val client_config : Piaf.Config.t
(** piaf's defaults with HTTP/1.1 at most: the [host] header of [headers]
    and HTTP/2's [:authority] would disagree. No redirect is followed: a
    request's bearer, session cookie and CSRF token are not sent to another
    address by the client. Both values are written in the library and do not
    depend on piaf's defaults. *)

val default_port : Uri.t -> int option
(** 80 for [http], 443 for [https], the two schemes Settings takes. *)

val base_path : Uri.t -> string
(** The address's path, still encoded, without a trailing [/]. *)

val target : server -> ?query:(string * string) list -> string list -> string
(** The request target: the server's base path, then each segment with
    every byte outside RFC 3986's unreserved set percent-encoded, so a
    Keeper or operation id with [/], [?], [:] or [%] stays one segment.
    Query names and values are encoded the same way; the base address's
    own query is dropped. *)

val host_header : Uri.t -> (string * string) list
(** [host] with the port when the address names a port other than its
    scheme's default: piaf's own Host header drops the port, and masc
    refuses that with 400. Empty otherwise. *)

val origin_header : Uri.t -> (string * string) list
(** [origin] for the address: its scheme, host and the port as {!host_header}
    writes it. masc refuses a session cookie from another origin, and a
    change made with one and no origin. *)

val headers : server -> exchange:exchange -> accept:string -> (string * string) list
(** {!host_header}, the credential and [accept]. A [Bearer] goes in
    [authorization]. A [Session] sends the cookie and {!origin_header},
    and the CSRF token in [x-masc-csrf-token] when [exchange] is [Change]. *)

val with_connection :
  Eio_unix.Stdenv.base ->
  Uri.t ->
  timeout_s:float ->
  (Piaf.Client.t -> ('a, Masc_desktop_chat.Chat_operation.interruption) result) ->
  (('a, Masc_desktop_chat.Chat_operation.interruption) result -> 'b) ->
  'b
(** [with_connection env base_uri ~timeout_s request use] opens a
    connection to the address and runs [request] on it, the two within
    [timeout_s] together ([Went_quiet] past it), then [use] on what came
    back while the
    connection is still open, so [use] can read a streamed body. The
    connection closes when [use] returns, with any body left unread. An
    exception raised while it closes reaches the caller. *)

val unreachable : Piaf.Error.t -> ('a, Masc_desktop_chat.Chat_operation.interruption) result
(** [Error (Unreachable message)] with piaf's own words. *)

val get :
  Eio_unix.Stdenv.base -> server -> timeout_s:float -> string -> (int * string, Masc_desktop_chat.Chat_operation.interruption) result
(** GET [target] with [accept: application/json] and read the whole body,
    the connection and the answer within [timeout_s] together: the status
    and the body, or why no answer came. *)
