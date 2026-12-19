(** The local controls page and its two calls, served on 127.0.0.1 only. A
    clicked link can open the page; only the page itself can read the state
    or report an event. Camera data has no route here. *)

type response = { status : int; body : string; mime : string }

type step =
  | Respond of response
  | Read_event of int
      (** The request is a well-formed event post with this many body
          bytes: read them, then answer {!event}. *)

type meth = Get | Post | Other

val step :
  Camera_preview.t -> port:int -> meth:meth -> target:string -> headers:(string * string) list -> step
(** Decide a request from its method, its request target as sent (path and
    query) and its headers (names in any case). *)

val event : Camera_preview.t -> string -> response
(** Answer an event post with its body. *)

val headers : response -> (string * string) list
(** The response headers: type, length, the page's security policy and
    [Connection: close]. Every answer ends its connection. *)

val serve : Camera_preview.t -> port:int -> _ Eio.Net.listening_socket -> 'a
(** Serve the controls until cancelled. *)
