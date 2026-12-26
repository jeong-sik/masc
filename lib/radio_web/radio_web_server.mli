(** Answers the requests of one address of the station. *)

type asked = {
  path : string list;  (** What stands between the slashes, decoded. *)
  query : string -> string option;  (** The first value under that name. *)
  client : string;  (** Whom the limits count. *)
  range : string option;
  connection : Eio.Switch.t;  (** Ends with the connection. *)
}

type page =
  | Nothing
  | Shown of (asked -> Radio_web_reply.t)  (** Changes nothing. *)
  | Followed of (asked -> Radio_web_reply.t)  (** {!Shown}, but there is nothing to say about it without its body. *)
  | Changed of { allows : asked -> bool; take : asked -> (string * Yojson.Safe.t) list -> Radio_web_reply.t }
      (** Our own page sends an object. [allows] is asked before its text is read. *)

val any_of : (string list -> page) list -> string list -> page
(** The first of them that has something there. *)

type t = {
  door : Radio_web_door.t;
  policy : Radio_web_policy.t;
  behind_cloudflare : unit -> bool;
  page : string list -> page;
  warn : string -> unit;
}

val serve :
  _ Eio.Time.clock -> t -> max_connections:int -> max_header_bytes:int -> _ Eio.Net.listening_socket -> 'a
(** [max_connections] must exceed {!Radio_web_live.most} so that ordinary
    pages still have connections when every live seat is taken.
    [max_header_bytes] covers the request line, all headers and their final
    empty line together. Each such block has five seconds, even on reuse.
    At most 4,096 body bytes are taken from a listener, within five seconds. One who
    takes nothing for fifteen seconds is cut off. What a page raises is told to
    [warn], and the listener hears only that something went wrong. *)
