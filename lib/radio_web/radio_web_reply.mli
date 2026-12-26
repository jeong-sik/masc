(** What a page answers. *)

type pieces = {
  low : int;
  high : int;  (** The last byte to send. *)
  read : low:int -> high:int -> string option;
      (** These bytes, both ends included, or [None] when they may no longer be sent. *)
  begins : unit -> bool;
      (** Asked once, when the first bytes were read and before any is sent. [false]: nothing is sent. *)
}

type body =
  | Whole of string
  | Pieces of pieces  (** A recording, read while it is sent. *)
  | Stream of ((string -> unit) -> unit)
      (** Written with the given function until this one returns. The connection ends with it. *)

type t = { status : int; headers : (string * string) list; body : body }

val json : ?status:int -> Yojson.Safe.t -> t
val problem : int -> string -> t
(** [{"error": why}] *)

val nothing_here : t

val trouble : t
(** Something of the station's own went wrong. A listener is not told what. *)

val own : warn:(string -> unit) -> ('a, string) result -> ('a, t) result
(** An [Error] is {!trouble}, and [warn] is told what. *)

val either : (t, t) result -> t
(** What a page answers that also refuses with a reply. *)

val done_ : t
(** 204: it was taken, and there is nothing to say. *)

val recording :
  ?begins:(unit -> bool) ->
  range:string option ->
  total:int ->
  mime:string ->
  (low:int -> high:int -> string option) ->
  t
(** All [total] bytes, or the part that the header [Range] asks for. A header
    that names no part of the recording is answered with 416. *)
