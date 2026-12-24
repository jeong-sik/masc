(** Programs of this computer that a route asks or listens to. *)

val text : Eio_unix.Stdenv.base -> ?ends:(int -> bool) -> string list -> string option
(** All that a program writes, as UTF-8 without whitespace at either end.
    [None] when this computer does not have it. Raises when it takes longer
    than ten seconds or its exit status is not one of [ends] (0 when not
    given). *)

val one_of :
  Eio_unix.Stdenv.base -> string -> (string list * (string -> 'a)) list -> 'a
(** What the first of these programs that this computer has writes, read by the
    function beside it. When it has none, it fails with the text. *)

val listen :
  Eio_unix.Stdenv.base -> sw:Eio.Switch.t -> string -> string list list ->
  Eio.Flow.source_ty Eio.Resource.t
(** Starts the first of these programs that this computer has and gives what it
    writes, as it writes. It is killed when the switch ends. *)
