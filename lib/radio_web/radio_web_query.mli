(** Decimal fields of the listener pages. *)

val count : string option -> Radio_web_laws.count
(** Signed integer, with an optional underscore between consecutive
    decimal digits. Overflow stays larger than any page that can be sent. *)

val before : string option -> (float option, string) result
(** The timestamp sent back by a listener, in seconds. Absent or empty on
    the first page. A non-finite number is never a cursor. *)
