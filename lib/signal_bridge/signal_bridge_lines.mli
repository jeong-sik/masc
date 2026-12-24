(** Lines cut from bytes as they come. *)

type line = { text : string; cut : bool  (** There was more than fits. *) }
type t

val create : int -> t
(** Keeps at most so many bytes of a line. *)

val feed : t -> string -> line list
(** The lines that these bytes end, without their newline. *)

val last : t -> line option
(** What came after the last newline. *)

val clean : string -> string
(** UTF-8, with U+FFFD for what is not, and no whitespace at either end. *)

val said : string -> (string * Yojson.Safe.t) list
(** [format] and the text, as [data] when it is JSON and as [text] otherwise. *)

val read : _ Eio.Time.clock -> _ Eio.Flow.source -> within:float -> (string -> bool) -> bool
(** Hands over the bytes as they come, until the function returns [false], the
    source ends or nothing came for so many seconds. Whether it was not the
    function that ended it. *)
